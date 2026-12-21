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
DIRECT_PRIMITIVE_SCOPE = " Exact ordinary direct primitive types use bounded literal and paired-primitive occurrence evidence."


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


def ordinary_primitive_path(index, identity, row, elements, sliced_paths, element, cache, *, direct=False):
    parts = element["path"].split(".")
    depth = len(parts) == 2 if direct else 3 <= len(parts) <= 5
    if not depth or element["id"] != element["path"] or parts[0] != row["type"]:
        return None
    prefixes = [".".join(parts[:i]) for i in range(2, len(parts) + 1)]
    members = [elements.get(prefix) for prefix in prefixes]
    if any(member is None or member["id"] != member["path"] or member.get("max") == "0"
           or not unambiguous_structural_member(member, field, sliced_paths)
           for member, field in zip(members, parts[1:])):
        return None
    key = (identity[0], row["type"], tuple(parts[1:]))
    if key not in cache:
        if direct:
            core = core_definition(index, identity[0], row["type"])
            if core is None:
                return None
            core_key, core_elements = core
            definition = index.resources[core_key]
            if (core_key != (CORE, "http://hl7.org/fhir/StructureDefinition/" + row["type"], "4.0.1", "StructureDefinition")
                    or definition.get("resourceType") != "StructureDefinition" or definition.get("url") != core_key[1]
                    or definition.get("version") != core_key[2] or definition.get("type") != row["type"]):
                raise ValueError(f"unproved direct primitive core identity: {identity}")
            original = core_elements.get(element["path"])
            sliced = {name.split(":", 1)[0].split("/", 1)[0] for name in core_elements if ":" in name or "/" in name}
            cache[key] = [original] if (original is not None and original["id"] == original["path"] == element["path"]
                                        and unambiguous_structural_member(original, parts[-1], sliced)) else None
        else:
            cache[key] = core_structural_chain(index, *key)
    originals = cache[key]
    if originals is None or len(originals) != len(members):
        return None
    codes = element.get("type", [])
    if len(codes) != 1 or set(codes[0]) != {"code"} or codes[0]["code"] not in PRIMITIVE_TYPES or originals[-1].get("type") != codes:
        return None
    if direct:
        effective_modifier = element.get("isModifier", False)
        core_modifier = originals[-1].get("isModifier", False)
        if (element.get("base", {}).get("path") != originals[-1].get("base", {}).get("path")
                or type(effective_modifier) is not bool or type(core_modifier) is not bool
                or effective_modifier != core_modifier):
            return None
    code = codes[0]["code"]
    authority = core_definition(index, identity[0], code)
    if authority is None:
        return None
    authority_key, type_elements = authority
    definition = index.resources[authority_key]
    value_path = code + ".value"
    if direct:
        # Inspect the original snapshot before the ID-indexed view can collapse duplicates.
        candidates = [member for member in definition["snapshot"]["element"]
                      if member["path"] == value_path or member["id"].split(":", 1)[0].split("/", 1)[0] == value_path]
        if (len(candidates) != 1 or candidates[0]["id"] != value_path or candidates[0]["path"] != value_path
                or not unambiguous_structural_member(candidates[0], "value", set())):
            return None
        value = candidates[0]
    else:
        value = type_elements.get(value_path, {})
    value_types = value.get("type", [])
    regex = [extension.get("valueString") for value_type in value_types for extension in value_type.get("extension", [])
             if extension.get("url") == "http://hl7.org/fhir/StructureDefinition/regex"]
    if (authority_key[0] != CORE or definition.get("kind") != "primitive-type" or definition.get("type") != code
            or regex != [PRIMITIVE_REGEX[code]]):
        return None
    if direct and (authority_key != (CORE, "http://hl7.org/fhir/StructureDefinition/" + code, "4.0.1", "StructureDefinition")
                   or definition.get("resourceType") != "StructureDefinition" or definition.get("url") != authority_key[1]
                   or definition.get("version") != authority_key[2]):
        raise ValueError(f"unproved direct primitive lexical authority: {identity} {code}")
    shapes = [structural_wire_shape(member, original, field) for member, original, field in zip(members, originals, parts[1:])]
    if any(shape is None for shape in shapes) or any(shape["wireKind"] != "object" for shape in shapes[:-1]):
        return None
    if any(structural_bounds(member, shape["repeating"]) is None for member, shape in zip(members, shapes)):
        return None
    return shapes, code


def append_nested_primitive_types(index, report):
    return append_primitive_types(index, report, direct=False)


def append_direct_primitive_types(index, report):
    return append_primitive_types(index, report, direct=True)


def append_primitive_types(index, report, *, direct):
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
        resource = index.resources[(*identity, "StructureDefinition")]
        if direct and (resource.get("resourceType") != "StructureDefinition" or resource.get("url") != identity[1]
                       or resource.get("version", "") != identity[2] or resource.get("type") != snapshot["type"]
                       or len(set(snapshot["snapshotRules"])) != len(snapshot["snapshotRules"])):
            raise ValueError(f"unproved direct primitive profile identity: {identity}")
        elements = rows(resource)
        sliced = ({element.split(":", 1)[0].split("/", 1)[0] for element in elements if ":" in element or "/" in element}
                  if direct else {element.split(":", 1)[0] for element in elements if ":" in element})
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
            path = ordinary_primitive_path(index, identity, snapshot, elements, sliced, element, cache, direct=direct)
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
    nested["directPrimitiveTypeApplications" if direct else "primitiveTypeApplications"] = len(applications)
    nested["scope"] += DIRECT_PRIMITIVE_SCOPE if direct else PRIMITIVE_SCOPE
    return sorted(applications)
