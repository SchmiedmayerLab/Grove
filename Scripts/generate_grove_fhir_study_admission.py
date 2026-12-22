# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Exact Study snapshot modes for the purpose-specific, scoped resource caller."""

from generate_grove_fhir_profile_validation import (
    R4_STUDY_CONTEXT, RESOURCE_COPY_REVISION, canonical_json, digest, guide_profile, required_imposed_profiles,
)
from generate_grove_fhir_active_provenance import core_reference, reference_initializer
from generate_grove_fhir_retraction_admission import fingerprint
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


def context_identifier_copy_rows(coverage, protocol):
    """Locate the core Identifier binding through each exact unprofiled Study datatype edge."""
    lines = ["    static let studyContextIdentifierCopies: [[String]: StudyProfileInspection.ContextIdentifierCopyPlan] = ["]
    policy = protocol.get("entryIdentity", {}).get("identifierTypeBinding", {})
    if "resourceCopies" not in policy:
        require(coverage["guideRevision"] != RESOURCE_COPY_REVISION, "missing Study context copy policy")
        return lines + ["    ]"]
    package = "hl7.fhir.r4.core#4.0.1"
    system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
    value_set = "http://hl7.org/fhir/ValueSet/identifier-type"
    copies = policy["resourceCopies"]
    locations = [{"r4Element": f"{resource}.identifier.type"} for resource in R4_STUDY_CONTEXT]
    require(coverage["guideRevision"] == RESOURCE_COPY_REVISION
            and copies["lifecycle"] == "active" and copies["entryKeyMatch"] == "exact-unextended-single-coding-identifier"
            and sorted(copies["locationsByRole"]["context-snapshot"], key=canonical_json) == locations
            and policy["codingSystem"] == protocol["codeSystems"]["identifierRole"] == system
            and policy["corePackageSHA256"] == coverage["packages"][package]["sha256"]
            and policy["r4Element"] == "Extension.value[x].type" and policy["strength"] == "extensible"
            and policy["valueSet"] == value_set + "|4.0.1" and policy["noApplicableMember"]["context-snapshot"].strip(),
            "unexpected Study context copy policy")
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}

    def snapshot(resource):
        owner = snapshots[(package, CORE + resource, "4.0.1")]
        require(owner["snapshotPresent"] and owner["type"] == resource, f"unexpected Study copy snapshot: {resource}")
        return owner

    def rule(owner, path, kind):
        number, = [i for i in owner["snapshotRules"] if coverage["rules"][i]["element"] == path
                   and coverage["rules"][i]["kind"] == kind]
        row = coverage["rules"][number]
        require(row["path"] == path and row["executionStatus"] == "unresolved" and path not in owner["prohibitedElements"],
                f"unexpected Study copy rule: {path}")
        return number, row

    def edge(owner, path, relation, canonical, kind):
        number, row = core_reference(coverage, owner, path, relation, canonical, kind)
        require(row["availableCandidates"] == row["candidates"] and row["executionStatus"] == "unresolved",
                f"unexpected Study copy edge: {path}")
        return reference_initializer(owner["identity"], number, row)

    identifier = snapshot("Identifier")
    binding_id, binding = rule(identifier, "Identifier.type", "binding")
    binding_edge = edge(identifier, "Identifier.type", "binding", value_set, "ValueSet")
    require(binding["value"]["strength"] == "extensible" and binding["value"]["valueSet"] == value_set,
            "unexpected core Identifier binding")
    binding_stamp = fingerprint(identifier["identity"], "rule", binding)
    for resource in R4_STUDY_CONTEXT:
        owner = snapshot(resource)
        path = resource + ".identifier"
        _, datatype = rule(owner, path, "type")
        require(datatype["value"] == [{"code": "Identifier"}], f"unexpected Study Identifier field: {path}")
        datatype_edge = edge(owner, path, "datatype", CORE + "Identifier", "StructureDefinition")
        lines.extend([
            f'        {canonical_json(owner["identity"])}: .init(',
            f'            identifierIdentity: {canonical_json(identifier["identity"])},',
            f'            bindingRule: .init(id: {binding_id}, fingerprint: "{binding_stamp}"),',
            f"            bindingReference: {binding_edge},",
            f"            containingDatatypeReference: {datatype_edge}",
            "        ),",
        ])
    return lines + ["    ]"]


def study_swift(index, roots, coverage, opaque, presence, domain_applications, expected_revision, coverage_sha, protocol):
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
    return "\n".join(lines + ["    ]", *context_identifier_copy_rows(coverage, protocol), "}", ""])
