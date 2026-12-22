# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Project the exact Observation snapshot selection and unresolved rule partition."""

from collections import Counter
import json

from generate_grove_fhir_heart_rate_admission import FAMILIES, application_rows, profile_applications
from generate_grove_fhir_profile_validation import (
    FHIR, GROVE, HEALTHKIT, MOBILE, RESOURCE_COPY_COVERAGE_SHA256, RESOURCE_COPY_REVISION, REVISION, WITHINGS,
    canonical_json, digest, required_imposed_profiles,
)
from generate_grove_fhir_active_provenance import core_reference, reference_initializer, require
from generate_grove_fhir_retraction_admission import fingerprint


def observation_selection(coverage):
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    if len(snapshots) != len(coverage["snapshots"]):
        raise ValueError("duplicate snapshot identity")
    direct = sorted(tuple(identity) for identity in coverage["guideProfiles"]
                    if snapshots[tuple(identity)]["type"] == "Observation"
                    and snapshots[tuple(identity)]["kind"] == "resource")
    if len(direct) != 250 or len({identity[1] for identity in direct}) != len(direct):
        raise ValueError("direct Observation inventory changed")
    mapped = set.intersection(*(
        {tuple(row["identity"]) for row in coverage[family]["profiles"]}
        for family in FAMILIES.values()
    ))
    references = coverage["references"]
    rows = []
    for identity in direct:
        imposed, unresolved = required_imposed_profiles(identity, snapshots, references)
        if unresolved:
            raise ValueError("unresolved base or imposed profile reference")
        inherited = set()
        for root in [identity, *map(tuple, imposed)]:
            pending = [root]
            visited = set()
            while pending:
                current = pending.pop()
                if current in visited:
                    raise ValueError("cyclic or ambiguous base chain")
                visited.add(current)
                bases = [references[index] for index in snapshots[current]["references"]
                         if references[index]["relation"] == "base"
                         and references[index]["applicability"] == "profile"]
                if len(bases) > 1:
                    raise ValueError("ambiguous base chain")
                for reference in bases:
                    target, = map(tuple, reference["candidates"])
                    inherited.add(target)
                    pending.append(target)
        if identity in inherited or set(map(tuple, imposed)) & inherited:
            raise ValueError("overlapping imposed and inherited modes")
        selectable = identity in mapped
        if selectable and not set(map(tuple, imposed)) <= mapped:
            raise ValueError("missing imposed profile application")
        rows.append(dict(identity=list(identity), selectable=selectable, imposed=imposed,
                         inherited=[list(value) for value in sorted(inherited)]))
    bases = {tuple(identity) for row in rows for identity in row["inherited"]}
    excluded = {tuple(row["identity"]) for row in rows if not row["selectable"]}
    if len(excluded) != 2 or not excluded <= bases:
        raise ValueError("unassignable direct Observation profiles changed")
    return rows


def observation_projection(coverage, opaque_projection, presence_projection):
    rows = observation_selection(coverage)
    identities = sorted({tuple(identity) for row in rows if row["selectable"]
                         for identity in [row["identity"], *row["imposed"]]})
    applications = list(profile_applications(coverage, [list(identity) for identity in identities],
                                             "Observation", opaque_projection, presence_projection))
    return rows, applications


def source_output_copy_rows(coverage, protocol):
    """Bind the applicable Identifier.type bindings to each selected Observation owner."""
    lines = ["    static let observationSourceOutputCopies: [String: BundleWrittenEntryChecks.SourceOutputCopyPlan] = ["]
    policy = protocol.get("entryIdentity", {}).get("identifierTypeBinding", {})
    if "resourceCopies" not in policy:
        require(coverage["guideRevision"] != RESOURCE_COPY_REVISION, "missing Observation source-output copy policy")
        return lines + ["    ]"]

    copies = policy["resourceCopies"]
    core = "hl7.fhir.r4.core#4.0.1"
    system = GROVE + "mobile/CodeSystem/grove-identifier-role"
    value_set = "http://hl7.org/fhir/ValueSet/identifier-type|4.0.1"
    path = "Observation.identifier"
    require(coverage["guideRevision"] == RESOURCE_COPY_REVISION
            and copies["lifecycle"] == "active" and copies["entryKeyMatch"] == "exact-unextended-single-coding-identifier"
            and copies["locationsByRole"]["source-output"] == [{"r4Element": path + ".type"}]
            and policy["r4Element"] == "Extension.value[x].type" and policy["strength"] == "extensible"
            and policy["valueSet"] == value_set and policy["codingSystem"] == protocol["codeSystems"]["identifierRole"] == system
            and policy["corePackageSHA256"] == coverage["packages"][core]["sha256"]
            and policy["noApplicableMember"]["source-output"].strip(), "unexpected Observation source-output copy policy")
    owners = (("mobile", MOBILE, True),
              ("mobile", GROVE + "mobile/StructureDefinition/grove-mobile-blood-pressure", True),
              ("healthkit", HEALTHKIT, False), ("withings", WITHINGS, True))
    for package, canonical, unsliced in owners:
        identity = [f"org.grovealliance.fhir.{package}#0.10.0", canonical, "0.10.0"]
        owner, = [row for row in coverage["snapshots"] if row["identity"] == identity]
        require(identity in coverage["guideProfiles"] and owner["type"] == "Observation" and owner["snapshotPresent"],
                "unexpected source-output copy snapshot")

        def rule_ids(element, kind):
            return [i for i in owner["snapshotRules"] if coverage["rules"][i]["element"] == element
                    and coverage["rules"][i]["kind"] == kind]

        def rule(element, wire_path, kind):
            number, = rule_ids(element, kind)
            row = coverage["rules"][number]
            require(row["path"] == wire_path and row["executionStatus"] == "unresolved"
                    and element not in owner["prohibitedElements"], f"unexpected source-output rule: {element}")
            return number, row

        selected = path + ":sourceOutput.type"
        _, slicing = rule(path, path, "slicing")
        _, pattern = rule(selected, path + ".type", "patternCodeableConcept")
        require(slicing["value"] == {"discriminator": [{"path": "type", "type": "pattern"}], "rules": "open"}
                and pattern["value"] == {"coding": [{"system": system, "code": "source-output"}]},
                "unexpected source-output slice discriminator")
        base = path + ".type"
        base_edges = [i for i in owner["references"] if coverage["references"][i]["element"] == base
                      and coverage["references"][i]["relation"] == "binding"]
        require(len(rule_ids(base, "binding")) == len(base_edges) == int(unsliced),
                "unexpected unsliced source-output binding ownership")

        rules, refs = [], []
        for element in ([base, selected] if unsliced else [selected]):
            number, binding = rule(element, base, "binding")
            ref_id, ref = core_reference(coverage, owner, element, "binding", value_set, "ValueSet")
            require(binding["value"]["strength"] == "extensible" and binding["value"]["valueSet"] == value_set
                    and ref["executionStatus"] == "unresolved" and ref["availableCandidates"] == ref["candidates"],
                    f"unexpected source-output binding: {element}")
            rules.append(f'.init(id: {number}, fingerprint: "{fingerprint(identity, "rule", binding)}")')
            refs.append(reference_initializer(identity, ref_id, ref))
        lines.extend([
            f"        {canonical_json(canonical)}: .init(",
            f"            identity: {canonical_json(identity)},",
            f'            effectiveRuleCount: {len(owner["snapshotRules"])}, effectiveReferenceCount: {len(owner["references"])},',
            "            rules: [",
            *("                " + row + "," for row in rules),
            "            ], references: [",
            *("                " + row + "," for row in refs),
            "            ]",
            "        ),",
        ])
    return lines + ["    ]"]


def reference_absence_rows(coverage, owner):
    """Only unsliced, fixed paths with a single resolved target per inventory edge."""
    members = {
        "basedOn": (), "derivedFrom": (), "partOf": (), "performer": (),
        "component": ("code", "dataAbsentReason", "extension", "interpretation"),
        "referenceRange": ("age", "appliesTo", "extension", "high", "low", "text", "type"),
    }
    rules = [coverage["rules"][i] for i in owner["snapshotRules"]]
    ordinary = {r["element"] for r in rules if r["kind"] == "isModifier" and r["element"] == r["path"]
                and r["value"] is False}
    optional = {r["element"] for r in rules if r["kind"] == "min" and r["element"] == r["path"] and r["value"] == 0}
    identity = owner["identity"]
    lines = [f"        {canonical_json(identity)}: ["]
    for member, children in sorted(members.items()):
        root = "Observation." + member
        if root not in optional:
            continue
        paths = {root, *(root + "." + child for child in children)}
        require(paths <= ordinary, f"unexpected Observation modifier or path: {member}")
        scope = "observationReferenceRange" if member == "referenceRange" else "root"
        lines.append(f"            .init(scope: .{scope}, member: {canonical_json(member)}, references: [")
        for number in sorted(owner["references"]):
            ref = coverage["references"][number]
            if ref["element"] not in paths or ref["relation"] not in {"datatype", "binding", "referenceTarget"}:
                continue
            require(ref["applicability"] == "conditional" and ref["executionStatus"] == "unresolved"
                    and ref["resolution"] == "resolved" and not ref["definitionConflicts"]
                    and len(ref["candidates"]) == 1 and ref["availableCandidates"] == ref["candidates"],
                    f"ambiguous Observation reference: {number}")
            lines.append(f"                {reference_initializer(identity, number, ref)},")
        lines.append("            ]),")
    return lines + ["        ],"]


def wearable_observation_rows(coverage, coverage_sha256):
    """Retain exact reference rosters and explicit non-modifier declarations for the selected scalar snapshots."""
    declaration = "    static let wearableObservationScopes: [[String]: (references: [Int], nonModifiers: [Int])]"
    groups = "    static let observationReferenceAbsenceGroups: [[String]: [BundleRuleEvidence.ReferenceAbsenceGroup]]"
    if coverage_sha256 != RESOURCE_COPY_COVERAGE_SHA256:
        return [declaration + " = [:]", groups + " = [:]"]
    absence = [groups + " = ["]
    lines = [declaration + " = ["]
    for canonical in (MOBILE, GROVE + "mobile/StructureDefinition/grove-mobile-blood-pressure", HEALTHKIT, WITHINGS,
                      FHIR + "heartrate", FHIR + "bp", FHIR + "vitalsigns"):
        owner, = [row for row in coverage["snapshots"] if row["identity"][1] == canonical]
        require(owner["type"] == "Observation" and owner["snapshotPresent"], "unavailable wearable Observation")
        absence.extend(reference_absence_rows(coverage, owner))
        metadata = [i for i in owner["snapshotRules"] if coverage["rules"][i]["kind"] == "isModifier"
                    and coverage["rules"][i]["value"] is False]
        lines.extend([f'        {canonical_json(owner["identity"])}: (',
                      f'            references: {canonical_json(sorted(owner["references"]))},',
                      f'            nonModifiers: {canonical_json(sorted(metadata))}',
                      "        ),"])
    return lines + ["    ]", *absence, "    ]"]


def observation_swift(coverage, coverage_sha256, opaque_projection, presence_projection, protocol):
    if (coverage["guideRevision"] != REVISION or coverage["nativeAdmissionQualified"] is not False
            or digest((canonical_json(coverage) + "\n").encode()) != coverage_sha256):
        raise ValueError("unbound Observation coverage")
    rows, applications = observation_projection(coverage, opaque_projection, presence_projection)
    lines = ["", "extension GeneratedProfileValidation {",
             f"    static let observationAdmissionCoverageSHA256 = {json.dumps(coverage_sha256)}",
             "    static let observationAdmissionSelections: [ObservationProfileInspection.Selection] = ["]
    for row in rows:
        lines.append(f"        .init(identity: {json.dumps(row['identity'])}, "
                     f"selectable: {json.dumps(row['selectable'])}, imposed: {json.dumps(row['imposed'])}, "
                     f"inherited: {json.dumps(row['inherited'])}),")
    lines += ["    ]", "    static let observationAdmissionApplications: [ProfileAdmissionEvaluator.Application] = ["]
    lines += application_rows(applications)
    lines += ["    ]", *wearable_observation_rows(coverage, coverage_sha256)]
    return "\n".join(lines + [*source_output_copy_rows(coverage, protocol), "}", ""])


def partition_evidence(coverage, rows, applications):
    partition = []
    for identity, count, owners, *_ in applications:
        unresolved = Counter(coverage["rules"][index]["kind"] for index in owners["unresolved"])
        partition.append(dict(identity=identity, effectiveCount=count,
                              ownerCounts={key: len(values) for key, values in owners.items()},
                              unresolvedKinds=dict(sorted(unresolved.items()))))
    return dict(guideRevision=coverage["guideRevision"], nativeAdmissionQualified=False,
                selections=rows, applications=partition)
