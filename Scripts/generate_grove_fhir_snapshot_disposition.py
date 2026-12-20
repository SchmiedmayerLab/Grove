# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Separate snapshot annotations and actor obligations from per-instance predicates.

The original effective rule IDs, raw rows and reference graph remain the inventory.
None of these dispositions asserts that a runtime rule or actor obligation passed.
"""

from collections import defaultdict
import hashlib
import json

CORE = "hl7.fhir.r4.core#4.0.1"
ELEMENT_DEFINITION = "http://hl7.org/fhir/StructureDefinition/ElementDefinition"
AUTHORITY_FIELDS = {"condition", "constraint", "mustSupport", "isModifier", "isModifierReason"}
AUTHORITY_SHA256 = "ee0ea56430384f8d9fdb8c68ff542d4bfdcd07a2fb4a4ad26ea32981d2ec4041"


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def require_authority(index):
    """Bind the classifier to the verified R4 ElementDefinition semantic statements."""
    identity = (CORE, ELEMENT_DEFINITION, "4.0.1", "StructureDefinition")
    if index.resolve(CORE, ELEMENT_DEFINITION + "|4.0.1") != [identity]:
        raise ValueError("cannot establish exact R4 ElementDefinition authority")
    resource = index.resources[identity]
    fields = {"ElementDefinition." + name for name in AUTHORITY_FIELDS}
    definitions = {element["id"]: {key: element[key] for key in ("definition", "comment", "requirements") if key in element}
                   for element in resource["snapshot"]["element"] if element["id"] in fields}
    if set(definitions) != fields or hashlib.sha256(canonical(definitions).encode()).hexdigest() != AUTHORITY_SHA256:
        raise ValueError("R4 ElementDefinition disposition semantics differ")


def ancestor(context, element):
    # Restrict to the exact element or an explicit dot-delimited ancestor. Slice
    # and reslice lookalikes are deliberately not inferred as reference targets.
    return (context["element"] == element["element"] or element["element"].startswith(context["element"] + ".")) and (
        context["path"] == element["path"] or element["path"].startswith(context["path"] + "."))


def profile_disposition(snapshot, rules):
    identifiers = snapshot["snapshotRules"]
    result = {"identity": snapshot["identity"], "annotations": [], "actorPolicy": [], "relatedRules": [], "pendingAnnotations": []}
    if len(identifiers) != len(set(identifiers)):
        # Retain all raw occurrences; a duplicate inventory cannot prove a unique partition.
        result["unclassifiedReason"] = "duplicateSnapshotRuleIDs"
        return result
    constraints, modifiers = defaultdict(list), defaultdict(list)
    for identifier in identifiers:
        rule = rules[identifier]
        if rule["kind"] == "constraint" and isinstance(rule.get("value"), dict) and isinstance(rule["value"].get("key"), str):
            constraints[rule["value"]["key"]].append(identifier)
        elif rule["kind"] == "isModifier":
            modifiers[(rule.get("element"), rule.get("path"))].append(identifier)
    for identifier in identifiers:
        rule = rules[identifier]
        kind, value = rule["kind"], rule.get("value")
        if kind not in {"mustSupport", "isModifierReason", "condition"}:
            continue
        if not all(isinstance(rule.get(field), str) and rule[field] and rule[field] != "$profile"
                   for field in ("element", "path")):
            result["pendingAnnotations"].append({"ruleID": identifier, "reason": "unprovedElementMetadataLocation"})
            continue
        related = []
        reason = None
        if kind == "mustSupport":
            if value is True:
                result["actorPolicy"].append(identifier)
                continue
            # No false flag occurs in the pinned inventory. Do not assume a
            # future false flag lawfully overrides an inherited actor obligation.
            reason = "unprovedFalseMustSupport" if value is False else "unsupportedMustSupportFlag"
        elif kind == "isModifierReason":
            flags = modifiers[(rule.get("element"), rule.get("path"))]
            if isinstance(value, str) and value.strip() and len(flags) == 1 and rules[flags[0]]["value"] is True:
                related = flags
            else:
                reason = "unprovedModifierReasonLink"
        elif kind == "condition":
            if (not isinstance(value, list) or not value or any(not isinstance(key, str) or not key for key in value)
                    or len(value) != len(set(value)) or not isinstance(rule.get("element"), str) or not isinstance(rule.get("path"), str)):
                reason = "unsupportedConditionReference"
            else:
                candidates = [[index for index in constraints[key] if isinstance(rules[index].get("element"), str)
                               and isinstance(rules[index].get("path"), str) and ancestor(rules[index], rule)] for key in value]
                if any(not matches for matches in candidates):
                    reason = "unresolvedConditionTarget"
                elif any(len(matches) != 1 for matches in candidates):
                    reason = "ambiguousConditionTarget"
                else:
                    related = [matches[0] for matches in candidates]
        if reason:
            result["pendingAnnotations"].append({"ruleID": identifier, "reason": reason})
        else:
            result["annotations"].append(identifier)
            if related:
                result["relatedRules"].append({"ruleID": identifier, "ruleIDs": sorted(related)})
    for key in ("annotations", "actorPolicy"):
        result[key].sort()
    for key in ("relatedRules", "pendingAnnotations"):
        result[key].sort(key=lambda row: row["ruleID"])
    return result


def dispositions(report):
    identities = [tuple(snapshot["identity"]) for snapshot in report["snapshots"]]
    if len(set(identities)) != len(identities):
        raise ValueError("duplicate snapshot identity in disposition inventory")
    return {"authority": [CORE, ELEMENT_DEFINITION, "4.0.1", AUTHORITY_SHA256],
            "profiles": sorted((profile_disposition(snapshot, report["rules"]) for snapshot in report["snapshots"]),
                               key=lambda row: row["identity"])}


def disposition_index(report):
    # The common generator supplies this once. Older retained reports can be used
    # for offline projection by recomputing the same source-only classification.
    projected = report.get("snapshotRuleDispositions")
    if projected is None:
        projected = dispositions(report)
    if projected["authority"] != [CORE, ELEMENT_DEFINITION, "4.0.1", AUTHORITY_SHA256]:
        raise ValueError("unbound snapshot disposition authority")
    rows = projected["profiles"]
    result = {tuple(row["identity"]): row for row in rows}
    if len(result) != len(rows) or set(result) != {tuple(row["identity"]) for row in report["snapshots"]}:
        raise ValueError("snapshot disposition roster differs")
    return result


def disposition_swift(report):
    recorded = report.get("snapshotRuleDispositions")
    if recorded is not None and recorded != dispositions(report):
        raise ValueError("unproved snapshot rule disposition table")
    rows = disposition_index(report)
    lines = ["    static let snapshotRuleDispositions: [[String]: ProfileAdmissionEvaluator.RuleDisposition] = ["]
    for identity, row in sorted(rows.items()):
        lines.append(f"        {json.dumps(identity)}: .init(annotations: {row['annotations']}, actorPolicy: {row['actorPolicy']}),")
    return lines + ["    ]"]


def modifier_metadata_dispositions(index, report, empty_projection, ordinary_absence):
    """Definition-level false flags outside prior ownership, gated at use by known modifier context.

    Keep this projection separate from the raw inventory and unconditional source annotations.
    The existing instance disposition and admission-plan tables remain unchanged.
    """
    from generate_grove_fhir_empty_occurrence import EmptyProjection, exact_elements, safe
    from generate_grove_fhir_nested_primitive_structural import existing_owners
    from generate_grove_fhir_profile_validation import element_rules

    require_authority(index)
    owners = existing_owners(report)
    for profile in empty_projection.profiles:
        identity = tuple(profile["identity"])
        owners[identity].update(i for node in profile["nodes"] for i in node[2] + node[3])
    for profile in ordinary_absence:
        owners[tuple(profile["identity"])].update(i for field in profile["fields"] for i in field["ruleIDs"])
    inherited = {tuple(p["identity"]): p for p in report["inheritedInvariantCoverage"]["profiles"]}
    nested = {tuple(p["identity"]): p for p in report["nestedStructuralRuleCoverage"]["profiles"]}
    snapshots = {tuple(p["identity"]): p for p in report["snapshots"]}
    # Reuse the exact core-origin and wire-descriptor authority without modifying
    # the already generated empty-walker member/step registries.
    source = EmptyProjection(index)
    result = []
    for identity, profile in sorted(inherited.items()):
        snapshot = snapshots[identity]
        effective = set(snapshot["snapshotRules"])
        pending = (set(profile["unmappedRuleIDs"]) & set(nested[identity]["unmappedRuleIDs"])) - owners[identity]
        if len(snapshot["snapshotRules"]) != len(effective) or not pending <= effective:
            raise ValueError(f"ambiguous modifier metadata inventory: {identity}")
        elements = exact_elements(index.resources[(*identity, "StructureDefinition")], identity, snapshot["type"])
        candidate_ids = []
        for identifier in sorted(pending):
            rule = report["rules"][identifier]
            if rule["kind"] != "isModifier" or rule.get("value") is not False:
                continue
            element = elements.get(rule.get("element"))
            if (not element or "." not in element["id"] or element["id"] != element["path"]
                    or rule.get("path") != element["path"] or "slicing" in element
                    or element.get("sliceName") or element.get("sliceIsConstraining")):
                continue
            original = source.original(identity[0], element)
            if not safe(element, original) or source.member(element, original) is None:
                continue
            if sum(kind == "isModifier" and value is False for kind, value in element_rules(element)) != 1:
                raise ValueError(f"modifier metadata rule disagrees with source: {identity} {identifier}")
            candidate_ids.append(identifier)
        if candidate_ids:
            result.append({"identity": list(identity), "ruleIDs": candidate_ids})
    return result


def modifier_metadata_swift(rows, coverage_sha):
    lines = ["", "extension GeneratedProfileValidation {",
             f'    static let modifierMetadataCoverageSHA256 = "{coverage_sha}"']
    if not rows:
        return "\n".join(lines + ["    static let modifierMetadataProfiles: [[String]: [Int]] = [:]", "}", ""])
    lines.append("    static let modifierMetadataProfiles: [[String]: [Int]] = [")
    for row in rows:
        lines.append(f'        {canonical(row["identity"])}: {canonical(row["ruleIDs"])},')
    return "\n".join(lines + ["    ]", "}", ""])
