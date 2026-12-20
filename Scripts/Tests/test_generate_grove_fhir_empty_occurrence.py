# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
from pathlib import Path
import base64
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_empty_occurrence import (
    CORE, FHIR, empty_occurrence_projection, empty_occurrence_swift, encode_nodes, family, safe,
)


IDENTITY = ("example#1", "https://example.test/StructureDefinition/example", "1")
CORE_ID = (CORE, FHIR + "Device", "4.0.1", "StructureDefinition")
EXT_ID = (CORE, FHIR + "ContactPoint", "4.0.1", "StructureDefinition")


def member(name, code, minimum=0, maximum="1", base=None):
    origin = base or name
    return {"id": name, "path": name, "type": [{"code": code}], "isModifier": False,
            "min": minimum, "max": maximum, "base": {"path": origin, "min": minimum, "max": maximum}}


def resource(identity, kind, elements):
    return {"resourceType": "StructureDefinition", "url": identity[1], "version": identity[2],
            "type": kind, "snapshot": {"element": [{"id": kind, "path": kind}, *elements]}}


class Index:
    def __init__(self):
        self.core = member("Device.contact", "ContactPoint", maximum="*")
        self.child = member("ContactPoint.value", "string", minimum=1)
        self.root = deepcopy(self.core)
        self.leaf = deepcopy(self.child)
        self.leaf.update(id="Device.contact.value", path="Device.contact.value")
        self.resources = {
            CORE_ID: resource(CORE_ID, "Device", [self.core]),
            EXT_ID: resource(EXT_ID, "ContactPoint", [self.child]),
            (*IDENTITY, "StructureDefinition"): resource(IDENTITY, "Device", [self.root, self.leaf]),
        }

    def resolve(self, source, canonical):
        return [key for key in (CORE_ID, EXT_ID) if canonical == key[1] + "|" + key[2]]


class EmptyOccurrenceTests(unittest.TestCase):
    def setUp(self):
        self.index = Index()
        root, leaf = self.index.root, self.index.leaf
        invariant = {"key": "ele-1", "expression": "hasValue() or (children().count() > id.count())",
                     "severity": "error", "source": FHIR + "Element"}
        leaf["constraint"] = [invariant]
        properties = [(root, "min", 0), (root, "max", "*"), (leaf, "min", 1),
                      (leaf, "isModifier", False), (leaf, "type", leaf["type"]), (leaf, "constraint", invariant)]
        rules = [{"element": e["id"], "path": e["path"], "kind": kind, "value": deepcopy(value)}
                 for e, kind, value in properties]
        profile = {"identity": list(IDENTITY), "unmappedRuleIDs": list(range(len(rules))), "fieldIndexes": []}
        section = {"fields": [], "profiles": [profile]}
        self.report = {"snapshots": [{"identity": list(IDENTITY), "kind": "resource", "type": "Device",
                                     "snapshotRules": list(range(len(rules)))}],
                       "rules": rules, "structuralRuleCoverage": deepcopy(section),
                       "nestedStructuralRuleCoverage": deepcopy(section), "inheritedInvariantCoverage": deepcopy(section),
                       "requiredBindingCoverage": deepcopy(section), "heartRateRuleCoverage": [],
                       "snapshotRuleDispositions": {"profiles": [{"identity": list(IDENTITY), "annotations": [], "actorPolicy": []}]}}

    def project(self):
        return empty_occurrence_projection(self.index, self.report)

    def qualified(self, url=False):
        self.setUp()
        origin, field, code = ("Extension", "url", "uri") if url else ("Element", "id", "string")
        key = (CORE, FHIR + origin, "4.0.1", "StructureDefinition")
        self.index.resolve = lambda source, canonical: [
            k for k in (CORE_ID, key) if canonical == k[1] + "|" + k[2]
        ]
        original = member(origin + "." + field, "http://hl7.org/fhirpath/System.String", minimum=int(url))
        original["type"][0]["extension"] = [{"url": FHIR + "structuredefinition-fhir-type", "valueUrl": code}]
        original["representation"] = ["xmlAttr"]
        self.index.resources[key] = resource(key, origin, [original])
        leaf = self.index.leaf
        leaf.clear()
        leaf.update(deepcopy(original), id="Device.contact." + field, path="Device.contact." + field)
        self.report["rules"][2:] = [
            {"element": leaf["id"], "path": leaf["path"], "kind": kind, "value": deepcopy(leaf[kind])}
            for kind in ("min", "max", "isModifier", "type")
        ]
        return original, leaf

    def test_qualified_absence_only_appends_to_existing_optional_routes(self):
        for url in (False, True):
            self.qualified(url)
            self.assertIsNone(family(self.report["rules"][5]))
            before = self.project()
            after = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
            for key in ("roster", "members", "steps", "path_indexes", "partitions", "bound_rules"):
                self.assertEqual(getattr(before, key), getattr(after, key))
            nodes = after.profiles[0]["nodes"]
            self.assertEqual(len(nodes), 1 if url else 2)
            for old, new in zip(before.profiles[0]["nodes"], nodes, strict=True):
                self.assertEqual(new, [*old[:3], old[3] + [5]])
            if not url:
                arm = after.members[after.steps[nodes[1][1]]["member"]]
                self.assertEqual(arm["knownNames"], ["_id", "id"])
                self.assertEqual(arm["arms"][0]["representation"], "scalar")
            repeat = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
            self.assertEqual(empty_occurrence_swift(after, "a"*64), empty_occurrence_swift(repeat, "a"*64))

    def test_qualified_routes_stay_with_each_profile(self):
        self.qualified()
        other = (IDENTITY[0], IDENTITY[1] + "-second", IDENTITY[2])
        snapshot = deepcopy(self.index.resources[(*IDENTITY, "StructureDefinition")])
        snapshot["url"] = other[1]
        self.index.resources[(*other, "StructureDefinition")] = snapshot
        for key, section in self.report.items():
            if key == "snapshots" or isinstance(section, dict) and "profiles" in section:
                rows = section if key == "snapshots" else section["profiles"]
                rows.append(dict(deepcopy(rows[0]), identity=list(other)))
        after = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
        self.assertEqual([tuple(p["identity"]) for p in after.profiles], [IDENTITY, other])
        for profile in after.profiles:
            self.assertEqual([n[3].count(5) for n in profile["nodes"]], [1, 1])

    def test_resource_id_is_excluded_even_if_type_annotations_match(self):
        for annotation in ("id", "string"):
            original, leaf = self.qualified()
            for value in (original, leaf):
                value.pop("representation")
                value["base"]["path"] = "Resource.id"
            original.update(id="Resource.id", path="Resource.id")
            key = (CORE, FHIR + "Resource", "4.0.1", "StructureDefinition")
            self.index.resources[key] = resource(key, "Resource", [original])
            self.index.resolve = lambda source, url: [k for k in (CORE_ID, key) if url == k[1] + "|" + k[2]]
            leaf.update(id="Device.id", path="Device.id")
            leaf["type"][0]["extension"][0]["valueUrl"] = annotation
            for rule in self.report["rules"][2:]:
                rule.update(element="Device.id", path="Device.id", value=deepcopy(leaf[rule["kind"]]))
            after = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
            node = after.profiles[0]["nodes"][after.path_indexes[IDENTITY]["Device.id"]]
            self.assertIn(4, node[3])
            self.assertNotIn(5, node[3])

    def test_required_url_has_no_absence_route_under_required_parent(self):
        self.qualified(url=True)
        self.index.root["min"] = self.report["rules"][0]["value"] = 1
        after = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
        self.assertFalse(any(5 in n[2] + n[3] for n in after.profiles[0]["nodes"]))

    def test_ambiguous_authority_and_duplicate_source(self):
        self.qualified()
        resolve = self.index.resolve
        self.index.resolve = lambda source, url: resolve(source, url) * 2
        self.assertEqual(empty_occurrence_projection(self.index, self.report, guarded_modifiers=True).profiles[0]["nodes"], [])
        _, leaf = self.qualified()
        self.index.resources[(*IDENTITY, "StructureDefinition")]["snapshot"]["element"].append(deepcopy(leaf))
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)

    def test_matching_but_unsupported_metadata_and_owned_rule(self):
        for extra in ({"profile": ["other"]}, {"targetProfile": ["other"]}, {"aggregation": ["bundled"]}):
            original, leaf = self.qualified()
            for types in (original["type"], leaf["type"], self.report["rules"][5]["value"]):
                types[0].update(extra)
            after = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
            self.assertFalse(any(5 in n[3] for n in after.profiles[0]["nodes"]))
        self.qualified()
        self.report["requiredBindingCoverage"]["fields"] = [{"ruleID": 5}]
        self.report["requiredBindingCoverage"]["profiles"][0]["fieldIndexes"] = [0]
        after = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
        self.assertFalse(any(5 in n[3] for n in after.profiles[0]["nodes"]))

    def test_qualified_source_and_owner_refusals(self):
        for change in (
            lambda o, e: o["type"][0]["extension"][0].update(valueUrl="id"),
            lambda o, e: e["type"][0].update(targetProfile=["other"]),
            lambda o, e: e["type"][0].update(profile=["other"]),
            lambda o, e: e["type"][0]["extension"].append(deepcopy(e["type"][0]["extension"][0])),
            lambda o, e: e["type"][0]["extension"][0].update(url="other"),
            lambda o, e: e.update(representation=[]),
            lambda o, e: self.report["rules"][5]["value"][0].update(aggregation=["contained"]),
            lambda o, e: self.report["rules"][5]["value"][0]["extension"][0].update(valueUrl="id"),
            lambda o, e: e["base"].update(path="Resource.id"),
            lambda o, e: e.update(isModifier=True),
            lambda o, e: e.update(contentReference="#other"),
            lambda o, e: self.index.root.update(isModifier=True),
            lambda o, e: self.report["nestedStructuralRuleCoverage"]["profiles"][0]["unmappedRuleIDs"].remove(5),
            lambda o, e: self.report["rules"][5].update(path="Device.other.id"),
            lambda o, e: setattr(self.index, "resolve", lambda source, canonical: []),
        ):
            original, leaf = self.qualified()
            change(original, leaf)
            after = empty_occurrence_projection(self.index, self.report, guarded_modifiers=True)
            self.assertFalse(any(5 in n[2] + n[3] for n in after.profiles[0]["nodes"]))

    def test_reached_bounds_and_descendant_required_min(self):
        projection = self.project()
        self.assertEqual(projection.roster[0][1], [[i, ["Device.contact"]] for i in range(6)])
        self.assertEqual(projection.profiles[0]["nodes"], [[0, 0, [0, 1], [2, 3, 4, 5]]])
        self.assertEqual(projection.members[0]["repeating"], True)
        self.assertEqual(projection.steps[0]["selected"], (0, None))
        self.assertEqual(empty_occurrence_swift(projection, "a"*64), empty_occurrence_swift(self.project(), "a"*64))
        self.assertEqual(base64.b64decode(encode_nodes(projection.profiles[0]["nodes"])),
                         bytes([1, 0, 0, 2, 0, 1, 4, 2, 3, 4, 5]))

    def test_snapshot_identity_duplicate_and_rule_source_fail(self):
        for mutate in (
            lambda: self.index.resources[(*IDENTITY, "StructureDefinition")].update(version="2"),
            lambda: self.index.resources[(*IDENTITY, "StructureDefinition")]["snapshot"]["element"].append(deepcopy(self.index.leaf)),
            lambda: self.index.leaf["constraint"].append(deepcopy(self.index.leaf["constraint"][0])),
            lambda: self.report["rules"][2].update(path="Device.contact.other"),
        ):
            self.setUp()
            mutate()
            with self.assertRaises(ValueError):
                self.project()

    def test_prohibited_paths_and_modifier_disagreement(self):
        for mutate in (
            lambda: self.index.leaf.update(isModifier=True),
            lambda: self.index.leaf.update(isModifier="false"),
            lambda: self.index.child.update(isModifier=True),
            lambda: self.index.leaf.update(contentReference="#Somewhere"),
            lambda: self.index.child.update(max="*"),
            lambda: self.index.leaf.update(path="Device.contact.other"),
        ):
            self.setUp()
            mutate()
            self.assertEqual(self.project().roster[0][1], [[0, ["Device.contact"]], [1, ["Device.contact"]]])

    def test_exact_invariant_type_and_owner(self):
        self.assertIsNone(family({"kind": "type", "value": [{"code": "Reference", "targetProfile": ["other"]}]}))
        changed = deepcopy(self.report["rules"][5])
        changed["value"]["expression"] += " and true"
        self.assertIsNone(family(changed))
        changed = deepcopy(self.report["rules"][5])
        changed["value"]["source"] = "https://example.test/Element"
        self.assertIsNone(family(changed))
        self.report["requiredBindingCoverage"]["fields"] = [{"ruleID": 2}]
        self.report["requiredBindingCoverage"]["profiles"][0]["fieldIndexes"] = [0]
        self.assertNotIn(2, dict(self.project().roster[0][1]))

    def test_unsupported_slice_is_not_a_route_and_core_shape_is_exact(self):
        root = self.index.root
        root.update(slicing={"ordered": False, "rules": "closed", "discriminator": [{"type": "exists", "path": "value"}]})
        slice_ = deepcopy(root)
        slice_.update(id="Device.contact:other", sliceName="other")
        self.index.resources[(*IDENTITY, "StructureDefinition")]["snapshot"]["element"].append(slice_)
        rule = {"element": slice_["id"], "path": root["path"], "kind": "min", "value": 0}
        self.report["rules"].append(rule)
        self.report["snapshots"][0]["snapshotRules"].append(6)
        for name in ("nestedStructuralRuleCoverage", "inheritedInvariantCoverage"):
            self.report[name]["profiles"][0]["unmappedRuleIDs"].append(6)
        self.assertNotIn(6, dict(self.project().roster[0][1]))
        self.assertFalse(safe(root, {**self.index.core, "id": "Device.wrong"}))


if __name__ == "__main__":
    unittest.main()
