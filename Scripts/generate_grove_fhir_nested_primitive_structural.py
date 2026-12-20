# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Append exact ordinary nested primitive type applications to the existing structural descriptors."""

from collections import defaultdict
from generate_grove_fhir_profile_validation import (
    canonical_json, core_structural_chain, element_rules, rows, structural_bounds,
    structural_wire_shape, unambiguous_structural_member,
)
from generate_grove_fhir_inherited_invariants import PROVED_PRIMITIVES, CORE, core_definition

# Existing lexical reader establishes these bounded literal subsets. URL/canonical,
# temporal, base64 and other semantic representations remain unresolved.
PRIMITIVE_REGEX = {
    "boolean": r"true|false", "integer": r"-?([0]|([1-9][0-9]*))", "unsignedInt": r"[0]|([1-9][0-9]*)",
    "positiveInt": r"[1-9][0-9]*", "id": r"[A-Za-z0-9\-\.]{1,64}",
    "string": r"[ \r\n\t\S]+", "markdown": r"[ \r\n\t\S]+", "code": r"[^\s]+(\s[^\s]+)*",
    "decimal": r"-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?",
}
PRIMITIVE_TYPES = PROVED_PRIMITIVES & PRIMITIVE_REGEX.keys()
PRIMITIVE_SCOPE = " Exact ordinary nested primitive types use bounded literal and paired-primitive occurrence evidence."


def existing_owners(report):
    result = defaultdict(set)
    for name in ("structuralRuleCoverage", "nestedStructuralRuleCoverage", "inheritedInvariantCoverage", "requiredBindingCoverage"):
        coverage = report[name]
        for profile in coverage["profiles"]:
            identity = tuple(profile["identity"])
            for index in profile["fieldIndexes"]:
                field = coverage["fields"][index]
                result[identity].update(check["ruleID"] for check in field.get("checks", [field]))
    for profile in report["heartRateRuleCoverage"]:
        result[tuple(profile["identity"])].update(row["ruleID"] for row in profile["mapped"].values())
    for profile in report["snapshotRuleDispositions"]["profiles"]:
        result[tuple(profile["identity"])].update(profile["annotations"] + profile["actorPolicy"])
    return result


def ordinary_primitive_path(index, identity, row, elements, sliced_paths, element, cache):
    parts = element["path"].split(".")
    if not 3 <= len(parts) <= 5 or element["id"] != element["path"] or parts[0] != row["type"]:
        return None
    prefixes = [".".join(parts[:i]) for i in range(2, len(parts) + 1)]
    members = [elements.get(prefix) for prefix in prefixes]
    if any(member is None or member["id"] != member["path"] or member.get("max") == "0"
           or not unambiguous_structural_member(member, field, sliced_paths)
           for member, field in zip(members, parts[1:])):
        return None
    key = (identity[0], row["type"], tuple(parts[1:]))
    if key not in cache:
        cache[key] = core_structural_chain(index, *key)
    originals = cache[key]
    if originals is None or len(originals) != len(members):
        return None
    codes = element.get("type", [])
    if len(codes) != 1 or set(codes[0]) != {"code"} or codes[0]["code"] not in PRIMITIVE_TYPES or originals[-1].get("type") != codes:
        return None
    code = codes[0]["code"]
    authority = core_definition(index, identity[0], code)
    if authority is None:
        return None
    authority_key, type_elements = authority
    definition = index.resources[authority_key]
    value_types = type_elements.get(code + ".value", {}).get("type", [])
    regex = [extension.get("valueString") for value_type in value_types for extension in value_type.get("extension", [])
             if extension.get("url") == "http://hl7.org/fhir/StructureDefinition/regex"]
    if (authority_key[0] != CORE or definition.get("kind") != "primitive-type" or definition.get("type") != code
            or regex != [PRIMITIVE_REGEX[code]]):
        return None
    shapes = [structural_wire_shape(member, original, field) for member, original, field in zip(members, originals, parts[1:])]
    if any(shape is None for shape in shapes) or any(shape["wireKind"] != "object" for shape in shapes[:-1]):
        return None
    if any(structural_bounds(member, shape["repeating"]) is None for member, shape in zip(members, shapes)):
        return None
    return shapes, code


def append_nested_primitive_types(index, report):
    nested = report["nestedStructuralRuleCoverage"]
    inherited_profiles = {tuple(row["identity"]): row for row in report["inheritedInvariantCoverage"]["profiles"]}
    snapshots = {tuple(row["identity"]): row for row in report["snapshots"]}
    owners = existing_owners(report)
    rules = report["rules"]
    descriptors = nested["fields"]
    descriptor_indexes = {canonical_json(field): i for i, field in enumerate(descriptors)}
    cache = {}
    applications = []
    for profile in nested["profiles"]:
        identity = tuple(profile["identity"])
        snapshot = snapshots[identity]
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        sliced = {element.split(":", 1)[0] for element in elements if ":" in element}
        inherited = inherited_profiles[identity]
        pending_nested, pending_inherited = set(profile["unmappedRuleIDs"]), set(inherited["unmappedRuleIDs"])
        mapped = set()
        for identifier in snapshot["snapshotRules"]:
            rule = rules[identifier]
            if rule["kind"] != "type" or identifier in owners[identity]:
                continue
            element = elements.get(rule["element"])
            if element is None:
                continue
            path = ordinary_primitive_path(index, identity, snapshot, elements, sliced, element, cache)
            if path is None:
                continue
            shapes, code = path
            if (rule.get("path") != rule["element"] or rule["value"] != [{"code": code}]
                    or ("type", rule["value"]) not in list(element_rules(element))
                    or identifier not in pending_nested or identifier not in pending_inherited or identifier in mapped):
                raise ValueError(f"unproved nested primitive type rule identity: {identity} {identifier}")
            descriptor = {**shapes[-1], "parents": shapes[:-1],
                          "checks": [{"ruleID": identifier, "predicate": "primitiveType", "value": code}]}
            token = canonical_json(descriptor)
            if token not in descriptor_indexes:
                descriptor_indexes[token] = len(descriptors)
                descriptors.append(descriptor)
            field_index = descriptor_indexes[token]
            profile["fieldIndexes"].append(field_index)
            applications.append((identity, identifier, field_index))
            mapped.add(identifier)
        profile["unmappedRuleIDs"] = sorted(pending_nested - mapped)
        inherited["unmappedRuleIDs"] = sorted(pending_inherited - mapped)
    nested["primitiveTypeApplications"] = len(applications)
    nested["scope"] += PRIMITIVE_SCOPE
    return sorted(applications)
