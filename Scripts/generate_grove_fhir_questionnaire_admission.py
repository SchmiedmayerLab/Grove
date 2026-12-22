# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Source-only projection of the two exact Grove Questionnaire/SDC snapshot selections."""

from generate_grove_fhir_profile_validation import canonical_json, digest, guide_profile, required_imposed_profiles
from generate_grove_fhir_heart_rate_admission import application_rows, profile_applications, unique
from generate_grove_fhir_domain_containment import EXPRESSIONS

GROVE = "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-"
SDC = "http://hl7.org/fhir/uv/sdc/StructureDefinition/"
SDC_PACKAGE = "hl7.fhir.uv.sdc#4.0.0"
MODES = (
    ("Questionnaire", GROVE + "questionnaire", SDC + "sdc-questionnaire"),
    ("QuestionnaireResponse", GROVE + "questionnaire-response", SDC + "sdc-questionnaireresponse"),
)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def selection_rows(index, roots, coverage, catalog):
    """The derived snapshots include their SDC constraints; record the base, do not evaluate it again."""
    claim = catalog["activeQuestionnaireResponseClaim"]
    require(claim["profiles"] == [MODES[1][1]] and claim["resourceType"] == "QuestionnaireResponse"
            and claim["cardinality"] == 1 and claim["otherProfilesAllowed"] is False, "QuestionnaireResponse claim differs")
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    require(len(snapshots) == len(coverage["snapshots"]), "duplicate snapshot identity")
    guide = {tuple(key) for key in coverage["guideProfiles"]}
    references = coverage["references"]
    result = []
    for resource, canonical, expected_base in MODES:
        key, definition = guide_profile(index, roots, canonical)
        identity = key[:3]
        require(identity in guide and identity in snapshots and snapshots[identity]["snapshotPresent"]
                and snapshots[identity]["type"] == definition["type"] == resource
                and definition["baseDefinition"].partition("|")[0] == expected_base,
                "missing exact Grove Questionnaire snapshot")
        base = index.one(identity[0], definition["baseDefinition"])[:3]
        require(base == (SDC_PACKAGE, expected_base, "4.0.0") and base in snapshots
                and snapshots[base]["snapshotPresent"] and snapshots[base]["type"] == resource,
                "SDC 4.0.0 base resolution differs")
        base_edges = [references[i] for i in snapshots[identity]["references"] if references[i]["relation"] == "base"]
        require(len(base_edges) == 1 and base_edges[0]["resolution"] == "resolved" and base_edges[0]["candidates"] == [list(base)],
                "inventory base reference differs")
        imposed, unresolved = required_imposed_profiles(identity, snapshots, references)
        require(not imposed, "Questionnaire imposed closure requires review")
        unresolved = set(unresolved)
        unresolved.update(i for i in snapshots[identity]["references"]
                          if references[i]["applicability"] != "prohibited" and references[i]["resolution"] != "resolved")
        result.append({"resourceType": resource, "direct": list(identity), "sdcBase": list(base), "unresolved": sorted(unresolved)})
    return result


def application_manifest(coverage, modes, opaque, presence, domain_applications):
    """Compose the existing exact predicate partition; supplementary root rules stay explicit."""
    domains = {tuple(row["identity"]): row for row in domain_applications}
    require(len(domains) == len(domain_applications), "duplicate containment application")
    rows, planned = [], []
    for mode in modes:
        identity = mode["direct"]
        application, = profile_applications(coverage, [identity], mode["resourceType"], opaque, presence)
        domain = domains[tuple(identity)]
        rules = domain["ruleIDs"]
        require(domain["resourceType"] == mode["resourceType"] and len(rules) == len(EXPRESSIONS)
                and unique(rules) <= application[2]["unresolved"], "Questionnaire containment ownership differs")
        for rule_id, (name, expression, _) in zip(rules, EXPRESSIONS):
            row = coverage["rules"][rule_id]
            value = row["value"]
            require(row["kind"] == "constraint" and row["element"] == row["path"] == mode["resourceType"]
                    and value["key"] == name and value["expression"] == expression and value["severity"] == "error"
                    and value["source"] == "http://hl7.org/fhir/StructureDefinition/DomainResource", "containment rule differs")
        rows.append(application)
        planned.append({**mode, "containmentRules": rules})
    return rows, planned


def questionnaire_swift(index, roots, coverage, catalog, opaque, presence, domain_applications, expected_revision, coverage_sha):
    require(coverage["guideRevision"] == expected_revision and coverage["nativeAdmissionQualified"] is False
            and digest((canonical_json(coverage) + "\n").encode()) == coverage_sha, "unbound Questionnaire coverage")
    modes = selection_rows(index, roots, coverage, catalog)
    rows, planned = application_manifest(coverage, modes, opaque, presence, domain_applications)

    def identity(key):
        return ".init(package: " + canonical_json(key[0]) + ", canonical: " + canonical_json(key[1]) + ", version: " + canonical_json(key[2]) + ")"

    lines = ["", "extension GeneratedProfileValidation {",
             f"    static let questionnaireAdmissionCoverageSHA256 = {canonical_json(coverage_sha)}",
             "    static let questionnaireAdmissionModes: [QuestionnaireProfileInspection.Mode] = ["]
    for mode in planned:
        lines.append(f"        .init(resourceType: {canonical_json(mode['resourceType'])}, direct: {identity(mode['direct'])}, "
                     f"sdcBase: {identity(mode['sdcBase'])}, unresolvedProfileReferenceIDs: {canonical_json(mode['unresolved'])}, "
                     f"containmentRules: {canonical_json(mode['containmentRules'])}),")
    lines += ["    ]", "    static let questionnaireAdmissionApplications: [ProfileAdmissionEvaluator.Application] = ["]
    lines += application_rows(rows)
    return "\n".join(lines + ["    ]", "}", ""])
