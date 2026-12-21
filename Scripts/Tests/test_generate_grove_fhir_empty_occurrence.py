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

    def test_reached_bounds_and_descendant_required_min(self):
        projection = self.project()
        self.assertEqual(projection.roster[0][1], [[i, ["Device.contact"]] for i in range(6)])
        self.assertEqual(projection.profiles[0]["nodes"], [[0, 0, [0, 1], [2, 3, 4, 5]]])
        self.assertEqual(projection.members[0]["repeating"], True)
        self.assertEqual(projection.steps[0]["selected"], (0, None))
        self.assertEqual(empty_occurrence_swift(projection, "a"*64), empty_occurrence_swift(self.project(), "a"*64))
        self.assertEqual(base64.b64decode(encode_nodes(projection.profiles[0]["nodes"])),
                         bytes([1, 0, 0, 2, 0, 1, 4, 2, 3, 4, 5]))

    def test_prohibited_binding_uses_the_existing_empty_occurrence_witness(self):
        binding = {"strength": "required", "valueSet": FHIR + "example"}
        leaf = self.index.leaf
        leaf["binding"] = binding
        rule = {"element": leaf["id"], "path": leaf["path"], "kind": "binding", "value": deepcopy(binding)}
        position = len(self.report["rules"])
        self.report["rules"].append(rule)
        self.report["snapshots"][0]["snapshotRules"].append(position)
        for key in ("nestedStructuralRuleCoverage", "inheritedInvariantCoverage"):
            self.report[key]["profiles"][0]["unmappedRuleIDs"].append(position)

        profile = self.report["requiredBindingCoverage"]["profiles"][0]
        profile["inapplicable"] = [position]
        self.assertNotIn(position, dict(self.project().roster[0][1]))
        self.index.root["max"] = "0"
        self.report["rules"][1]["value"] = "0"
        projection = self.project()
        self.assertEqual(dict(projection.roster[0][1])[position], ["Device.contact"])
        self.assertIn(position, projection.profiles[0]["nodes"][0][3])

        profile["inapplicable"] = []
        self.assertNotIn(position, dict(self.project().roster[0][1]))
        profile["inapplicable"] = [position]
        leaf["isModifier"] = True
        self.assertNotIn(position, dict(self.project().roster[0][1]))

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
