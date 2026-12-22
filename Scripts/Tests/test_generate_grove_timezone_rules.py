# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

import hashlib
import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).parents[1]))
import generate_grove_timezone_rules as generator


class TimezoneRuleTests(unittest.TestCase):
    def test_offsets_and_wall_transition_times(self):
        tail = generator.parse_tail("EET-2EEST,M3.4.4/50,M10.4.4/50")
        self.assertEqual((tail.standard, tail.daylight), (7200, 10800))
        self.assertEqual(tail.start, generator.Rule(3, 4, 4, 50 * 3600))
        self.assertEqual(generator.parse_tail("<-02>2<-01>,M3.5.0/-1,M10.5.0/0").start.seconds, -3600)
        negative_dst = generator.parse_tail("IST-1GMT0,M10.5.0,M3.5.0/1")
        self.assertEqual((negative_dst.standard, negative_dst.daylight), (3600, 0))
        self.assertEqual(generator.parse_tail("<+0545>-5:45").standard, 20700)

    def test_rejects_unmodeled_future_rule(self):
        for tail in ("ABC0DEF,J1,J365", "ABC0DEF,M3.1.0/2u,M10.1.0", "ABC0DEF,M13.1.0,M10.1.0", "ABC0DEF"):
            with self.subTest(tail=tail), self.assertRaises(ValueError):
                generator.parse_tail(tail)

    def test_verifies_exact_artifacts(self):
        with self.assertRaises(ValueError):
            generator.verified(b"altered", "0" * 64)


@unittest.skipUnless(os.getenv("GROVE_TZDATA_WHEEL") and os.getenv("GROVE_TIMEZONE_CATALOG"), "Exact timezone inputs not configured")
class PinnedTimezoneRulesTests(unittest.TestCase):
    def test_exact_inputs_and_deterministic_output(self):
        zones, links, raw = generator.load(Path(os.environ["GROVE_TIMEZONE_CATALOG"]), Path(os.environ["GROVE_TZDATA_WHEEL"]))
        packed, counts, names = generator.pack(zones, links)
        self.assertEqual((counts["zoneCount"], counts["nameCount"], counts["transitionCount"], counts["tailCount"]), (345, 598, 17085, 94))
        self.assertEqual(len(packed), 127256)
        self.assertEqual(len(names.splitlines()), 598)
        self.assertEqual(len({zone.tail for zone in zones.values() if generator.parse_tail(zone.tail).start}), 30)
        self.assertEqual(links["US/Pacific"], "America/Los_Angeles")
        actual = generator.render(zones, links)
        expected = Path(__file__).parents[2] / "Sources/GroveFHIRContract/GeneratedTimezoneRules.swift"
        self.assertEqual(actual, expected.read_text())
        with tempfile.TemporaryDirectory() as directory:
            vectors = Path(directory) / "offsets.tsv"
            count = generator.reference_vectors(zones, links, raw, vectors)
            self.assertEqual(count, 99104)
            self.assertEqual(len(set(line.split(b"\t")[0] for line in vectors.read_bytes().splitlines())), 598)
            self.assertEqual(hashlib.sha256(vectors.read_bytes()).hexdigest(),
                             "12662536bd5d12d7d1b6168c5556727f34eb1a3dacce60361fe3aa5cf8adf155")
