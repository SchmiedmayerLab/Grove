# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

import os
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).parents[1]))
import generate_grove_fhir_provenance_validation as generator

EVIDENCE = os.environ.get("GROVE_PROFILE_SOURCE_EVIDENCE")
ASSETS = os.environ.get("GROVE_PROFILE_VALIDATOR_ASSETS")


@unittest.skipUnless(EVIDENCE and ASSETS, "exact guide and validator assets are required")
class ProvenanceGenerationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        _, packages, archives, cls.roots, closure, _ = generator.base.verify_public_source(Path(EVIDENCE), Path(ASSETS))
        cls.index = generator.base.load_resources(
            packages, archives, closure, Path(ASSETS), additional_terminology=generator.TERMINOLOGY)

    def test_exact_generated_output(self):
        facts, profiles = generator.facts(self.index, self.roots)
        self.assertEqual(facts["entityRole"], "source")
        self.assertEqual(facts["activity"]["display"], "Transform/Translate Record Lifecycle Event")
        self.assertEqual(profiles[generator.PROVIDERS], generator.WITHINGS_OBSERVATION)
        generated = Path(__file__).resolve().parents[2] / "Sources/GroveFHIRContract/GeneratedProvenanceValidation.swift"
        self.assertEqual(generator.swift(facts, profiles), generated.read_text())

    def test_record_version_cardinality_changes_refuse_generation(self):
        key, definition = generator.base.guide_profile(self.index, self.roots, generator.MOBILE)
        row = generator.base.rows(definition)["Provenance.extension:recordVersion"]
        self.assertIn(key, self.index.resources)
        old = row["min"]
        try:
            row["min"] = 0
            with self.assertRaisesRegex(ValueError, "recordVersion"):
                generator.facts(self.index, self.roots)
        finally:
            row["min"] = old

    def test_required_source_role_binding_cannot_be_downgraded(self):
        _, definition = generator.base.guide_profile(self.index, self.roots, generator.MOBILE)
        binding = generator.base.rows(definition)["Provenance.entity.role"]["binding"]
        old = binding["strength"]
        try:
            binding["strength"] = "extensible"
            with self.assertRaisesRegex(ValueError, "provenance-entity-role"):
                generator.facts(self.index, self.roots)
        finally:
            binding["strength"] = old

    def test_withings_claim_must_derive_from_allowed_target(self):
        _, definition = generator.base.guide_profile(self.index, self.roots, generator.WITHINGS_OBSERVATION)
        old = definition["baseDefinition"]
        try:
            definition["baseDefinition"] = generator.R4 + "Observation"
            with self.assertRaisesRegex(ValueError, "withings-observation"):
                generator.facts(self.index, self.roots)
        finally:
            definition["baseDefinition"] = old
