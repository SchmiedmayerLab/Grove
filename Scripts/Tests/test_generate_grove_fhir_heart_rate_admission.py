# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

import copy
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import generate_grove_fhir_heart_rate_admission as admission


def inventory():
    names = ["mobile", "imposed", "inherited", "healthkit", "withings"]
    identities = [["package#1", name, "1"] for name in names]
    static = [{"kind": "constraint", "value": {"key": key, "severity": "error"}} for key in sorted(admission.STATIC_KEYS)]
    rules = [{"kind": "other"}] * 6 + static + [{"kind": "other"}] * 7
    typed = {key: {"ruleID": index} for index, key in enumerate(sorted(admission.STATUS_CHECKS))}
    fields = {
        "structuralRuleCoverage": [{"checks": [{"ruleID": 1}, {"ruleID": 2}, {"ruleID": 3}]}],
        "nestedStructuralRuleCoverage": [{"checks": [{"ruleID": 4}]}],
        "inheritedInvariantCoverage": [{"checks": [{"ruleID": 5}]}],
        "requiredBindingCoverage": [{"ruleID": 0}, {"ruleID": 10}],
    }
    return {
        "heartRateFacts": {"mobileProfile": names[0], "imposedProfiles": names[1:2], "inheritedProfiles": names[2:3],
                           "healthKitProfile": names[3], "withingsProfile": names[4]},
        "heartRateRuleCoverage": [{"identity": identity, "mapped": dict(typed, obs6={"ruleID": 11},
            **({"mobileResult": {"ruleID": 12}} if index not in (1, 2) else {}))} for index, identity in enumerate(identities)],
        "snapshots": [{"identity": identity, "snapshotRules": list(range(17))} for identity in identities],
        "rules": rules,
        **{key: {"fields": values, "profiles": [{"identity": identity, "fieldIndexes": [0]} for identity in identities]}
           for key, values in fields.items()},
    }


class HeartRateAdmissionTests(unittest.TestCase):
    def setUp(self):
        self.coverage = inventory()
        identities = [row["identity"] for row in self.coverage["heartRateRuleCoverage"]]
        self.opaque = ({admission.canonical(identities[0]): 0}, {((0, (16,)),): 0}, {16: "opaque"})
        presence_rows = [(11, {"value": {"key": "obs-6"}}), (12, {"value": {"key": "grove-mobile-result-1"}}),
                         (13, {"value": {"key": "obs-3"}}), (14, {"value": {"key": "sqty-1"}}), (15, {"value": {"key": "sqty-1"}})]
        self.presence = (presence_rows, [(identity, (index not in (1, 2),)) for index, identity in enumerate(identities)], (), None)
        bindings = self.coverage["requiredBindingCoverage"]
        bindings["selectedSourceTypeExtensions"] = {"selected": [
            {"identity": self.coverage["heartRateRuleCoverage"][3]["identity"], "fieldIndex": 1,
             "extensionIdentity": ["extension#1", "source-type", "1"], "url": "source-type"}
        ]}
        bindings["ucumComponentApplicability"] = [
            {"identity": self.coverage["heartRateRuleCoverage"][1]["identity"], "ruleID": 10}
        ]

    def test_disjoint_snapshot_ownership_and_separate_selections(self):
        rows = list(admission.applications(self.coverage, self.opaque, self.presence))
        for _, count, groups, fallback, _, _, _, _, _ in rows:
            self.assertEqual(count, len(set().union(*groups.values())))
            self.assertEqual(count, sum(map(len, groups.values())))
            self.assertEqual(fallback, {0, 1, 2})
        self.assertEqual(rows[0][2]["staticInvariant"], {6, 7, 8, 9})
        self.assertEqual(rows[0][2]["opaque"], {16})
        self.assertEqual(rows[0][2]["presence"], {11, 12, 13, 14, 15})
        self.assertEqual(rows[0][8], {11, 12})
        self.assertEqual(rows[1][2]["presence"], {11})
        self.assertEqual(rows[1][8], {11})
        self.assertNotIn(11, rows[0][2]["typed"])
        self.assertEqual(rows[1][5], {10})
        self.assertIn(10, rows[1][2]["unresolved"])
        self.assertEqual([row["ruleID"] for row in rows[3][4]], [10])
        self.assertIn('heartRateAdmissionCoverageSHA256 = "coverage"', admission.admission_swift(self.coverage, "coverage", self.opaque, self.presence))

    def test_missing_or_duplicate_ownership_refuses_generation(self):
        for mutate in [
            lambda c: c["heartRateRuleCoverage"].pop(),
            lambda c: c["heartRateRuleCoverage"].append(c["heartRateRuleCoverage"][0]),
            lambda c: c["structuralRuleCoverage"]["fields"][0]["checks"].append({"ruleID": 3}),
            lambda c: c["nestedStructuralRuleCoverage"]["profiles"][0].update(identifierSliceBindings=[0]),
            lambda c: c["snapshots"][0]["snapshotRules"].remove(3),
            lambda c: c["rules"][6]["value"].update(severity="warning"),
        ]:
            with self.subTest(mutate=mutate):
                coverage = copy.deepcopy(self.coverage)
                mutate(coverage)
                with self.assertRaises(ValueError):
                    list(admission.applications(coverage, self.opaque, self.presence))

    def test_generic_selected_snapshot_owns_without_typed_substitutions(self):
        identity = self.coverage["heartRateRuleCoverage"][1]["identity"]
        snapshot = self.coverage["snapshots"][1]
        snapshot.update(kind="resource", snapshotPresent=True, type="DocumentReference")
        for family in ("structuralRuleCoverage", "nestedStructuralRuleCoverage", "requiredBindingCoverage"):
            profile = next(row for row in self.coverage[family]["profiles"] if row["identity"] == identity)
            profile["resourceType"] = "DocumentReference"
        presence = (self.presence[0], [row for row in self.presence[1] if row[0] != identity], (), None)
        rows = list(admission.profile_applications(self.coverage, [identity], "DocumentReference", self.opaque, presence))
        groups = rows[0][2]
        self.assertEqual(groups["typed"], set())
        self.assertEqual(groups["structural"], {1, 2, 3})
        self.assertEqual(groups["binding"], {0})
        self.assertEqual(groups["presence"], set())
        self.assertEqual(rows[0][3], set())
        self.assertEqual(sum(map(len, groups.values())), len(snapshot["snapshotRules"]))
        self.assertTrue(admission.application_rows(rows))
        for identities, resource_type in [
            ([], "DocumentReference"), ([identity, identity], "DocumentReference"),
            ([identity[:2] + ["unproved-version"]], "DocumentReference"), ([identity], "Observation"),
        ]:
            with self.assertRaises(ValueError):
                list(admission.profile_applications(self.coverage, identities, resource_type, self.opaque, presence))

    def test_applicability_does_not_discharge_membership(self):
        coverage = copy.deepcopy(self.coverage)
        coverage["requiredBindingCoverage"]["ucumComponentApplicability"][0]["ruleID"] = 4
        with self.assertRaisesRegex(ValueError, "applicability alone"):
            list(admission.applications(coverage, self.opaque, self.presence))


if __name__ == "__main__":
    unittest.main()
