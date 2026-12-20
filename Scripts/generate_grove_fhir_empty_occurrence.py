# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Snapshot-bound conditional witnesses for completely empty optional occurrences."""

import base64
from collections import defaultdict
import hashlib

from generate_grove_fhir_inherited_invariants import (
    CORE, EXPRESSIONS, PROVED_PRIMITIVES, Projection, extension_slice_selectors, wire_kind,
)
from generate_grove_fhir_nested_primitive_structural import existing_owners
from generate_grove_fhir_profile_validation import FHIR, canonical_json, element_rules


COVERAGE_SHA256 = "3acb7b1368ab1bbcaeda7935aac884d32b7b07fa825eef9f027e05dc5778f399"
ROSTER_SHA256 = "03b765e0aa5e27cbd90c01de3979d56bbc90864ebc9ddaf010f131eb79b1102e"
GUARDED_MODIFIER_ROSTER_SHA256 = "a132ca7f0f842776e7ea5b3d9fdad1a9af2a73d70d964c0ccef7e05e560bbdf9"
QUALIFIED_ABSENCE_SHA256 = "30b9cfbc3fd505c8f2ac17a05791295e6b4e46ef8f0556b1441e8923f3e815b3"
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


def selector(elements, identifier):
    element = elements[identifier]
    if not element.get("sliceName"):
        return {}
    base = identifier.rsplit(":", 1)[0]
    name = element["sliceName"]
    if not isinstance(name, str) or not name or any(c in name for c in "/:.") or identifier != base + ":" + name:
        return None
    aggregate = elements.get(base, {})
    slicing = aggregate.get("slicing", {})
    if slicing.get("rules") not in ("open", "closed") or slicing.get("ordered", False) is not False:
        return None
    discriminators = slicing.get("discriminator", [])
    if len(discriminators) != 1:
        return None
    discriminator = discriminators[0]
    if discriminator == {"type": "type", "path": "$this"} and identifier.rsplit(":", 1)[0].endswith("[x]"):
        if len(element["type"]) == 1:
            return {"arm": element["type"][0]["code"]}
    if discriminator == {"type": "value", "path": "url"} and aggregate.get("path", "").endswith(".extension"):
        if len(element["type"]) == 1 and element["type"][0]["code"] == "Extension":
            profiles = element["type"][0].get("profile", [])
            if len(profiles) == 1:
                return {"extensionProfile": profiles[0]}
    path = discriminator["path"]
    child = elements.get(identifier + "." + path, {})
    if discriminator == {"type": "value", "path": "type"} and "patternCode" in child:
        return {"typeCode": child["patternCode"]}
    pattern = child.get("patternCodeableConcept", {})
    if discriminator["type"] == "pattern" and path in ("code", "type") and set(pattern) == {"coding"} and len(pattern["coding"]) == 1:
        code = pattern["coding"][0]
        if set(code) == {"system", "code"}:
            return {"patternField": path, "coding": code}
    return None


class EmptyProjection:
    def __init__(self, index):
        self.index = index
        self.core = {}
        self.members, self.member_ids = [], {}
        self.partitions, self.partition_ids = [], {}
        self.steps, self.step_ids = [], {}
        self.profiles, self.roster = [], []
        self.path_indexes = {}
        self.guarded_roster = []
        self.qualified_roster = []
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
        slicing = aggregate.get("slicing", {})
        if slicing.get("rules") not in ("open", "closed") or slicing.get("ordered", False) is not False:
            return None, {}
        siblings = sorted((e for e in elements.values()
                           if e["id"].startswith(aggregate["id"] + ":") and e["path"] == aggregate["path"]),
                          key=lambda e: e["id"])
        if not siblings:
            return None, {}
        definitions = []
        extension_selectors = None
        for sibling in siblings:
            selected = selector(elements, sibling["id"])
            if (not selected or not safe(sibling, self.original(source, sibling)) or sibling.get("slicing")
                    or sibling.get("base") != aggregate.get("base")
                    or not set(codes(sibling)) <= set(codes(aggregate))):
                return None, {}
            if "typeCode" in selected or "patternField" in selected:
                field = selected.get("patternField", "type")
                child = elements.get(sibling["id"] + "." + field)
                expected = "patternCodeableConcept" if "patternField" in selected else "patternCode"
                expected_type = "CodeableConcept" if "patternField" in selected else "code"
                if (child is None or child["path"] != aggregate["path"] + "." + field
                        or not safe(child, self.original(source, child))
                        or codes(child) != [expected_type]
                        or {k for k in child if k.startswith(("fixed", "pattern"))} != {expected}):
                    return None, {}
            if "extensionProfile" in selected:
                if extension_selectors is None:
                    extension_selectors = extension_slice_selectors(self.index, source, aggregate, elements)
                ext = extension_selectors.get(sibling["id"])
                if ext is None:
                    return None, {}
                selected = {"url": ext["url"], "profile": ext["profile"]}
            definitions.append(selected)
        if len({canonical_json(d) for d in definitions}) != len(definitions):
            return None, {}
        runtime = {"closed": slicing["rules"] == "closed", "selectors": definitions}
        partition_id = Projection.intern(self.partitions, self.partition_ids, runtime)
        return partition_id, {e["id"]: i for i, e in enumerate(siblings)}

    def step(self, source, elements, identifier):
        element = elements[identifier]
        aggregate = elements[identifier.rsplit(":", 1)[0]] if element.get("sliceName") else element
        original = self.original(source, aggregate)
        member_id = self.member(aggregate, original)
        partition_id, selected = (None, {})
        if element.get("sliceName"):
            partition_id, selected = self.partition(source, elements, aggregate)
        backing = ("xmlAttr" in original.get("representation", [])
                   and original["path"].endswith(".value")
                   and original["path"].split(".")[0] in PROVED_PRIMITIVES)
        return Projection.intern(self.steps, self.step_ids, {
            "member": member_id, "aggregate": bounds(aggregate), "selected": bounds(element),
            "partition": partition_id, "slice": selected.get(identifier, -1) if element.get("sliceName") else None,
            "backingValue": backing,
        })

    def candidates(self, identity, snapshot, elements, pending, rules, *, allow_guarded=False):
        available, guarded = {}, set()
        for identifier, element in elements.items():
            if "." not in identifier:
                continue
            original = self.original(identity[0], element)
            if not safe(element, original, allow_guarded=allow_guarded):
                continue
            if element.get("sliceName"):
                aggregate = elements.get(identifier.rsplit(":", 1)[0])
                if not aggregate or not safe(aggregate, self.original(identity[0], aggregate)) or aggregate["path"] != element["path"]:
                    continue
            available[identifier] = selector(elements, identifier)
            if allow_guarded and guarded_modifier(element, original):
                guarded.add(identifier)
        candidates = {}
        for rule_id in sorted(pending):
            rule = rules[rule_id]
            identifier = rule["element"]
            path = chain(identifier)
            modifier_declaration = identifier in guarded and rule["kind"] == "isModifier" and rule["value"] is True
            if (not (family(rule) or modifier_declaration) or not path or len(path) > 5
                    or not all(n in available for n in path) or allow_guarded and not guarded.intersection(path)):
                continue
            element = elements[identifier]
            if (element["id"] != identifier or element["path"] != rule["path"]
                    or identifier.split(".")[0] != snapshot["type"]
                    or sum(canonical_json(value) == canonical_json(rule["value"])
                           for kind, value in element_rules(element) if kind == rule["kind"]) != 1):
                raise ValueError(f"empty witness rule disagrees with source: {identity} {rule_id}")
            prefixes = []
            for name in path:
                if available[name] is None:
                    break
                if elements[name]["min"] == 0:
                    prefixes.append(name)
                if elements[name]["max"] == "0":
                    break
            if prefixes:
                candidates[rule_id] = prefixes
        return candidates

    def buckets(self, candidates, rules):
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
        return nodes

    def add_profile(self, identity, elements, candidates, rules):
        nodes = self.buckets(candidates, rules)
        indexes = {}
        encoded = []
        for name in sorted(nodes, key=lambda n: (n.count("."), n)):
            parent = indexes.get(name.rsplit(".", 1)[0], -1)
            indexes[name] = len(indexes)
            passed, absent = nodes[name]
            step = self.step(identity[0], elements, name)
            encoded.append([parent + 1, step, sorted(passed), sorted(absent)])
        self.profiles.append({"identity": list(identity), "nodes": encoded})
        self.path_indexes[identity] = indexes
        self.roster.append([list(identity), [[j, p] for j, p in candidates.items()]])

    def append_qualified_absence(self, profile, identity, elements, pending, rules, ordinary):
        # A sibling on the same exact element already checked the entire ordinary source
        # chain and selectors. Reuse only its optional prefixes, never guarded-only routes.
        routes = {rules[i]["element"]: prefixes for i, prefixes in ordinary}
        additions = []
        for rule_id in sorted(pending):
            rule = rules[rule_id]
            name = rule["element"]
            if rule["kind"] != "type" or name not in routes:
                continue
            element = elements[name]
            if not qualified_string(rule, element, self.original(identity[0], element)):
                continue
            destinations = []
            for prefix in routes[name]:
                index = self.path_indexes[identity][prefix]
                profile["nodes"][index][3].append(rule_id)
                destinations.append([prefix, index])
            additions.append([rule_id, destinations])
        if additions:
            self.qualified_roster.append([list(identity), additions])

    def append_guarded_profile(self, profile, identity, elements, candidates, rules):
        # All previous node and descriptor positions must remain intact. Existing nodes gain
        # only new rule IDs; every new physical traversal comes after the earlier profile plan.
        indexes = self.path_indexes[identity]
        encoded = profile["nodes"]
        nodes = self.buckets(candidates, rules)
        for name in sorted(nodes, key=lambda n: (n.count("."), n)):
            passed, absent = nodes[name]
            if name in indexes:
                previous = encoded[indexes[name]]
                previous[2].extend(sorted(passed))
                previous[3].extend(sorted(absent))
                continue
            parent = indexes.get(name.rsplit(".", 1)[0], -1)
            indexes[name] = len(encoded)
            step = self.step(identity[0], elements, name)
            encoded.append([parent + 1, step, sorted(passed), sorted(absent)])
        self.guarded_roster.append([list(identity), [[j, p] for j, p in candidates.items()]])


def empty_occurrence_projection(index, report, *, guarded_modifiers=False):
    result = EmptyProjection(index)
    inherited = {tuple(r["identity"]): r for r in report["inheritedInvariantCoverage"]["profiles"]}
    snapshots = {tuple(r["identity"]): r for r in report["snapshots"]}
    owners = existing_owners(report)
    rules = report["rules"]
    deferred = []
    for profile in sorted(report["nestedStructuralRuleCoverage"]["profiles"], key=lambda r: r["identity"]):
        identity = tuple(profile["identity"])
        snapshot = snapshots[identity]
        effective = set(snapshot["snapshotRules"])
        pending = (set(profile["unmappedRuleIDs"]) & set(inherited[identity]["unmappedRuleIDs"])) - owners[identity]
        if snapshot["kind"] != "resource" or len(effective) != len(snapshot["snapshotRules"]) or not pending <= effective:
            raise ValueError(f"empty witness profile residual: {identity}")
        elements = exact_elements(index.resources[(*identity, "StructureDefinition")], identity, snapshot["type"])
        candidates = result.candidates(identity, snapshot, elements, pending, rules)
        result.add_profile(identity, elements, candidates, rules)
        if guarded_modifiers:
            deferred.append((identity, snapshot, elements, pending - candidates.keys()))
    # Keep the original interning order across all profiles before introducing new nodes.
    if guarded_modifiers:
        for profile, (_, ordinary), (identity, snapshot, elements, pending) in zip(
            result.profiles, result.roster, deferred, strict=True):
            candidates = result.candidates(identity, snapshot, elements, pending, rules, allow_guarded=True)
            result.append_guarded_profile(profile, identity, elements, candidates, rules)
            result.append_qualified_absence(profile, identity, elements, pending - candidates.keys(), rules, ordinary)
    return result


def roster_digest(projection):
    return rows_digest(projection.roster)


def rows_digest(roster):
    return hashlib.sha256("".join(canonical_json(row) + "\n" for row in roster).encode()).hexdigest()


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
    if "typeCode" in selector:
        return f'.typeCode({canonical_json(selector["typeCode"])})'
    coding = selector["coding"]
    return f'.pattern(field: {canonical_json(selector["patternField"])}, system: {canonical_json(coding["system"])}, code: {canonical_json(coding["code"])})'


def encode_nodes(nodes):
    values = [len(nodes)]
    for parent, step, passed, absent in nodes:
        values += [parent, step, len(passed), *passed, len(absent), *absent]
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
    if coverage_sha == COVERAGE_SHA256 and digest != ROSTER_SHA256:
        raise ValueError("empty witness roster differs from pinned coverage")
    lines = ["", "extension GeneratedProfileValidation {",
             f'    static let emptyOccurrenceCoverageSHA256 = "{coverage_sha}"',
             f'    static let emptyOccurrenceRosterSHA256 = "{digest}"']
    if projection.guarded_roster:
        guarded_digest = rows_digest(projection.guarded_roster)
        if coverage_sha == COVERAGE_SHA256 and guarded_digest != GUARDED_MODIFIER_ROSTER_SHA256:
            raise ValueError("guarded modifier witness roster differs from pinned coverage")
        lines.append(f'    static let guardedModifierAbsenceRosterSHA256 = "{guarded_digest}"')
        if coverage_sha == COVERAGE_SHA256 and rows_digest(projection.qualified_roster) != QUALIFIED_ABSENCE_SHA256:
            raise ValueError("qualified absence roster differs from pinned coverage")
    lines.append("    static let emptyOccurrenceMembers: [InheritedInvariantEvaluator.Member] = [")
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
