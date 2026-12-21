# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Snapshot-bound witnesses for empty occurrences and populated ordinary collections."""

import base64
from collections import defaultdict
import hashlib

from generate_grove_fhir_inherited_invariants import (
    CORE, EXPRESSIONS, PROVED_PRIMITIVES, Projection, effective_choice_slices, extension_slice_selectors, wire_kind,
)
from generate_grove_fhir_profile_validation import FHIR, canonical_json, element_rules


GUARDED_MODIFIERS = {
    "Resource.implicitRules": ("uri", "1"),
    "DomainResource.modifierExtension": ("Extension", "*"),
    "BackboneElement.modifierExtension": ("Extension", "*"),
}


def exact_elements(resource, identity, resource_type):
    if (resource.get("resourceType") != "StructureDefinition" or resource.get("url") != identity[1]
            or resource.get("version") != identity[2] or resource.get("type") != resource_type):
        raise ValueError(f"empty witness snapshot identity differs: {identity}")
    elements = resource["snapshot"]["element"]
    by_id = {e["id"]: e for e in elements}
    if len(by_id) != len(elements) or by_id.get(resource_type, {}).get("path") != resource_type:
        raise ValueError(f"ambiguous empty witness snapshot: {identity}")
    return by_id


def chain(identifier):
    parts = identifier.split(".")
    return [".".join(parts[:i]) for i in range(2, len(parts) + 1)]


def bounds(element):
    minimum, maximum = element.get("min"), element.get("max")
    if type(minimum) is not int or minimum < 0 or minimum > 2147483647:
        return None
    if maximum == "*":
        return minimum, None
    if not isinstance(maximum, str) or not maximum.isascii() or not maximum.isdecimal():
        return None
    maximum = int(maximum)
    return (minimum, maximum) if minimum <= maximum <= 2147483647 else None


def codes(element):
    types = element.get("type", [])
    values = [t.get("code") for t in types]
    if not values or not all(isinstance(t, str) and t for t in values) or len(values) != len(set(values)):
        return None
    return values


def guarded_modifier(element, original):
    """Exactly the two literal members refused by the existing whole-resource modifier scan."""
    if not element or not original:
        return False
    authority = GUARDED_MODIFIERS.get(original.get("path"))
    if authority is None:
        return False
    code, maximum = authority
    base = element.get("base", {})
    return (original.get("id") == original.get("path")
            and original.get("isModifier") is True and element.get("isModifier") is True
            and type(original.get("min")) is int and type(element.get("min")) is int
            and original["min"] == element["min"] == 0 and original.get("max") == maximum
            and type(base.get("min")) is int and base == {"path": original["path"], "min": 0, "max": maximum}
            and original.get("type") == element.get("type") == [{"code": code}]
            and "sliceName" not in element and "slicing" not in element
            and element.get("sliceIsConstraining", False) is False)


def safe(element, original, *, allow_guarded=False):
    if (not element or not original or "/" in element["id"] or "contentReference" in element
            or element.get("sliceIsConstraining") or "contentReference" in original
            or any(e.get("modifierExtension") for e in (element, original))
            or original["id"] != original["path"]
            or not (original.get("isModifier") is False and element.get("isModifier") is False
                    or allow_guarded and guarded_modifier(element, original))
            or element["path"] != ".".join(p.split(":")[0] for p in element["id"].split("."))
            or element["path"].rsplit(".", 1)[-1] != original["path"].rsplit(".", 1)[-1]):
        return False
    base = element.get("base", {})
    if (base.get("path") != original["path"] or base.get("min") != original.get("min")
            or base.get("max") != original.get("max")):
        return False
    selected, allowed = codes(element), codes(original)
    effective, core = bounds(element), bounds(original)
    if not selected or not allowed or not set(selected) <= set(allowed) or effective is None or core is None:
        return False
    return effective[0] >= core[0] and (core[1] is None or effective[1] is not None and effective[1] <= core[1])


def family(rule):
    kind, value = rule["kind"], rule["value"]
    if kind == "min" and type(value) is int and value >= 0:
        return kind
    if kind == "max" and (value == "*" or isinstance(value, str) and value.isascii() and value.isdecimal()):
        return kind
    if kind == "isModifier" and value is False:
        return kind
    if kind == "type" and isinstance(value, list) and len(value) == 1 and set(value[0]) == {"code"}:
        return kind
    if kind == "constraint" and value.get("key") in EXPRESSIONS:
        key = value["key"]
        source, expression, _ = EXPRESSIONS[key]
        if (value.get("source") in {FHIR + source, FHIR + source + "|4.0.1"}
                and value.get("severity") == "error" and value.get("expression") == expression):
            return key
    return None


def qualified_string(rule, element, original):
    """Only identical R4 attribute declarations can reuse an existing absence route."""
    if not original or rule["kind"] != "type" or rule["path"] != element["path"]:
        return False
    authority = {"Element.id": ("string", 0), "Extension.url": ("uri", 1)}.get(original["path"])
    if authority is None:
        return False
    code, minimum = authority
    expected = [{"code": "http://hl7.org/fhirpath/System.String", "extension": [
        {"url": FHIR + "structuredefinition-fhir-type", "valueUrl": code}
    ]}]
    return (element.get("type") == original.get("type") == rule["value"] == expected
            and element.get("representation") == original.get("representation") == ["xmlAttr"]
            and bounds(element) == bounds(original) == (minimum, 1)
            and "sliceName" not in element and "slicing" not in element)


class EmptyProjection:
    def __init__(self, index):
        self.index = index
        self.core = {}
        self.slice_plans = {}
        self.members, self.member_ids = [], {}
        self.partitions, self.partition_ids = [], {}
        self.steps, self.step_ids = [], {}
        self.profiles, self.roster = [], []
        self.bound_rules = {}

    def original(self, source, element):
        path = element.get("base", {}).get("path", "")
        root = path.split(".")[0]
        key = (source, root)
        if key not in self.core:
            exact = (CORE, FHIR + root, "4.0.1", "StructureDefinition")
            candidates = self.index.resolve(source, FHIR + root + "|4.0.1")
            self.core[key] = exact_elements(self.index.resources[exact], exact, root) if candidates == [exact] else {}
        return self.core[key].get(path)

    def member(self, aggregate, original):
        field = aggregate["path"].rsplit(".", 1)[-1]
        choice = field.endswith("[x]")
        logical = field[:-3] if choice else field
        core_types, selected = codes(original), codes(aggregate)
        names, arms = [], []
        for code in core_types:
            name = logical + code[:1].upper() + code[1:] if choice else logical
            if not name.isascii() or not name.isalnum():
                return None
            names += [name, "_" + name]
            kind = wire_kind(code)
            scalar = code == "http://hl7.org/fhirpath/System.String"
            representation = "scalar" if scalar else "object" if kind == "object" else "primitive"
            if code not in selected or kind is None or representation == "primitive" and code not in PROVED_PRIMITIVES:
                continue
            arms.append({"name": name, "wireKind": kind, "representation": representation, "typeCode": code})
        return Projection.intern(self.members, self.member_ids, {
            "logical": logical, "choice": choice, "knownNames": sorted(set(names)),
            "repeating": original["max"] != "1", "arms": arms,
        })

    def partition(self, source, elements, aggregate):
        name = aggregate["id"]
        if name in self.slice_plans:
            return self.slice_plans[name]
        choice = effective_choice_slices(self.index, source, elements) if name == "Observation.effective[x]" else None
        selectors = {key: {"arm": code} for key, code in choice[2].items()} if choice else {
            key: {"url": row["url"]}
            for key, row in extension_slice_selectors(self.index, source, aggregate, elements).items()
        }
        if not selectors:
            result = None, {}
        else:
            ordered = sorted(selectors)
            runtime = {"closed": aggregate["slicing"]["rules"] == "closed",
                       "selectors": [selectors[key] for key in ordered]}
            result = Projection.intern(self.partitions, self.partition_ids, runtime), {
                key: i for i, key in enumerate(ordered)
            }
        self.slice_plans[name] = result
        return result

    def step(self, source, elements, identifier):
        element = elements[identifier]
        aggregate = elements[identifier.rsplit(":", 1)[0]] if element.get("sliceName") else element
        original = self.original(source, aggregate)
        partition, slices = self.partition(source, elements, aggregate) if element.get("sliceName") else (None, {})
        backing = (original.get("representation") == ["xmlAttr"]
                   and original["path"].endswith(".value")
                   and original["path"].split(".")[0] in PROVED_PRIMITIVES)
        return Projection.intern(self.steps, self.step_ids, {
            "member": self.member(aggregate, original), "aggregate": bounds(aggregate), "selected": bounds(element),
            "partition": partition, "slice": slices.get(identifier), "backingValue": backing,
        })

    @staticmethod
    def follows_core_path(resource_type, path, elements, originals):
        root = originals[path[0]]["path"].rsplit(".", 1)[0]
        if root not in {resource_type, "Resource", "DomainResource", "Element"}:
            return False
        for parent, child in zip(path, path[1:]):
            origin = originals[child]["path"].rsplit(".", 1)[0]
            types = codes(elements[parent])
            if origin != originals[parent]["path"] and origin not in types and origin != "Element":
                return False
        return True

    def candidates(self, identity, snapshot, elements, pending, rules):
        source = identity[0]
        self.slice_plans.clear()
        available, guarded = {}, set()
        for identifier, element in elements.items():
            if "." not in identifier:
                continue
            original = self.original(source, element)
            if not safe(element, original, allow_guarded=True):
                continue
            if element.get("sliceName"):
                aggregate = elements.get(identifier.rsplit(":", 1)[0])
                if (not aggregate or not safe(aggregate, self.original(source, aggregate))
                        or aggregate["path"] != element["path"]
                        or identifier not in self.partition(source, elements, aggregate)[1]):
                    continue
            elif ":" in identifier.rsplit(".", 1)[-1]:
                continue
            available[identifier] = original
            if guarded_modifier(element, original):
                guarded.add(identifier)
        candidates, qualified, populated = {}, [], defaultdict(dict)
        for rule_id in sorted(pending):
            rule = rules[rule_id]
            identifier = rule["element"]
            path = chain(identifier)
            if (not path or len(path) > 5 or not all(name in available for name in path)
                    or identifier.split(".")[0] != snapshot["type"]
                    or any(name in guarded for name in path[:-1])
                    or not self.follows_core_path(snapshot["type"], path, elements, available)):
                continue
            element = elements[identifier]
            if qualified_string(rule, element, available[identifier]):
                qualified.append(rule_id)
                continue
            if not (family(rule) or identifier in guarded and rule["kind"] == "isModifier" and rule["value"] is True):
                continue
            if (element["path"] != rule["path"]
                    or sum(canonical_json(value) == canonical_json(rule["value"])
                           for kind, value in element_rules(element) if kind == rule["kind"]) != 1):
                raise ValueError(f"empty witness rule disagrees with source: {identity} {rule_id}")
            if (rule["kind"] in {"min", "max"} and available[identifier]["max"] != "1"
                    and all(name not in guarded and ":" not in name and "[x]" not in name
                            and not elements[name].get("slicing") and len(codes(elements[name])) == 1
                            for name in path)):
                by_kind = populated[identifier]
                if rule["kind"] in by_kind:
                    raise ValueError(f"duplicate populated bound: {identity} {identifier}")
                by_kind[rule["kind"]] = rule_id
            prefixes = []
            for i, name in enumerate(path):
                current = elements[name]
                if i:
                    parent_id = path[i - 1]
                    parent = elements[parent_id]
                    child_root = available[name]["path"].rsplit(".", 1)[0]
                    parent_types = codes(parent)
                    if parent.get("slicing") or (len(parent_types) != 1 and child_root != "Element"):
                        break
                if current["min"] == 0:
                    prefixes.append(name)
                if current["max"] == "0":
                    break
            if prefixes:
                candidates[rule_id] = prefixes
        # Reuse a validated ordinary sibling's destinations for exact R4 attributes.
        routes = {rules[i]["element"]: prefixes for i, prefixes in candidates.items()
                  if rules[i]["element"] not in guarded}
        for rule_id in qualified:
            if (prefixes := routes.get(rules[rule_id]["element"])) is not None:
                candidates[rule_id] = prefixes
        return candidates, populated

    def add_profile(self, identity, elements, candidates, populated, rules):
        nodes = {}
        for rule_id, prefixes in candidates.items():
            rule = rules[rule_id]
            for prefix in prefixes:
                for ancestor in chain(prefix):
                    nodes.setdefault(ancestor, ([], []))
                passed, absent = nodes[prefix]
                if rule["element"] == prefix and rule["kind"] in {"min", "max"}:
                    passed.append(rule_id)
                    self.bound_rules[rule_id] = rule
                else:
                    absent.append(rule_id)
        indexes = {}
        encoded = []
        for name in sorted(nodes, key=lambda n: (n.count("."), n)):
            parent = indexes.get(name.rsplit(".", 1)[0], -1)
            indexes[name] = len(indexes)
            passed, absent = nodes[name]
            step = self.step(identity[0], elements, name)
            # Only attach evidence to a node already reached by the signed plan.
            descriptor = self.steps[step]
            member = descriptor["member"]
            present = []
            if (member is not None and not descriptor["backingValue"]
                    and len(self.members[member]["arms"]) == 1):
                present = sorted(populated.get(name, {}).values())
                self.bound_rules.update((rule_id, rules[rule_id]) for rule_id in present)
            encoded.append([parent + 1, step, sorted(passed), sorted(absent), present])
        if encoded:
            self.profiles.append({"identity": list(identity), "nodes": encoded})
        self.roster.append([list(identity), [[j, p] for j, p in candidates.items()]])


def empty_occurrence_projection(index, report):
    result = EmptyProjection(index)
    inherited = {tuple(r["identity"]): r for r in report["inheritedInvariantCoverage"]["profiles"]}
    snapshots = {tuple(r["identity"]): r for r in report["snapshots"]}
    rules = report["rules"]
    for profile in sorted(report["nestedStructuralRuleCoverage"]["profiles"], key=lambda r: r["identity"]):
        identity = tuple(profile["identity"])
        snapshot = snapshots[identity]
        effective = set(snapshot["snapshotRules"])
        pending = (set(profile["unmappedRuleIDs"]) & set(inherited[identity]["unmappedRuleIDs"]))
        if snapshot["kind"] != "resource" or len(effective) != len(snapshot["snapshotRules"]) or not pending <= effective:
            raise ValueError(f"empty witness profile residual: {identity}")
        elements = exact_elements(index.resources[(*identity, "StructureDefinition")], identity, snapshot["type"])
        candidates, populated = result.candidates(identity, snapshot, elements, pending, rules)
        result.add_profile(identity, elements, candidates, populated, rules)
    return result


def roster_digest(projection):
    return hashlib.sha256("".join(canonical_json(row) + "\n" for row in projection.roster).encode()).hexdigest()


def swift_bound(value):
    minimum, maximum = value
    return f".init(minimum: {minimum}, maximum: {maximum if maximum is not None else 'nil'})"


def swift_integer(value):
    return "nil" if value is None else str(value)


def swift_selector(selector):
    if "arm" in selector:
        return f'.choice({canonical_json(selector["arm"])})'
    if "url" in selector:
        return f'.extensionURL({canonical_json(selector["url"])})'
    raise ValueError("unsupported empty selector")

def encode_nodes(nodes):
    values = [len(nodes)]
    for parent, step, passed, absent, present in nodes:
        values += [parent, step, len(passed), *passed, len(absent), *absent, len(present), *present]
    encoded = bytearray()
    for value in values:
        if not 0 <= value <= 2147483647:
            raise ValueError("empty witness plan integer")
        while value >= 128:
            encoded.append((value & 127) | 128)
            value >>= 7
        encoded.append(value)
    return base64.b64encode(encoded).decode()


def empty_occurrence_swift(projection, coverage_sha):
    digest = roster_digest(projection)
    lines = ["", "extension GeneratedProfileValidation {",
             f'    static let emptyOccurrenceCoverageSHA256 = "{coverage_sha}"',
             f'    static let emptyOccurrenceRosterSHA256 = "{digest}"',
             "    static let emptyOccurrenceMembers: [InheritedInvariantEvaluator.Member] = ["]
    for member in projection.members:
        arms = []
        for arm in member["arms"]:
            arms.append(f'.init(name: {canonical_json(arm["name"])}, repeating: {str(member["repeating"]).lower()}, '
                        f'wireKind: .{arm["wireKind"]}, representation: .{arm["representation"]}, '
                        f'typeCode: {canonical_json(arm["typeCode"])}, shape: nil)')
        lines.append(f'        .init(logical: {canonical_json(member["logical"])}, choice: {str(member["choice"]).lower()}, '
                     f'knownNames: {canonical_json(member["knownNames"])}, arms: [{", ".join(arms)}]),')
    lines += ["    ]", "    static let emptyOccurrencePartitions: [StructuralRuleEvaluator.EmptyPartition] = ["]
    for partition in projection.partitions:
        selectors = ", ".join(swift_selector(s) for s in partition["selectors"])
        lines.append(f'        .init(closed: {str(partition["closed"]).lower()}, selectors: [{selectors}]),')
    lines += ["    ]", "    static let emptyOccurrenceSteps: [StructuralRuleEvaluator.EmptyStep] = ["]
    for step in projection.steps:
        lines.append(f'        .init(member: {swift_integer(step["member"])}, aggregate: {swift_bound(step["aggregate"])}, '
                     f'selected: {swift_bound(step["selected"])}, partition: {swift_integer(step["partition"])}, '
                     f'slice: {swift_integer(step["slice"])}, backingValue: {str(step["backingValue"]).lower()}),')
    lines += ["    ]"]
    rules = sorted(projection.bound_rules.items())
    chunks = [rules[i:i+200] for i in range(0, len(rules), 200)]
    for index, chunk in enumerate(chunks):
        lines.append(f"    private static let emptyOccurrenceBoundRules{index}: [Int: String] = [")
        for rule, source in chunk:
            lines.append(f"        {rule}: {canonical_json(canonical_json(source))},")
        lines.append("    ]")
    lines += ["    static let emptyOccurrenceBoundRules: [Int: String] = ["]
    lines.extend(f"        emptyOccurrenceBoundRules{i}," for i in range(len(chunks)))
    lines += ["    ].reduce(into: [:]) { result, rules in result.merge(rules) { existing, _ in existing } }",
              "    static let emptyOccurrenceProfiles: [[String]: String] = ["]
    for profile in projection.profiles:
        lines.append(f'        {canonical_json(profile["identity"])}: "{encode_nodes(profile["nodes"])}",')
    return "\n".join(lines + ["    ]", "}", ""])
