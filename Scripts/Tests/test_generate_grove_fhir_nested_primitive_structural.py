# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import generate_grove_fhir_nested_primitive_structural as primitive


class NestedPrimitiveTests(unittest.TestCase):
    def setUp(self):
        self.identity = ["example#1", "https://example.org/fhir/StructureDefinition/example", "1"]
        self.parent = {"id": "Questionnaire.item", "path": "Questionnaire.item", "min": 0, "max": "*",
                       "base": {"path": "Questionnaire.item", "max": "*"}, "type": [{"code": "BackboneElement"}]}
        self.target = {"id": "Questionnaire.item.linkId", "path": "Questionnaire.item.linkId", "min": 1, "max": "1",
                       "base": {"path": "Questionnaire.item.linkId", "max": "1"}, "type": [{"code": "string"}]}
        self.key = (primitive.CORE, "http://hl7.org/fhir/StructureDefinition/string", "4.0.1", "StructureDefinition")
        self.authority = {"string.value": {"type": [{"extension": [
            {"url": "http://hl7.org/fhir/StructureDefinition/regex", "valueString": primitive.PRIMITIVE_REGEX["string"]}
        ]}]}}
        self.index = type("Index", (), {"resources": {self.key: {"kind": "primitive-type", "type": "string"},
            (*self.identity, "StructureDefinition"): {"snapshot": {"element": [self.parent, self.target]}}}})()
        self.snapshot = {"identity": self.identity, "type": "Questionnaire", "snapshotRules": [0, 1, 2, 3]}
        self.originals = deepcopy([self.parent, self.target])

    def path(self, sliced=frozenset()):
        elements = {e["id"]: e for e in (self.parent, self.target)}
        return primitive.ordinary_primitive_path(self.index, self.identity, self.snapshot, elements, sliced, self.target, {})

    def test_exact_path_and_primitive_authority(self):
        with patch.object(primitive, "core_structural_chain", return_value=self.originals), \
                patch.object(primitive, "core_definition", return_value=(self.key, self.authority)):
            shapes, code = self.path()
            self.assertEqual(code, "string")
            self.assertEqual(shapes, [{"field": "item", "repeating": True, "wireKind": "object"},
                                      {"field": "linkId", "repeating": False, "wireKind": "string"}])
            self.assertIsNone(self.path({self.target["id"]}))
            self.authority["string.value"]["type"][0]["extension"][0]["valueString"] = "unproved"
            self.assertIsNone(self.path())

    def test_ambiguous_prohibited_or_semantic_type_remain_unmapped(self):
        mutations = [
            lambda: self.target.update(type=[{"code": "uri"}]),
            lambda: self.target.update(type=[{"code": "string", "profile": ["https://example.org/type"]}]),
            lambda: self.target.update(max="0"),
            lambda: self.parent.update(max="0"),
            lambda: self.parent.update(slicing={"rules": "open"}),
            lambda: self.target.update(contentReference="#Questionnaire.item"),
            lambda: self.target.update(id="Questionnaire.item.linkId:someSlice"),
            lambda: self.target["base"].update(max="*"),
        ]
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                self.setUp()
                mutation()
                with patch.object(primitive, "core_structural_chain", return_value=self.originals), \
                        patch.object(primitive, "core_definition", return_value=(self.key, self.authority)):
                    self.assertIsNone(self.path())

    def test_append_preserves_cardinality_annotation_and_actor_owners(self):
        def rule(kind, value):
            return {"kind": kind, "element": self.target["id"], "path": self.target["path"], "value": value}
        rules = [rule("type", self.target["type"]), rule("min", 1), rule("condition", ["ele-1"]), rule("mustSupport", True)]
        existing = {"field": "linkId", "repeating": False, "wireKind": "string", "parents": [
            {"field": "item", "repeating": True, "wireKind": "object"}], "checks": [{"ruleID": 1, "predicate": "minimum", "bound": 1}]}
        report = {"snapshots": [self.snapshot], "rules": rules, "heartRateRuleCoverage": [],
                  "snapshotRuleDispositions": {"profiles": [{"identity": self.identity, "annotations": [2], "actorPolicy": [3]}]},
                  "structuralRuleCoverage": {"fields": [], "profiles": [{"identity": self.identity, "fieldIndexes": []}]},
                  "nestedStructuralRuleCoverage": {"scope": "prior", "fields": [existing], "profiles": [{"identity": self.identity, "fieldIndexes": [0], "unmappedRuleIDs": [0, 2, 3]}]},
                  "inheritedInvariantCoverage": {"fields": [], "profiles": [{"identity": self.identity, "fieldIndexes": [], "unmappedRuleIDs": [0, 2, 3]}]},
                  "requiredBindingCoverage": {"fields": [], "profiles": [{"identity": self.identity, "fieldIndexes": []}]}}
        original = deepcopy(report)
        with patch.object(primitive, "core_structural_chain", return_value=self.originals), \
                patch.object(primitive, "core_definition", return_value=(self.key, self.authority)):
            apps = primitive.append_nested_primitive_types(self.index, report)
        self.assertEqual(apps, [(tuple(self.identity), 0, 1)])
        self.assertEqual(report["nestedStructuralRuleCoverage"]["fields"][0], existing)
        self.assertEqual(report["nestedStructuralRuleCoverage"]["fields"][1]["checks"], [{"ruleID": 0, "predicate": "primitiveType", "value": "string"}])
        self.assertEqual(report["nestedStructuralRuleCoverage"]["profiles"][0]["unmappedRuleIDs"], [2, 3])
        self.assertEqual(report["inheritedInvariantCoverage"]["profiles"][0]["unmappedRuleIDs"], [2, 3])
        for key in ("snapshots", "rules", "snapshotRuleDispositions", "structuralRuleCoverage", "requiredBindingCoverage"):
            self.assertEqual(report[key], original[key])


if __name__ == "__main__":
    unittest.main()
