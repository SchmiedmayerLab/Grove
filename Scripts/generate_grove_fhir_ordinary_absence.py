# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Project residual rules whose ordinary parent collection can be proved absent."""

from collections import defaultdict

from generate_grove_fhir_nested_complex_cardinality import COMPLEX_TYPES
from generate_grove_fhir_nested_primitive_structural import existing_owners
from generate_grove_fhir_profile_validation import (
    canonical_json, core_structural_chain, element_rules, rows, structural_bounds,
    structural_wire_shape, unambiguous_structural_member,
)


def ordinary_path(index, identity, resource_type, elements, sliced, parts, cache):
    # AdmissionOccurrencePath can represent at most four enclosing occurrences.
    if not 3 <= len(parts) <= 6 or parts[0] != resource_type:
        return None
    members = [elements.get(".".join(parts[:i])) for i in range(2, len(parts) + 1)]
    key = (identity[0], resource_type, tuple(parts[1:]))
    if key not in cache:
        cache[key] = core_structural_chain(index, *key, ordinary=True)
    originals = cache[key]
    if originals is None:
        return None
    shapes, bounds = [], []
    for field, member, original in zip(parts[1:], members, originals, strict=True):
        if (member is None or member["id"] != member["path"] or original["id"] != original["path"]
                or not unambiguous_structural_member(member, field, sliced)
                or not unambiguous_structural_member(original, field, ())
                or any(name in element for element in (member, original)
                       for name in ("slicing", "sliceName", "sliceIsConstraining", "contentReference"))
                or member.get("isModifier") is not False or original.get("isModifier") is not False):
            return None
        types = member.get("type", [])
        if (len(types) != 1 or set(types[0]) != {"code"} or original.get("type") != types
                or member.get("base") != original.get("base")):
            return None
        shape = structural_wire_shape(member, original, field,
                                      additional_object_types=COMPLEX_TYPES if member is members[-1] else ())
        if shape is None:
            return None
        bound = structural_bounds(member, shape["repeating"])
        core_bound = structural_bounds(original, shape["repeating"])
        if (bound is None or core_bound is None or bound[1] == 0 or bound[0] < core_bound[0]
                or (core_bound[1] is not None and (bound[1] is None or bound[1] > core_bound[1]))):
            return None
        shapes.append(shape)
        bounds.append(bound)
    if bounds[-2][0] != 0 or any(shape["wireKind"] != "object" for shape in shapes[:-1]):
        return None
    return shapes, bounds


def eligible_rule(rule):
    # Static and graph constraints, required bindings and qualified reference
    # types have independent obligations; none is an eligible residual here.
    kind, value = rule["kind"], rule["value"]
    return (kind == "isModifier" and value is False
            or kind == "min" and type(value) is int and value == 0
            or kind == "type" and isinstance(value, list) and len(value) == 1 and set(value[0]) == {"code"})


def ordinary_absence_projection(index, report):
    """Keep the existing static ownership and inventory unchanged."""
    nested = report["nestedStructuralRuleCoverage"]
    inherited = {tuple(row["identity"]): row for row in report["inheritedInvariantCoverage"]["profiles"]}
    snapshots = {tuple(row["identity"]): row for row in report["snapshots"]}
    owners = existing_owners(report)
    rules = report["rules"]
    cache, applications = {}, []
    for profile in nested["profiles"]:
        identity = tuple(profile["identity"])
        snapshot = snapshots[identity]
        effective = set(snapshot["snapshotRules"])
        if len(effective) != len(snapshot["snapshotRules"]):
            raise ValueError(f"duplicate snapshot obligation: {identity}")
        pending = (set(profile["unmappedRuleIDs"]) & set(inherited[identity]["unmappedRuleIDs"])) - owners[identity]
        if not pending <= effective:
            raise ValueError(f"residual outside snapshot: {identity}")
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        sliced = {identifier.split(":", 1)[0].split("/", 1)[0] for identifier in elements
                  if ":" in identifier or "/" in identifier}
        by_element = defaultdict(list)
        for rule_id in sorted(pending):
            rule = rules[rule_id]
            if eligible_rule(rule):
                by_element[rule["element"]].append(rule_id)
        # Index existing ordinary cardinalities by the exact enclosing path.
        # Several terminal rules can reuse a single traversal of that parent.
        parent_fields = {}
        for field_index in sorted(profile["fieldIndexes"]):
            field = nested["fields"][field_index]
            if ("identifierSliceBindingField" in field
                    or not field["checks"]
                    or not all(check["predicate"] in {"minimum", "maximum"} for check in field["checks"])):
                continue
            parent_path = ".".join([snapshot["type"], *(p["field"] for p in field["parents"])])
            parent_fields.setdefault(parent_path, []).append(field_index)
        selected, seen = {}, set()
        for path, ids in sorted(by_element.items()):
            parent_path = path.rsplit(".", 1)[0]
            if parent_path not in parent_fields:
                continue
            ordinary = ordinary_path(index, identity, snapshot["type"], elements, sliced, path.split("."), cache)
            if ordinary is None:
                continue
            shapes, bounds = ordinary
            field_index = next((i for i in parent_fields[parent_path]
                                if nested["fields"][i]["parents"] == shapes[:-1]), None)
            if field_index is None:
                continue
            source = list(element_rules(elements[path]))
            for rule_id in ids:
                rule = rules[rule_id]
                if rule.get("path") != path or (rule["kind"], rule["value"]) not in source or rule_id in seen:
                    raise ValueError(f"ordinary absence rule disagrees with source: {identity} {rule_id}")
            seen.update(ids)
            application = selected.setdefault(field_index, {
                "fieldIndex": field_index, "parentBounds": bounds[:-1], "ruleIDs": [],
            })
            if application["parentBounds"] != bounds[:-1]:
                raise ValueError(f"ordinary parent bounds disagree: {identity} {parent_path}")
            application["ruleIDs"].extend(ids)
        for application in selected.values():
            application["ruleIDs"].sort()
        if selected:
            applications.append({"identity": list(identity), "fields": sorted(selected.values(), key=lambda row: row["fieldIndex"])})
    return sorted(applications, key=lambda row: row["identity"])


def ordinary_absence_swift(applications, coverage_sha):
    lines = ["", "extension GeneratedProfileValidation {",
             f'    static let ordinaryParentAbsenceCoverageSHA256 = "{coverage_sha}"',
             "    static let ordinaryParentAbsenceProfiles: [[String]: [StructuralRuleEvaluator.OrdinaryAbsence]] = ["]
    for profile in applications:
        lines.append(f'        {canonical_json(profile["identity"])}: [')
        for field in profile["fields"]:
            bounds = ", ".join(f'.init(minimum: {minimum}, maximum: {maximum if maximum is not None else "nil"})'
                               for minimum, maximum in field["parentBounds"])
            lines.append(f'            .init(fieldIndex: {field["fieldIndex"]}, parentBounds: [{bounds}], ruleIDs: {field["ruleIDs"]}),')
        lines.append("        ],")
    return "\n".join(lines + ["    ]", "}", ""])


def empty_witness_swift(index, report, coverage_sha):
    from generate_grove_fhir_empty_occurrence import empty_occurrence_projection, empty_occurrence_swift
    return empty_occurrence_swift(empty_occurrence_projection(index, report, guarded_modifiers=True), coverage_sha)
