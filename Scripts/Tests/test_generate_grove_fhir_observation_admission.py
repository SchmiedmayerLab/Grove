# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Offline checks against the independently retained exact guide coverage."""

import hashlib
import json
import os
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_heart_rate_admission import projections
from generate_grove_fhir_observation_admission import observation_projection, observation_selection, observation_swift


@unittest.skipUnless(os.environ.get("GROVE_OBSERVATION_COVERAGE"), "requires exact retained coverage")
class ObservationAdmissionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        raw = Path(os.environ["GROVE_OBSERVATION_COVERAGE"]).read_bytes()
        cls.sha = hashlib.sha256(raw).hexdigest()
        if cls.sha != "4332229810baafeda3359aeb05653a21d6d9ce41d5b836321a18b1e4f655a05a":
            raise ValueError("wrong 66a guide coverage")
        cls.coverage = json.loads(raw)
        cls.scope = json.loads(Path(os.environ["GROVE_OBSERVATION_SCOPE"]).read_bytes())
        packages = Path(os.environ["GROVE_OBSERVATION_PACKAGES"])
        cls.opaque, cls.presence = projections(cls.coverage, packages / "hl7.fhir.r4.core-4.0.1.tgz",
                                               packages / "org.grovealliance.fhir.mobile-0.10.0.tgz")

    def test_exact_direct_inventory_and_partition(self):
        rows, applications = observation_projection(self.coverage, self.opaque, self.presence)
        expected = {tuple(row["identity"]) for row in self.scope["profiles"]
                    if row["resourceType"] == "Observation" and row["kind"] == "resource"}
        self.assertEqual(self.scope["coverageSHA256"], self.sha)
        self.assertEqual({tuple(row["identity"]) for row in rows}, expected)
        self.assertEqual(len(rows), 250)
        self.assertEqual(sum(row["selectable"] for row in rows), 248)
        self.assertEqual(len(applications), 255)
        snapshots = {tuple(row["identity"]): set(row["snapshotRules"]) for row in self.coverage["snapshots"]}
        for identity, count, owner, *_ in applications:
            self.assertEqual(set.union(*owner.values()), snapshots[tuple(identity)])
            self.assertEqual(sum(map(len, owner.values())), count)
            self.assertTrue(owner["unresolved"])
        self.assertFalse(self.coverage["nativeAdmissionQualified"])

    def test_imposed_and_inherited_are_distinct(self):
        rows = observation_selection(self.coverage)
        bp, = [row for row in rows if row["identity"][1].endswith("/grove-mobile-blood-pressure")]
        self.assertEqual([identity[1] for identity in bp["imposed"]], ["http://hl7.org/fhir/StructureDefinition/bp"])
        self.assertNotIn(bp["imposed"][0], bp["inherited"])
        # A base-only profile cannot acquire an independent plan because a descendant claims it.
        self.assertEqual({row["identity"][1].rsplit("/", 1)[1] for row in rows if not row["selectable"]},
                         {"grove-mobile-observation", "providers-observation"})

    def test_deterministic_render_and_missing_reference(self):
        first = observation_swift(self.coverage, self.sha, self.opaque, self.presence, {})
        second = observation_swift(self.coverage, self.sha, self.opaque, self.presence, {})
        self.assertEqual(first, second)
        row = next(row for row in self.coverage["snapshots"]
                   if row["identity"][1].endswith("/grove-mobile-blood-pressure"))
        index = next(index for index in row["references"]
                     if self.coverage["references"][index]["relation"] == "imposed")
        reference = self.coverage["references"][index]
        previous = reference["resolution"]
        try:
            reference["resolution"] = "unresolved"
            with self.assertRaisesRegex(ValueError, "unresolved base or imposed"):
                observation_selection(self.coverage)
        finally:
            reference["resolution"] = previous


if __name__ == "__main__":
    unittest.main()
