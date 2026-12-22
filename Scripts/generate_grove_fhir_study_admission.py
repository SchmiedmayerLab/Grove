# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Exact Study snapshot modes for the purpose-specific, scoped resource caller."""

from generate_grove_fhir_profile_validation import R4_STUDY_CONTEXT, canonical_json, digest, guide_profile, required_imposed_profiles
from generate_grove_fhir_heart_rate_admission import application_rows, profile_applications, unique
from generate_grove_fhir_domain_containment import EXPRESSIONS
from generate_grove_fhir_required_bindings import PLAN_ACTION_CODE_BINDINGS, PLAN_ACTION_CONDITION

GROVE = "https://grovealliance.org/fhir/study/StructureDefinition/grove-study-"
CORE = "http://hl7.org/fhir/StructureDefinition/"
MODES = (
    ("PlanDefinition", GROVE + "protocol", CORE + "PlanDefinition"),
    ("ActivityDefinition", GROVE + "component", CORE + "ActivityDefinition"),
    ("ActivityDefinition", GROVE + "questionnaire-component", GROVE + "component"),
    ("Task", GROVE + "task", CORE + "Task"),
    ("Task", GROVE + "questionnaire-task", GROVE + "task"),
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def selection_rows(index, roots, coverage):
    """Bind direct guide definitions to the verified existing effective snapshot and base closure."""
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    require(len(snapshots) == len(coverage["snapshots"]), "duplicate Study snapshot identity")
    guide = {tuple(key) for key in coverage["guideProfiles"]}
    references = coverage["references"]
    result = []
    for resource, canonical, expected_base in MODES:
        key, definition = guide_profile(index, roots, canonical)
        identity = key[:3]
        require(identity in guide and identity in snapshots and snapshots[identity]["snapshotPresent"]
                and identity[0].partition("#")[0] == "org.grovealliance.fhir.study"
                and definition["type"] == snapshots[identity]["type"] == resource
                and definition["baseDefinition"].partition("|")[0] == expected_base,
                "missing exact Study snapshot")
        expected = (identity[0], expected_base, identity[2]) if expected_base.startswith(GROVE) else (
            "hl7.fhir.r4.core#4.0.1", expected_base, "4.0.1"
        )
        base = index.one(identity[0], definition["baseDefinition"])[:3]
        require(base == expected and base in snapshots and snapshots[base]["snapshotPresent"]
                and snapshots[base]["type"] == resource, "Study base identity changed")
        base_edges = [references[i] for i in snapshots[identity]["references"] if references[i]["relation"] == "base"]
        require(len(base_edges) == 1 and base_edges[0]["resolution"] == "resolved"
                and base_edges[0]["candidates"] == [list(base)], "Study inventory base reference differs")
        imposed, pending = required_imposed_profiles(identity, snapshots, references)
        require(not imposed, "Study imposed profile closure requires review")
        unresolved = set(pending)
        unresolved.update(i for i in snapshots[identity]["references"]
                          if references[i]["applicability"] != "prohibited" and references[i]["resolution"] != "resolved")
        result.append({"resourceType": resource, "direct": list(identity), "base": list(base), "unresolved": sorted(unresolved)})
    return result


def cross_version_rules(coverage, mode, snapshot):
    """Preserve the precise currently unproved Study binding obligations, independently of their core analogues."""
    if mode["resourceType"] == "PlanDefinition":
        paths = {path: binding[1] for path, binding in PLAN_ACTION_CODE_BINDINGS.items()}
        paths[PLAN_ACTION_CONDITION] = "action-condition-kind"
    elif mode["resourceType"] == "Task":
        paths = {"Task.identifier.use": "identifier-use"}
    else:
        paths = {}
    result = []
    for path, value_set in paths.items():
        matches = [identifier for identifier in snapshot["snapshotRules"] if (rule := coverage["rules"][identifier])["kind"] == "binding"
                   and rule["element"] == rule["path"] == path and rule["value"]["strength"] == "required"
                   and rule["value"]["valueSet"] == "http://hl7.org/fhir/ValueSet/" + value_set + "|4.0.1"]
        require(len(matches) == 1, "Study cross-version binding identity changed")
        result.extend(matches)
    return sorted(result)


def application_manifest(coverage, modes, opaque, presence, domain_applications):
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    domains = {tuple(row["identity"]): row for row in domain_applications}
    require(len(domains) == len(domain_applications), "duplicate containment application")
    rows, planned = [], []
    for mode in modes:
        identity = tuple(mode["direct"])
        application, = profile_applications(coverage, [mode["direct"]], mode["resourceType"], opaque, presence)
        deferred = cross_version_rules(coverage, mode, snapshots[identity])
        domain = domains[identity]
        rules = domain["ruleIDs"]
        require(domain["resourceType"] == mode["resourceType"] and len(rules) == len(EXPRESSIONS)
                and unique(rules + deferred) <= application[2]["unresolved"], "Study unresolved binding or containment ownership changed")
        for rule_id, (name, expression, _) in zip(rules, EXPRESSIONS):
            row = coverage["rules"][rule_id]
            value = row["value"]
            require(row["kind"] == "constraint" and row["element"] == row["path"] == mode["resourceType"]
                    and value["key"] == name and value["expression"] == expression and value["severity"] == "error"
                    and value["source"] == "http://hl7.org/fhir/StructureDefinition/DomainResource", "Study containment rule differs")
        rows.append(application)
        planned.append({**mode, "containmentRules": rules, "unresolvedCrossVersionBindingRuleIDs": deferred})
    return rows, planned


def study_swift(index, roots, coverage, opaque, presence, domain_applications, expected_revision, coverage_sha):
    require(coverage["guideRevision"] == expected_revision and coverage["nativeAdmissionQualified"] is False
            and digest((canonical_json(coverage) + "\n").encode()) == coverage_sha, "unbound Study coverage")
    rows, planned = application_manifest(coverage, selection_rows(index, roots, coverage), opaque, presence, domain_applications)

    def identity(key):
        return ".init(package: " + canonical_json(key[0]) + ", canonical: " + canonical_json(key[1]) + ", version: " + canonical_json(key[2]) + ")"

    lines = ["", "extension GeneratedProfileValidation {",
             f"    static let studyAdmissionCoverageSHA256 = {canonical_json(coverage_sha)}",
             "    static let studyAdmissionModes: [StudyProfileInspection.Mode] = ["]
    for mode in planned:
        lines.append(f"        .init(resourceType: {canonical_json(mode['resourceType'])}, direct: {identity(mode['direct'])}, "
                     f"base: {identity(mode['base'])}, unresolvedProfileReferenceIDs: {canonical_json(mode['unresolved'])}, "
                     f"unresolvedCrossVersionBindingRuleIDs: {canonical_json(mode['unresolvedCrossVersionBindingRuleIDs'])}, "
                     f"containmentRules: {canonical_json(mode['containmentRules'])}),")
    lines += ["    ]", "    static let studyAdmissionApplications: [ProfileAdmissionEvaluator.Application] = ["]
    lines += application_rows(rows)
    lines += ["    ]", "    static let baseStudyContextApplications: [ProfileAdmissionEvaluator.Application] = ["]
    for resource_type in R4_STUDY_CONTEXT:
        key = ["hl7.fhir.r4.core#4.0.1", CORE + resource_type, "4.0.1"]
        lines += application_rows(profile_applications(coverage, [key], resource_type, opaque, presence))
    return "\n".join(lines + ["    ]", "}", ""])
