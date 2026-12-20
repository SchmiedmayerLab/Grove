# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
import unittest
from unittest.mock import patch

from test_generate_grove_fhir_profile_validation import CORE, GUIDE, OTHER, PROFILE, definition, generator, package
from generate_grove_fhir_ordinary_absence import ordinary_absence_projection, ordinary_absence_swift


def member(path, code, minimum=0, maximum="1"):
    return {"id": path, "path": path, "type": [{"code": code}], "isModifier": False,
            "min": minimum, "max": maximum, "base": {"path": path, "min": minimum, "max": maximum}}


class OrdinaryAbsenceTests(unittest.TestCase):
    def setUp(self):
        self.packages = {CORE: package(), GUIDE: package(CORE), OTHER: package(CORE)}
        self.index = generator.ResourceIndex(self.packages)
        self.elements = [
            member("Device.property", "BackboneElement", maximum="*"),
            member("Device.property.type", "CodeableConcept", minimum=1),
            member("Device.property.valueCode", "CodeableConcept", maximum="*"),
            member("Device.udiCarrier", "BackboneElement", maximum="*"),
            member("Device.udiCarrier.entryType", "code"),
        ]
        core = definition(generator.FHIR + "Device", deepcopy(self.elements))
        core["type"] = "Device"
        self.index.add(CORE, core)
        self.profile = definition(PROFILE, deepcopy(self.elements), version="1")
        self.profile["type"] = "Device"
        self.index.add(GUIDE, self.profile)
        self.other = deepcopy(self.profile)
        self.other["snapshot"]["element"][0]["min"] = 1
        self.index.add(OTHER, self.other)
        self.identity = [GUIDE, PROFILE, "1"]
        report = generator.inventory(self.index, [GUIDE, OTHER], self.packages, set(self.packages), {})
        direct = generator.structural_rule_coverage(self.index, report)
        nested = generator.nested_structural_rule_coverage(self.index, report, direct)
        report.update({
            "structuralRuleCoverage": direct, "nestedStructuralRuleCoverage": nested,
            "requiredBindingCoverage": {"fields": [], "profiles": []},
            "inheritedInvariantCoverage": {"fields": [], "profiles": [
                {**p, "fieldIndexes": []} for p in nested["profiles"]
            ]},
            "heartRateRuleCoverage": [], "snapshotRuleDispositions": {"profiles": []},
        })
        self.report = report
        self.core = core

    def rule_ids(self, path, *kinds):
        return {i for i, rule in enumerate(self.report["rules"]) if rule["element"] == path and rule["kind"] in kinds}

    def projected(self, identity=None):
        identity = self.identity if identity is None else identity
        result = ordinary_absence_projection(self.index, self.report)
        fields = next((p["fields"] for p in result if p["identity"] == identity), [])
        return {i for field in fields for i in field["ruleIDs"]}

    def test_exact_unique_residuals_and_parent_descriptor_reuse(self):
        before = deepcopy(self.report)
        projection = ordinary_absence_projection(self.index, self.report)
        self.assertEqual(self.report, before)
        type_ids = self.rule_ids("Device.property.type", "isModifier", "type")
        value_ids = self.rule_ids("Device.property.valueCode", "isModifier", "type", "min")
        entry_ids = self.rule_ids("Device.udiCarrier.entryType", "isModifier", "type", "min")
        self.assertEqual(self.projected(), type_ids | value_ids | entry_ids)
        self.assertEqual(self.projected([OTHER, PROFILE, "1"]), entry_ids)
        for row in projection:
            ids = [i for field in row["fields"] for i in field["ruleIDs"]]
            self.assertEqual(len(ids), len(set(ids)))
            for field in row["fields"]:
                self.assertEqual(field["ruleIDs"], sorted(field["ruleIDs"]))
                descriptor = self.report["nestedStructuralRuleCoverage"]["fields"][field["fieldIndex"]]
                self.assertNotIn("identifierSliceBindingField", descriptor)
                self.assertEqual(field["parentBounds"], [(0, None)])
        swift = ordinary_absence_swift(projection, "a" * 64)
        self.assertIn('"example.guide#1","https://example.org/Profile","1"', swift)
        self.assertIn('"example.other#1","https://example.org/Profile","1"', swift)

    def test_mutated_effective_and_core_paths_defer(self):
        path = "Device.property.type"
        ids = self.rule_ids(path, "isModifier", "type")
        effective = self.profile["snapshot"]["element"]
        core = self.core["snapshot"]["element"]
        for element, change in [
            (effective[0], {"slicing": {"rules": "open"}}),
            (effective[0], {"sliceName": "slice"}),
            (effective[0], {"contentReference": "#Device.property"}),
            (effective[0], {"isModifier": True}),
            (effective[0], {"min": 1}),
            (effective[0], {"max": "0"}),
            (effective[0], {"base": {"path": "Device.property", "min": 0, "max": "1"}}),
            (effective[1], {"path": "Device.property.type[x]"}),
            (effective[1], {"type": [{"code": "CodeableConcept", "profile": ["https://example.org/T"]}]}),
            (effective[1], {"type": [{"code": "CodeableConcept", "targetProfile": ["https://example.org/T"]}]}),
            (effective[1], {"type": [{"code": "Reference"}]}),
            (effective[1], {"contentReference": "#Device.property.type"}),
            (core[0], {"max": "1"}),
            (core[1], {"type": []}),
        ]:
            with self.subTest(change=change), patch.dict(element, change):
                self.assertTrue(ids.isdisjoint(self.projected()))
        for sliced_id in ("Device.property:some", "Device.property:some/reslice"):
            with self.subTest(sliced_id=sliced_id):
                effective.append({**effective[0], "id": sliced_id})
                try:
                    self.assertTrue(ids.isdisjoint(self.projected()))
                finally:
                    effective.pop()
        core.append({**core[0], "id": "Device.property:some/reslice"})
        try:
            self.assertTrue(ids.isdisjoint(self.projected()))
        finally:
            core.pop()
        with patch.dict(core[1], {"id": "Device.property.other"}):
            self.assertTrue(ids.isdisjoint(self.projected()))

    def test_prior_ownership_and_noneligible_rules_are_preserved(self):
        ids = self.rule_ids("Device.property.type", "isModifier", "type")
        self.report["snapshotRuleDispositions"]["profiles"].append({
            "identity": self.identity, "annotations": [min(ids)], "actorPolicy": [max(ids)],
        })
        self.assertTrue(ids.isdisjoint(self.projected()))
        self.assertTrue(self.rule_ids("Device.property.type", "max", "min").isdisjoint(self.projected()))
        eligible = self.rule_ids("Device.udiCarrier.entryType", "type")
        self.report["heartRateRuleCoverage"].append({"identity": self.identity,
            "mapped": {"typed": {"ruleID": next(iter(eligible))}}})
        self.assertTrue(eligible.isdisjoint(self.projected()))
        other_ids = self.projected()
        self.assertTrue(other_ids)

    def test_stale_rule_and_duplicate_snapshot_are_rejected(self):
        identifier, = self.rule_ids("Device.property.type", "type")
        rule = self.report["rules"][identifier]
        with patch.dict(rule, {"value": [{"code": "Quantity"}]}):
            with self.assertRaisesRegex(ValueError, "disagrees with source"):
                self.projected()
        snapshot = next(p for p in self.report["snapshots"] if p["identity"] == self.identity)
        snapshot["snapshotRules"].append(identifier)
        with self.assertRaisesRegex(ValueError, "duplicate snapshot obligation"):
            self.projected()


if __name__ == "__main__":
    unittest.main()
