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
    CORE, FHIR, empty_occurrence_projection, empty_occurrence_swift, encode_nodes, family, guarded_modifier, qualified_string, safe,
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
                       "nestedStructuralRuleCoverage": deepcopy(section), "inheritedInvariantCoverage": deepcopy(section)}

    def project(self):
        return empty_occurrence_projection(self.index, self.report)

    def test_reached_bounds_and_descendant_required_min(self):
        projection = self.project()
        self.assertEqual(projection.roster[0][1], [[i, ["Device.contact"]] for i in range(6)])
        self.assertEqual(projection.profiles[0]["nodes"], [[0, 0, [0, 1], [2, 3, 4, 5], [0, 1]]])
        self.assertEqual(projection.members[0]["repeating"], True)
        self.assertEqual(projection.steps[0]["selected"], (0, None))
        self.assertEqual(empty_occurrence_swift(projection, "a"*64), empty_occurrence_swift(self.project(), "a"*64))
        self.assertEqual(base64.b64decode(encode_nodes(projection.profiles[0]["nodes"])),
                         bytes([1, 0, 0, 2, 0, 1, 4, 2, 3, 4, 5, 2, 0, 1]))

    def test_populated_bounds_reuse_exact_existing_node_and_exclude_prior_owners(self):
        self.index.root.update(min=1, max="1")
        self.report["rules"][0]["value"] = 1
        self.report["rules"][1]["value"] = "1"
        # Without an existing optional route, the collection does not create a new node.
        self.assertEqual(self.project().profiles, [])
        self.index.leaf.update(min=0)
        self.index.child.update(min=0)
        self.index.leaf["base"]["min"] = 0
        self.report["rules"][2]["value"] = 0
        for owner in ("nestedStructuralRuleCoverage", "inheritedInvariantCoverage"):
            with self.subTest(owner=owner):
                profile = self.report[owner]["profiles"][0]
                profile["unmappedRuleIDs"].remove(0)
                projection = self.project()
                self.assertEqual(projection.profiles[0]["nodes"][0][4], [1])
                self.assertEqual(projection.steps[0]["selected"], (1, 1))
                self.assertNotIn(0, projection.bound_rules)
                profile["unmappedRuleIDs"].append(0)

    def test_sliced_collection_keeps_empty_but_not_populated_bounds(self):
        self.index.root["slicing"] = {"rules": "open"}
        node = self.project().profiles[0]["nodes"][0]
        self.assertEqual(node[2], [0, 1])
        self.assertEqual(node[4], [])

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
        for owner in ("nestedStructuralRuleCoverage", "inheritedInvariantCoverage"):
            with self.subTest(owner=owner):
                self.setUp()
                self.report[owner]["profiles"][0]["unmappedRuleIDs"].remove(2)
                self.assertNotIn(2, dict(self.project().roster[0][1]))

    def test_qualified_attribute_requires_exact_authority_and_ordinary_route(self):
        core = member("Extension.url", "http://hl7.org/fhirpath/System.String", minimum=1)
        core["type"] = [{"code": "http://hl7.org/fhirpath/System.String", "extension": [
            {"url": FHIR + "structuredefinition-fhir-type", "valueUrl": "uri"}
        ]}]
        core["representation"] = ["xmlAttr"]
        local = deepcopy(core)
        local.update(id="Device.contact.url", path="Device.contact.url")
        rule = {"element": local["id"], "path": local["path"], "kind": "type", "value": deepcopy(local["type"])}
        self.assertTrue(qualified_string(rule, local, core))
        self.assertFalse(qualified_string(rule, local, {**core, "representation": []}))
        self.assertFalse(qualified_string(rule, local, {**core, "path": "Resource.id"}))
        self.assertFalse(qualified_string(rule, {**local, "min": 0}, core))

    def test_guarded_modifier_requires_exact_core_declaration(self):
        core = member("Resource.implicitRules", "uri")
        core["isModifier"] = True
        effective = dict(core, id="Device.implicitRules", path="Device.implicitRules")
        self.assertTrue(guarded_modifier(effective, core))
        self.assertTrue(safe(effective, core, allow_guarded=True))
        self.assertFalse(safe(effective, core))
        for mutation in ({"isModifier": False}, {"sliceName": "derived"}, {"type": [{"code": "string"}]}, {"min": 1}):
            self.assertFalse(guarded_modifier({**effective, **mutation}, core))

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
