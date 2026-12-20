# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_snapshot_disposition import dispositions, disposition_swift, profile_disposition
import test_generate_grove_fhir_heart_rate_admission as shared_tests
import generate_grove_fhir_heart_rate_admission as admission


def rule(kind, value, element, path=None):
    return {"kind": kind, "value": value, "element": element, "path": path or element, "executionStatus": "unresolved"}


def fixture():
    rules = [
        rule("constraint", {"key": "local"}, "Observation.component:correct", "Observation.component"),
        rule("condition", ["local"], "Observation.component:correct.value[x]", "Observation.component.value[x]"),
        rule("condition", ["local"], "Observation.component:other.value[x]", "Observation.component.value[x]"),
        rule("constraint", {"key": "repeated"}, "Observation"),
        rule("constraint", {"key": "repeated"}, "Observation.component:correct", "Observation.component"),
        rule("condition", ["repeated"], "Observation.component:correct.value[x]", "Observation.component.value[x]"),
        rule("isModifier", True, "Observation.status"),
        rule("isModifierReason", "status changes interpretation", "Observation.status"),
        rule("isModifierReason", "missing actual flag", "Observation.code"),
        rule("mustSupport", True, "Observation.status"),
        rule("mustSupport", False, "Observation.code"),
        rule("isModifier", False, "Observation.code"),
        rule("context", {"type": "element", "expression": "Observation"}, "$profile"),
        rule("contextInvariant", "exists()", "$profile"),
        rule("meaningWhenMissing", "ongoing", "Observation.effectivePeriod.end"),
        rule("orderMeaning", "ordered", "Observation.component"),
        rule("min", 1, "Observation.status"),
        rule("binding", {"strength": "required"}, "Observation.status"),
        rule("extension", [{"url": "https://example.org/unknown"}], "Observation"),
        rule("condition", ["unresolved"], "Observation.component"),
        rule("condition", ["local", "local"], "Observation.component:correct"),
        rule("isModifierReason", "false flag", "Observation.code"),
    ]
    snapshot = {"identity": ["package#1", "https://example.org/profile", "1"], "snapshotRules": list(range(len(rules)))}
    return {"rules": rules, "snapshots": [snapshot]}


class DispositionTests(unittest.TestCase):
    def test_only_proved_annotations_and_separate_actor_policy(self):
        report = fixture()
        before = deepcopy(report)
        row, = dispositions(report)["profiles"]
        self.assertEqual(row["annotations"], [1, 7])
        self.assertEqual(row["actorPolicy"], [9])
        self.assertEqual(row["relatedRules"], [{"ruleID": 1, "ruleIDs": [0]}, {"ruleID": 7, "ruleIDs": [6]}])
        self.assertEqual({r["ruleID"]: r["reason"] for r in row["pendingAnnotations"]}, {
            2: "unresolvedConditionTarget", 5: "ambiguousConditionTarget", 8: "unprovedModifierReasonLink",
            10: "unprovedFalseMustSupport", 19: "unresolvedConditionTarget", 20: "unsupportedConditionReference", 21: "unprovedModifierReasonLink",
        })
        self.assertEqual(report, before)
        remaining = set(report["snapshots"][0]["snapshotRules"]) - set(row["annotations"] + row["actorPolicy"])
        self.assertTrue({0, 3, 4, 6, 10, 11, 12, 13, 14, 15, 16, 17, 18} <= remaining)

    def test_duplicate_snapshot_rules_fail_closed(self):
        report = fixture()
        row = deepcopy(report["snapshots"][0])
        row["snapshotRules"].append(1)
        result = profile_disposition(row, report["rules"])
        self.assertEqual(result["unclassifiedReason"], "duplicateSnapshotRuleIDs")
        self.assertEqual(result["annotations"], [])
        self.assertEqual(result["actorPolicy"], [])

    def test_runtime_rule_cannot_be_reclassified_in_generated_table(self):
        report = fixture()
        report["snapshotRuleDispositions"] = dispositions(report)
        self.assertTrue(disposition_swift(report))
        report["snapshotRuleDispositions"]["profiles"][0]["annotations"].append(6)
        with self.assertRaisesRegex(ValueError, "unproved snapshot rule disposition table"):
            disposition_swift(report)

    def test_shared_admission_partition_preserves_every_rule_and_policy(self):
        harness = shared_tests.HeartRateAdmissionTests()
        harness.setUp()
        coverage = harness.coverage
        sample = fixture()["rules"]
        offset = len(coverage["rules"])
        coverage["rules"] += sample
        for snapshot in coverage["snapshots"]:
            snapshot["snapshotRules"] += list(range(offset, offset + len(sample)))
        coverage["snapshotRuleDispositions"] = dispositions(coverage)
        rows = list(admission.applications(coverage, harness.opaque, harness.presence))
        for _, count, owner, *_ in rows:
            self.assertEqual(owner["annotations"], {offset + i for i in (1, 7)})
            self.assertEqual(owner["actorPolicy"], {offset + 9})
            self.assertTrue({offset + i for i in (0, 6, 12, 13, 16, 17)} <= owner["unresolved"])
            self.assertEqual(count, len(set().union(*owner.values())))
            self.assertEqual(count, sum(map(len, owner.values())))
        coverage["snapshotRuleDispositions"]["profiles"][0]["annotations"].append(offset + 6)
        with self.assertRaisesRegex(ValueError, "unproved snapshot rule disposition"):
            list(admission.applications(coverage, harness.opaque, harness.presence))


if __name__ == "__main__":
    unittest.main()
