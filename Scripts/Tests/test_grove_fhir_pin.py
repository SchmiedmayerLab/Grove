# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

import pathlib
import re
import unittest


ROOT = pathlib.Path(__file__).parents[2]
SCRIPT = (ROOT / "Scripts/validate-fhir-conformance.sh").read_text()
WORKFLOW = (ROOT / ".github/workflows/tests.yml").read_text()


def pinned(name):
    match = re.search(rf"^{name}=(\S*)$", SCRIPT, re.MULTILINE)
    assert match, f"{name} is not set in validate-fhir-conformance.sh"
    return match.group(1)


class GroveFHIRPinTests(unittest.TestCase):
    def test_the_pin_names_a_full_commit(self):
        # An empty version pins an unreleased contract by its commit alone.
        self.assertRegex(pinned("PINNED_GROVE_FHIR_VERSION"), r"^(?:\d+\.\d+\.\d+)?$")
        self.assertRegex(pinned("PINNED_GROVE_FHIR_COMMIT"), r"^[0-9a-f]{40}$")

    def test_snapshot_candidate_and_producer_catalog_share_the_pinned_revision(self):
        generator = (ROOT / "Scripts/generate_grove_fhir_profile_validation.py").read_text()
        profile = (ROOT / "Sources/GroveFHIRContract/GeneratedProfileValidation.swift").read_text()
        catalog = (ROOT / "Sources/GroveFHIRContract/Generated.swift").read_text()
        revision = re.search(r'^REVISION = "([0-9a-f]{40})"$', generator, re.MULTILINE)
        version = re.search(r'^VERSION = "([^"]+)"$', generator, re.MULTILINE)
        self.assertIsNotNone(revision)
        self.assertIsNotNone(version)
        self.assertEqual(pinned("PINNED_GROVE_FHIR_COMMIT"), revision.group(1))
        self.assertIn(f'package static let guideRevision = "{revision.group(1)}"', profile)
        self.assertIn(f'package static let guideVersion = "{version.group(1)}"', profile)
        sensor = (ROOT / "Sources/GroveSensorKitFHIR/SensorKitGenerated.swift").read_text()
        self.assertIn(f'version: "{version.group(1)}"', sensor)
        self.assertIn('sourcePrecisionAdapters: Set<String> = ["google-health-api", "oura", "withings"]', catalog)

    def test_static_invariants_share_profile_coverage_and_package_pins(self):
        generator = (ROOT / "Scripts/generate-grove-fhir-static-invariants.py").read_text()
        profile = (ROOT / "Sources/GroveFHIRContract/GeneratedProfileValidation.swift").read_text()
        static = (ROOT / "Sources/GroveFHIRContract/GeneratedStaticMobileObservationInvariants.swift").read_text()
        self.assertIn(f'REVISION = "{pinned("PINNED_GROVE_FHIR_COMMIT")}"', generator)
        coverage = re.search(r'coverageSHA256 = "([0-9a-f]{64})"', profile)
        self.assertIsNotNone(coverage)
        self.assertIn(f'coverageSHA256 = "{coverage.group(1)}"', static)
        for key in ("CORE", "MOBILE"):
            package = re.search(rf'^{key} = "([^"]+)"$', generator, re.MULTILINE)
            digest = re.search(rf'^    {key}: "([0-9a-f]{{64}})",$', generator, re.MULTILINE)
            self.assertIsNotNone(package)
            self.assertIsNotNone(digest)
            self.assertIn(f'.init(identity: "{package.group(1)}", sha256: "{digest.group(1)}")', profile)

    def test_the_workflow_defaults_to_the_pinned_ref(self):
        # A workflow default the script pins no commit for would skip the moved-tag check.
        input_defaults = re.findall(r"^\s+grove_fhir_ref:\n(?:\s+\w+:.*\n)*?\s+default: (\S+)$", WORKFLOW, re.MULTILINE)
        fallbacks = re.findall(r"inputs\.grove_fhir_ref \|\| '([^']+)'", WORKFLOW)

        self.assertEqual(len(input_defaults), 2)
        self.assertEqual(len(fallbacks), 1)
        self.assertEqual(set(input_defaults + fallbacks), {pinned("PINNED_GROVE_FHIR_VERSION") or pinned("PINNED_GROVE_FHIR_COMMIT")})


if __name__ == "__main__":
    unittest.main()
