# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Structural predicates for exact Observation Identifier role-pattern slices."""

from collections import Counter, defaultdict

import generate_grove_fhir_profile_validation as base
from generate_grove_fhir_inherited_invariants import prove_identifier_binding_selector

ROOT = "Observation.identifier"
CHILDREN = ("id", "use", "type", "system", "value", "period", "assigner")


def append_identifier_slice_structural(index, report, nested):
    """Reuse the verified required-binding selector for every named sibling."""
    rules = report["rules"]
    bindings = report["requiredBindingCoverage"]
    binding_profiles = {tuple(profile["identity"]): profile for profile in bindings["profiles"]}
    snapshots = {tuple(row["identity"]): row for row in report["snapshots"]}
    fields = nested["fields"]
    field_indexes = {base.canonical_json(field): i for i, field in enumerate(fields)}
    counts = Counter()
    excluded_children = 0
    for profile in nested["profiles"]:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        if row["type"] != "Observation":
            continue
        elements = base.rows(index.resources[(*identity, "StructureDefinition")])
        selectors = {}
        for index_id in binding_profiles[identity]["fieldIndexes"]:
            field = bindings["fields"][index_id]
            if "identifierSlice" not in field:
                continue
            slice_id = prove_identifier_binding_selector(index, row, elements, rules, field)
            if slice_id in selectors:
                raise ValueError(f"duplicate structural Identifier selector: {identity} {slice_id}")
            selectors[slice_id] = index_id
        # A sibling with no verified selector could also match the occurrence.
        siblings = {key for key, element in elements.items()
                    if key.startswith(ROOT + ":") and "." not in key[len(ROOT) + 1:]}
        if not selectors or set(selectors) != siblings:
            continue
        if any(set(k for k in elements[slice_id + ".type"] if k.startswith(("fixed", "pattern"))) !=
               {"patternCodeableConcept"} for slice_id in selectors):
            continue
        root = elements[ROOT]
        original_root = base.core_structural_chain(index, identity[0], "Observation", ["identifier"])
        if (original_root is None or root.get("base") != original_root[0].get("base")
                or root.get("max") == "0" or any(k.startswith(("fixed", "pattern")) for k in root)):
            continue
        prohibited = set(row["prohibitedElements"])
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] in {"min", "max", "patternCodeableConcept"}:
                by_element[rule["element"]].append(identifier)
        additions = []
        for slice_id, binding_index in selectors.items():
            if slice_id in prohibited or ROOT in prohibited:
                continue
            for leaf in ("", *CHILDREN):
                element_id = slice_id + ("." + leaf if leaf else "")
                element = elements.get(element_id)
                if element is None or element_id in prohibited or not by_element[element_id]:
                    continue
                path = ROOT + ("." + leaf if leaf else "")
                if (element.get("path") != path or any(element.get(k) for k in (
                        "slicing", "contentReference", "modifierExtension", "sliceIsConstraining"))
                        or (leaf and (element.get("sliceName") or any(
                            key.startswith(element_id + ":") for key in elements)))):
                    continue
                chain = base.core_structural_chain(index, identity[0], "Observation", ["identifier", leaf] if leaf else ["identifier"])
                if chain is None or element.get("base") != chain[-1].get("base"):
                    continue
                shape = base.structural_wire_shape(element, chain[-1], leaf or "identifier")
                if shape is None:
                    continue
                bounds = base.structural_bounds(element, shape["repeating"])
                if bounds is None:
                    continue
                minimum, maximum = bounds
                checks = []
                for rule_id in by_element[element_id]:
                    rule = rules[rule_id]
                    kind, value = rule["kind"], rule["value"]
                    if rule["path"] != path or (kind, value) not in list(base.element_rules(element)):
                        raise ValueError(f"Identifier structural provenance disagreement: {identity} {element_id}")
                    if kind == "min" and minimum > 0:
                        checks.append({"ruleID": rule_id, "predicate": "minimum", "bound": minimum})
                    elif kind == "max" and maximum is not None:
                        checks.append({"ruleID": rule_id, "predicate": "maximum", "bound": maximum})
                    elif kind == "patternCodeableConcept" and leaf == "type":
                        selector = bindings["fields"][binding_index]["identifierSlice"]
                        if value != {"coding": [{"system": selector["system"], "code": selector["code"]}]}:
                            raise ValueError(f"Identifier pattern disagrees with selector: {identity} {element_id}")
                        checks.append({"ruleID": rule_id, "predicate": "identifierRolePattern"})
                if not checks:
                    continue
                descriptor = {**shape, "parents": [{"field": "identifier", "repeating": True, "wireKind": "object"}] if leaf else [],
                              "identifierSliceBindingField": binding_index, "identifierSliceElement": element_id,
                              "checks": checks}
                token = base.canonical_json(descriptor)
                if token not in field_indexes:
                    field_indexes[token] = len(fields)
                    fields.append(descriptor)
                additions.append(field_indexes[token])
                unmapped -= {check["ruleID"] for check in checks}
                counts.update(check["predicate"] for check in checks)
                excluded_children += bool(leaf)
        if additions:
            profile["identifierSliceBindings"] = list(selectors.values())
            profile["fieldIndexes"].extend(additions)
            profile["unmappedRuleIDs"] = sorted(unmapped)
    nested["identifierSliceApplications"] = dict(sorted(counts.items()))
    nested["excludedElementCounts"]["sliceOrUnsupportedDepth"] -= excluded_children
    nested["scope"] += " Exact named Observation Identifier role-pattern bounds and literal type patterns."
