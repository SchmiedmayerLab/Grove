# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Partition exact heart-rate snapshot obligations for the native rejection bridge."""

import hashlib
import json

from generate_opaque_identifier_plans import canonical, plans
from generate_grove_fhir_observation_presence import inventory_applications
from generate_grove_fhir_snapshot_disposition import disposition_index, disposition_swift, profile_disposition

FAMILIES = {
    "structural": "structuralRuleCoverage",
    "nested": "nestedStructuralRuleCoverage",
    "inherited": "inheritedInvariantCoverage",
    "binding": "requiredBindingCoverage",
}
STATIC_KEYS = {"grove-mobile-code-system-1", "grove-mobile-body-site-1", "grove-mobile-method-1", "obs-7"}
STATUS_CHECKS = {"statusMinimum", "statusMaximum", "statusBinding"}


SHARED_STATIC_RULES = {
    632: "5f260d3a8f49701bf48ad408fe8b1aec7b643e378f4fb89f651cea7c08277ec2",
    633: "d74fa51dbfdd6bc09d10cfd3c66157cea931350c3f0fa639b109d473e53d567d",
    634: "0d504a163cb8da0ff3e95cebc43d53fec53d6fe0d94a48564545f4c75448218c",
}
SHARED_STATIC_APPLICATIONS = "d8687ed4593cbae90dcf07029992836e81899291565bd33c6f4608ef400c6577"


def shared_static_profiles(coverage):
    """The pinned snapshot proof establishes the exact three reusable physical projections."""
    if "guideProfiles" not in coverage:
        return set()
    guide = {tuple(identity) for identity in coverage["guideProfiles"]}
    snapshots = [row for row in coverage["snapshots"] if tuple(row["identity"]) in guide
                 and row["kind"] == "resource" and row["type"] == "Observation" and row["snapshotPresent"]]
    for rule, expected in SHARED_STATIC_RULES.items():
        if hashlib.sha256(canonical(coverage["rules"][rule]).encode()).hexdigest() != expected:
            raise ValueError("shared Observation static rule differs")
    applications = sorted([*row["identity"], rule] for row in snapshots for rule in SHARED_STATIC_RULES
                          if rule in row["snapshotRules"])
    if len(applications) != 750 or hashlib.sha256(canonical(applications).encode()).hexdigest() != SHARED_STATIC_APPLICATIONS:
        raise ValueError("shared Observation static applications differ")
    return {tuple(row["identity"]) for row in snapshots}


def unique(values):
    result = set(values)
    if len(result) != len(values):
        raise ValueError("duplicate heart-rate rule application")
    return result


def projections(coverage, core_path, mobile_path):
    """Use the exact same verified projection functions as the two generated sidecars."""
    return plans(coverage), inventory_applications(coverage, core_path, mobile_path)


def snapshot_applications(coverage, opaque_projection, presence_projection, selected, *, wearable):
    """Partition exact already-selected snapshot rules through the shared ownership algorithm."""
    assignments, groups, opaque_rules = opaque_projection
    group_fields = {index: group for group, index in groups.items()}
    presence_rows, presence_applications, _, _ = presence_projection
    presence_ids = unique([identifier for identifier, _ in presence_rows])
    root_absence, = [identifier for identifier, row in presence_rows if row["value"]["key"] == "obs-6"]
    presence_by_profile = {tuple(identity): (presence_ids if layout[0] else {root_absence}) for identity, layout in presence_applications}
    if len(presence_by_profile) != len(presence_applications):
        raise ValueError("duplicate presence application")
    unique([tuple(snapshot["identity"]) for snapshot in coverage["snapshots"]])
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    dispositions = disposition_index(coverage)
    shared = shared_static_profiles(coverage)
    for identity, typed in selected:
        snapshot = unique(snapshots[tuple(identity)]["snapshotRules"])
        owner = {"typed": unique([row["ruleID"] for row in typed.values()])}
        if wearable and not STATUS_CHECKS <= typed.keys():
            raise ValueError("missing typed status mapping")
        fallback = {row["ruleID"] for key, row in typed.items() if key in STATUS_CHECKS}
        observed_overlap = set()
        identifier_slices = []
        for family, key in FAMILIES.items():
            data = coverage[key]
            profile, = (p for p in data["profiles"] if p["identity"] == identity)
            fields = [data["fields"][index] for index in profile["fieldIndexes"]]
            if family == "nested":
                identifier_slices = profile.get("identifierSliceBindings", [])
                if unique(identifier_slices) != {field["identifierSliceBindingField"] for field in fields if "identifierSliceBindingField" in field}:
                    raise ValueError("named Identifier partition mapping changed")
            mapped = unique([check["ruleID"] for field in fields for check in field.get("checks", [field])])
            overlap = mapped & owner["typed"]
            if overlap - fallback or (family not in ("structural", "binding") and overlap):
                raise ValueError("unexpected typed overlap")
            observed_overlap |= overlap
            owner[family] = mapped - overlap
        if fallback != observed_overlap:
            raise ValueError("status fallback changed")
        opaque = [(index, list(ids)) for index, ids in group_fields[assignments[canonical(identity)]]] if canonical(identity) in assignments else []
        owner["opaque"] = unique([identifier for _, ids in opaque for identifier in ids])
        inherited_profile, = (p for p in coverage["inheritedInvariantCoverage"]["profiles"] if p["identity"] == identity)
        if not unique([index for index, _ in opaque]) <= set(inherited_profile["fieldIndexes"]):
            raise ValueError("opaque field outside inherited application")
        if not owner["opaque"] <= opaque_rules.keys():
            raise ValueError("unproved opaque rule")
        owner["presence"] = presence_by_profile.get(tuple(identity), set())
        if wearable and not owner["presence"]:
            raise ValueError("missing presence profile application")
        presence_overlap = owner["typed"] & owner["presence"]
        expected_overlap = {row["ruleID"] for key, row in typed.items() if key in {"obs6", "mobileResult"}}
        if presence_overlap != expected_overlap:
            raise ValueError("unexpected typed/presence overlap")
        # The exact static plan owns these rules. The typed checks remain independent diagnostics.
        owner["typed"] -= presence_overlap
        owner["staticInvariant"] = set()
        if identity[1] == coverage["heartRateFacts"]["mobileProfile"]:
            static_rows = [identifier for identifier in snapshot if coverage["rules"][identifier]["kind"] == "constraint"
                           and coverage["rules"][identifier]["value"]["key"] in STATIC_KEYS
                           and coverage["rules"][identifier]["value"]["severity"] == "error"]
            if len(static_rows) != len(STATIC_KEYS) or {coverage["rules"][identifier]["value"]["key"] for identifier in static_rows} != STATIC_KEYS:
                raise ValueError("static plan inventory changed")
            owner["staticInvariant"] = unique(static_rows)
        elif tuple(identity) in shared:
            owner["staticInvariant"] = set(SHARED_STATIC_RULES)
        disposition = dispositions[tuple(identity)]
        if disposition != profile_disposition(snapshots[tuple(identity)], coverage["rules"]):
            raise ValueError("unproved snapshot rule disposition")
        owner["annotations"] = unique(disposition["annotations"])
        owner["actorPolicy"] = unique(disposition["actorPolicy"])
        mapped = unique([identifier for group in owner.values() for identifier in group])
        if not mapped <= snapshot:
            raise ValueError("mapped rule outside heart-rate snapshot")
        owner["unresolved"] = snapshot - mapped
        bindings = coverage["requiredBindingCoverage"]
        source_types = sorted([{
            "identity": host["extensionIdentity"], "url": host["url"], "fieldIndex": host["fieldIndex"],
            "ruleID": bindings["fields"][host["fieldIndex"]]["ruleID"],
        } for host in bindings["selectedSourceTypeExtensions"]["selected"] if host["identity"] == identity], key=lambda row: row["ruleID"])
        unique([row["ruleID"] for row in source_types])
        choice = unique([row["ruleID"] for row in bindings["ucumComponentApplicability"] if row["identity"] == identity])
        if not choice <= owner["unresolved"]:
            raise ValueError("applicability alone cannot discharge a binding")
        yield identity, len(snapshot), owner, fallback, source_types, choice, identifier_slices, opaque, presence_overlap



def applications(coverage, opaque_projection, presence_projection):
    facts = coverage["heartRateFacts"]
    mobile = facts["mobileProfile"]
    expected = unique([mobile, *facts["imposedProfiles"], *facts["inheritedProfiles"], facts["healthKitProfile"], facts["withingsProfile"]])
    if unique([typed["identity"][1] for typed in coverage["heartRateRuleCoverage"]]) != expected:
        raise ValueError("heart-rate profile application closure changed")
    selected = [(row["identity"], row["mapped"]) for row in coverage["heartRateRuleCoverage"]]
    return snapshot_applications(coverage, opaque_projection, presence_projection, selected, wearable=True)


def profile_applications(coverage, identities, resource_type, opaque_projection, presence_projection):
    """Generic source-only boundary: identity selection belongs to the caller's exact package resolver."""
    identities = list(identities)
    if not identities:
        raise ValueError("no selected snapshot applications")
    unique([tuple(identity) for identity in identities])
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    for identity in identities:
        if len(identity) != 3 or not all(isinstance(value, str) and value and value.isascii() for value in identity):
            raise ValueError("expected exact package/canonical/version identity")
        snapshot = snapshots.get(tuple(identity))
        if snapshot is None or not snapshot["snapshotPresent"] or snapshot["kind"] != "resource" or snapshot["type"] != resource_type:
            raise ValueError("missing exact resource snapshot")
        for family in ("structuralRuleCoverage", "nestedStructuralRuleCoverage", "requiredBindingCoverage"):
            profile, = (row for row in coverage[family]["profiles"] if row["identity"] == identity)
            if profile["resourceType"] != resource_type:
                raise ValueError("profile resource type mismatch")
    return snapshot_applications(coverage, opaque_projection, presence_projection, [(identity, {}) for identity in identities], wearable=False)


def application_rows(rows):
    """Render the shared Application initializers; use the caller's reviewed generated table name."""
    lines = []
    for identity, count, owner, fallback, source_types, choice, identifier_slices, opaque, presence_overlap in rows:
        lines += ["        .init(", f"            identity: {json.dumps(identity)},", f"            effectiveCount: {count},"]
        for family, identifiers in owner.items():
            lines.append(f"            {family}: {json.dumps(sorted(identifiers))},")
        source_rows = ", ".join(f".init(identity: {json.dumps(row['identity'])}, url: {json.dumps(row['url'])}, "
                                f"fieldIndex: {row['fieldIndex']}, ruleID: {row['ruleID']})" for row in source_types)
        lines += [f"            typedFallback: {json.dumps(sorted(fallback))},",
                  f"            sourceTypes: [{source_rows}],",
                  f"            choiceApplicability: {json.dumps(sorted(choice))},",
                  f"            identifierSliceBindings: {json.dumps(identifier_slices)},",
                  f"            opaqueFields: [{', '.join(f'.init(field: {index}, rules: {json.dumps(ids)})' for index, ids in opaque)}],",
                  f"            typedPresenceOverlap: {json.dumps(sorted(presence_overlap))}", "        ),"]
    return lines


def admission_swift(coverage, coverage_sha256, opaque_projection, presence_projection):
    lines = ["", "extension GeneratedProfileValidation {", f"    static let heartRateAdmissionCoverageSHA256 = {json.dumps(coverage_sha256)}"]
    lines += disposition_swift(coverage)
    lines += ["    static let sharedStaticMobileObservationProfiles: Set<[String]> = ["]
    lines += [f"        {json.dumps(list(identity))}," for identity in sorted(shared_static_profiles(coverage))]
    lines += ["    ]", "    static let heartRateAdmissionApplications: [HeartRateAdmission.Application] = ["]
    lines += application_rows(applications(coverage, opaque_projection, presence_projection))
    return "\n".join(lines + ["    ]", "}", ""])
