# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Focused source orchestration controls; no real generator or compiler is launched."""

from contextlib import ExitStack, redirect_stderr
from copy import deepcopy
import io
import json
from pathlib import Path
import runpy
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import sentinel, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import generate_grove_fhir_profile_validation as profiles
import generate_grove_fhir_full_guide as full
import generate_grove_fhir_adapter_resource_admission as adapter
import generate_grove_fhir_observation_admission as observation
import generate_opaque_identifier_plans as opaque


def encoded(report):
    return (profiles.canonical_json(report) + "\n").encode()


class FullGuideTests(unittest.TestCase):
    def setUp(self):
        self.coverage = {"guideRevision": profiles.REVISION, "nativeAdmissionQualified": False}
        self.raw = encoded(self.coverage)
        self.sha = profiles.digest(self.raw)
        self.claims = {"observationAdapterClaim": {}, "sensorRecordingDocumentClaim": {"profiles": ["sensor"]}}
        self.protocol = {"lifecycle": {"active": {"adapterOnlyOutputProfileClaims": {}}}}
        self.files = {
            "catalog/measurement-catalog.json": b"{}",
            "catalog/profile-claims.json": encoded(self.claims),
            "catalog/healthkit-adapter.json": b"{}",
            "catalog/providers-adapter.json": b"{}",
            "catalog/exchange-protocol.json": encoded(self.protocol),
            profiles.MDC_CATALOG: b"{}",
        }
        self.archives = {full.CORE: Path("packages/core.tgz"), full.MOBILE: Path("packages/mobile.tgz")}

    def test_full_admission_order_and_single_shared_input(self):
        renderers = [
            ("generate_grove_fhir_heart_rate_admission.admission_swift", "wearable"),
            ("generate_grove_fhir_clinical_admission.clinical_swift", "clinical"),
            ("generate_grove_fhir_clinical_admission.recording_swift", "recording"),
            ("generate_grove_fhir_questionnaire_admission.questionnaire_swift", "questionnaire"),
            ("generate_grove_fhir_study_admission.study_swift", "study"),
            ("generate_grove_fhir_adapter_resource_admission.adapter_resource_swift", "adapter"),
            ("generate_grove_fhir_observation_admission.observation_swift", "observation"),
            ("generate_grove_fhir_active_provenance.active_provenance_swift", "active"),
            ("generate_grove_fhir_retraction_admission.retraction_swift", "retraction"),
        ]
        with ExitStack() as stack:
            render = {name: stack.enter_context(patch(path, return_value=name + "|")) for path, name in renderers}
            projections = stack.enter_context(patch("generate_grove_fhir_heart_rate_admission.projections",
                                                     return_value=(sentinel.opaque, sentinel.presence)))
            domain = stack.enter_context(patch("generate_grove_fhir_domain_containment.inventory_applications",
                                                return_value=(sentinel.kinds, sentinel.groups, sentinel.domain)))
            actual = full.admission_tables(sentinel.index, sentinel.roots, self.coverage, self.raw,
                                           self.archives, self.claims, self.protocol)
            self.assertEqual(actual, "wearable|clinical|recording|questionnaire|study|adapter|observation|active|retraction|")
            projections.assert_called_once_with(self.coverage, self.archives[full.CORE], self.archives[full.MOBILE])
            domain.assert_called_once_with(self.coverage, self.archives[full.CORE], Path("packages"), profiles.REVISION)
            shared = (sentinel.index, sentinel.roots, self.coverage)
            render["wearable"].assert_called_once_with(self.coverage, self.sha, sentinel.opaque, sentinel.presence)
            render["clinical"].assert_called_once_with(*shared, self.claims, sentinel.opaque, sentinel.presence,
                                                       sentinel.domain, profiles.REVISION, self.sha)
            render["recording"].assert_called_once_with(*shared, self.claims, sentinel.opaque, sentinel.presence,
                                                         profiles.REVISION, self.sha)
            render["questionnaire"].assert_called_once_with(*shared, self.claims, sentinel.opaque, sentinel.presence,
                                                            sentinel.domain, profiles.REVISION, self.sha)
            render["study"].assert_called_once_with(*shared, sentinel.opaque, sentinel.presence,
                                                     sentinel.domain, profiles.REVISION, self.sha)
            render["adapter"].assert_called_once_with(*shared, self.claims, self.protocol,
                                                       sentinel.opaque, sentinel.presence, coverage_sha=self.sha)
            render["observation"].assert_called_once_with(self.coverage, self.sha, sentinel.opaque, sentinel.presence)
            render["active"].assert_called_once_with(self.coverage, self.claims, sentinel.opaque, sentinel.presence, self.sha)
            render["retraction"].assert_called_once_with(*shared, self.protocol, sentinel.opaque, sentinel.presence, profiles.REVISION, self.sha)

    def test_wrong_or_qualified_coverage_fails_before_projection(self):
        for report, raw in ((self.coverage, self.raw + b" "),
                            (dict(self.coverage, nativeAdmissionQualified=True), self.raw),
                            (dict(self.coverage, guideRevision="wrong"), self.raw)):
            with patch("generate_grove_fhir_heart_rate_admission.projections") as projection:
                with self.assertRaisesRegex(ValueError, "unbound full-guide coverage"):
                    full.admission_tables(sentinel.index, sentinel.roots, report, raw,
                                          self.archives, self.claims, self.protocol)
                projection.assert_not_called()

    def test_verified_archive_mode_reuses_index_for_provenance(self):
        packages, archives, roots, closure = sentinel.packages, self.archives, sentinel.roots, sentinel.closure
        source = type("Source", (), {"machine": self.files})()
        with patch.object(profiles, "verify_public_source", return_value=(source, packages, archives, roots, closure, "timezone")), \
                patch.object(profiles, "load_resources", return_value=sentinel.index) as load, \
                patch.object(profiles, "generate_from_index", return_value=("profile", "coverage")) as generate, \
                patch("generate_grove_fhir_provenance_validation.facts", return_value=(sentinel.facts, sentinel.targets)) as facts, \
                patch("generate_grove_fhir_provenance_validation.swift", return_value="provenance"):
            result = profiles.generate_source(Path("source"), Path("assets"))
            self.assertEqual(result, ("profile", "coverage", "timezone", "provenance"))
            from generate_grove_fhir_provenance_validation import TERMINOLOGY
            load.assert_called_once_with(packages, archives, closure, Path("assets"), additional_terminology=TERMINOLOGY)
            generate.assert_called_once_with(sentinel.index, archives, roots, closure, Path("assets"), self.files, profiles.SOURCE_EVIDENCE_SHA)
            facts.assert_called_once_with(sentinel.index, roots)

    def test_legacy_machine_archive_carries_both_complete_catalogs(self):
        def machine(files):
            data = io.BytesIO()
            with tarfile.open(fileobj=data, mode="w:gz") as archive:
                for name, raw in files.items():
                    member = tarfile.TarInfo(name)
                    member.size = len(raw)
                    archive.addfile(member, io.BytesIO(raw))
            return data.getvalue()
        with tempfile.TemporaryDirectory() as path:
            evidence = Path(path)
            archive = evidence / "machine.tgz"
            data = machine(self.files)
            archive.write_bytes(data)
            provenance = {"machineContracts": {"archive": archive.name, "archiveSha256": profiles.digest(data)}}
            self.assertEqual(profiles.producer_catalogs(evidence, provenance), self.files)
            with patch.object(profiles, "load_packages", return_value=(sentinel.packages, self.archives, sentinel.roots,
                                                                        sentinel.closure, provenance)), \
                    patch.object(profiles, "load_resources", return_value=sentinel.index) as load, \
                    patch.object(profiles, "generate_from_index", return_value=("profile", "coverage")) as generate:
                self.assertEqual(profiles.generate(evidence, Path("assets")), ("profile", "coverage"))
                load.assert_called_once()
                generate.assert_called_once_with(sentinel.index, self.archives, sentinel.roots,
                                                 sentinel.closure, Path("assets"), self.files, None)
            duplicate = dict(self.files)
            del duplicate["catalog/exchange-protocol.json"]
            data = machine(duplicate)
            archive.write_bytes(data)
            provenance["machineContracts"]["archiveSha256"] = profiles.digest(data)
            with self.assertRaisesRegex(ValueError, "catalog"):
                profiles.producer_catalogs(evidence, provenance)

    def test_append_only_descriptors_and_residual_gate(self):
        identity = ["package", "canonical", "version"]
        old = {"family": {"fields": [{"ruleID": 1, "table": 0}], "tables": ["existing"],
                          "profiles": [{"identity": identity, "fieldIndexes": [0],
                                        "unmapped": [{"ruleID": 2, "reason": "unmapped"}, {"ruleID": 3, "reason": "unmapped"}]}]}}
        old["rules"] = [{"element": "unused"}] * 4
        new = deepcopy(old)
        new["family"]["fields"].append({"ruleID": 2, "table": 1})
        new["family"]["tables"].append("appended")
        new["family"]["profiles"][0]["fieldIndexes"].append(1)
        new["family"]["profiles"][0]["unmapped"] = [{"ruleID": 3, "reason": "unmapped"}]
        self.assertEqual(full.check_extension(old, new, "family", ("fields", "tables"), "unmapped"),
                         [(tuple(identity), 2, 1, {"ruleID": 2, "table": 1})])
        for mutation in ("field", "table", "prior_index", "drop_residual", "change_residual", "unused_field", "unused_table"):
            changed = deepcopy(new)
            if mutation == "field":
                changed["family"]["fields"][0]["ruleID"] = 9
            elif mutation == "table":
                changed["family"]["tables"][0] = "changed"
            elif mutation == "prior_index":
                changed["family"]["profiles"][0]["fieldIndexes"] = [1]
            elif mutation == "drop_residual":
                changed["family"]["profiles"][0]["unmapped"] = []
            elif mutation == "change_residual":
                changed["family"]["profiles"][0]["unmapped"][0]["reason"] = "changed"
            elif mutation == "unused_field":
                changed["family"]["fields"].append({"ruleID": 4, "table": 1})
            else:
                changed["family"]["tables"].append("unused")
            with self.assertRaises(ValueError):
                full.check_extension(old, changed, "family", ("fields", "tables"), "unmapped")
        with self.assertRaisesRegex(ValueError, "unexpected prior"):
            full.verify_append_only(self.raw, self.raw)

    def test_explicit_coverage_digest_propagates_into_sidecars_and_adapter(self):
        with patch.object(adapter, "selections", return_value=[("Specimen", ["package", "canonical", "version"])]), \
             patch.object(adapter, "profile_applications", return_value=[sentinel.application]), \
             patch.object(adapter, "application_rows", return_value=["row"]), \
             patch.object(adapter, "residual_registration", return_value="six-rule-registration"):
            text = adapter.adapter_resource_swift(sentinel.index, sentinel.roots, self.coverage, self.claims,
                                                  self.protocol, sentinel.opaque, sentinel.presence, coverage_sha=self.sha)
            self.assertIn(self.sha, text)
            self.assertIn("six-rule-registration", text)
            with self.assertRaises(ValueError):
                adapter.adapter_resource_swift(sentinel.index, sentinel.roots, self.coverage, self.claims,
                                               self.protocol, sentinel.opaque, sentinel.presence)
        with self.assertRaisesRegex(ValueError, "unbound Observation"):
            observation.observation_swift(self.coverage, "0" * 64, sentinel.opaque, sentinel.presence)
        with patch.object(opaque, "plans", return_value=({}, (), {})):
            self.assertIn(self.sha, opaque.render(self.raw, expected_coverage=self.sha))
            with self.assertRaises(ValueError):
                opaque.render(self.raw)

    def test_bundle_rebind_only_exact_allowlist_entry(self):
        text = f'prefix\n        "{profiles.REVISION}": ["{full.PRIOR_COVERAGE}"],\nsuffix\n'
        with patch.object(full, "PRIOR_BUNDLE_CATALOG", profiles.digest(text.encode())), \
                patch.object(full, "FULL_COVERAGE", self.sha):
            result = full.rebind_bundle_catalog(text, self.sha)
            self.assertEqual(result, text.replace(full.PRIOR_COVERAGE + '"', full.PRIOR_COVERAGE + '", "' + self.sha + '"'))
            self.assertEqual(full.rebind_bundle_catalog(result, self.sha), result)
            with self.assertRaises(ValueError):
                full.rebind_bundle_catalog(text + "changed", self.sha)

    def test_bundle_rebind_requires_intermediate_full_guide_pin(self):
        one = f'prefix\n        "{profiles.REVISION}": ["{full.PRIOR_COVERAGE}"],\nsuffix\n'
        two = one.replace(full.PRIOR_COVERAGE + '"', full.PRIOR_COVERAGE + '", "' + full.FULL_COVERAGE + '"')
        with patch.object(full, "PRIOR_BUNDLE_CATALOG", profiles.digest(one.encode())), \
                patch.object(full, "FULL_BUNDLE_CATALOG", profiles.digest(two.encode())):
            self.assertEqual(full.rebind_bundle_catalog(one, full.FULL_COVERAGE), two)
            with self.assertRaises(ValueError):
                full.rebind_bundle_catalog(one, full.PRIMITIVE_COVERAGE)
            three = full.rebind_bundle_catalog(two, full.PRIMITIVE_COVERAGE)
            self.assertEqual(full.rebind_bundle_catalog(three, full.PRIMITIVE_COVERAGE), three)
            for invalid in (two + "changed", three + "changed"):
                with self.assertRaises(ValueError):
                    full.rebind_bundle_catalog(invalid, full.PRIMITIVE_COVERAGE)
            with self.assertRaises(ValueError):
                full.rebind_bundle_catalog(one, "0" * 64)

    def test_combined_bundle_rebind_preserves_exact_full_guide_pin(self):
        one = f'prefix\n        "{profiles.REVISION}": ["{full.PRIOR_COVERAGE}"],\nsuffix\n'
        two = one.replace(full.PRIOR_COVERAGE + '"', full.PRIOR_COVERAGE + '", "' + full.FULL_COVERAGE + '"')
        with patch.object(full, "PRIOR_BUNDLE_CATALOG", profiles.digest(one.encode())), \
                patch.object(full, "FULL_BUNDLE_CATALOG", profiles.digest(two.encode())):
            three = full.rebind_bundle_catalog(two, full.COMBINED_COVERAGE)
            self.assertIn(full.FULL_COVERAGE, three)
            self.assertIn(full.COMBINED_COVERAGE, three)
            self.assertNotIn(full.PRIMITIVE_COVERAGE, three)
            self.assertEqual(full.rebind_bundle_catalog(three, full.COMBINED_COVERAGE), three)
            for invalid in (one, two + "changed", three + "changed"):
                with self.assertRaises(ValueError):
                    full.rebind_bundle_catalog(invalid, full.COMBINED_COVERAGE)

    def test_static_output_uses_same_coverage_and_compiler_for_all_plan_families(self):
        path = Path(__file__).resolve().parents[1] / "generate-grove-fhir-static-invariants.py"
        scope = runpy.run_path(str(path))
        with patch.dict(scope["render_all"].__globals__, {"render": lambda *args: "wearable"}), \
                patch("generate_grove_fhir_domain_containment.render_domain_containment", return_value="domain") as domain, \
                patch("generate_grove_fhir_audiogram_plan.audiogram_swift", return_value="\naudiogram") as audiogram:
            result = scope["render_all"](self.raw, self.archives[full.CORE], self.archives[full.MOBILE], Path("compiler"))
            self.assertEqual(result, "wearable\ndomain\naudiogram")
            domain.assert_called_once_with(self.raw, self.archives[full.CORE], Path("packages"), Path("compiler"), profiles.REVISION)
            audiogram.assert_called_once_with(self.coverage, Path("compiler"))

    def test_static_payload_gate_rejects_stale_inventory_or_bytes_without_compiler(self):
        from generate_grove_fhir_audiogram_plan import PROFILE, KEY, RULE, PLAN
        root = Path(__file__).resolve().parents[2]
        script = root / "Scripts/generate-grove-fhir-static-invariants.py"
        function = runpy.run_path(str(script))["verify_static_pins"]
        text = (root / "Sources/GroveFHIRContract/GeneratedStaticMobileObservationInvariants.swift").read_text()
        coverage = full.REQUIRED_BINDING_COVERAGE
        function(text, coverage)
        with self.assertRaisesRegex(ValueError, "inventory pin"):
            function(text, full.DIRECT_PRIMITIVE_COVERAGE)
        marker = "enum GeneratedAudiogramInvariant {"
        prefix, audiogram = text.split(marker)
        marker2 = "\nenum GeneratedAudiogramValues {"
        invariant, values = audiogram.split(marker2)
        first_payload = prefix.split('base64: """', 1)[1].split('"""', 1)[0]
        changed_payload = first_payload.replace(first_payload.strip()[0], "Z" if first_payload.strip()[0] != "Z" else "Y", 1)
        with self.assertRaisesRegex(ValueError, "payload"):
            function(prefix.replace(first_payload, changed_payload, 1) + marker + audiogram, coverage)
        invariant_payload = invariant.split('planBase64 = """', 1)[1].split('"""', 1)[0]
        changed_invariant_payload = invariant_payload.replace(invariant_payload.strip()[0], "Z" if invariant_payload.strip()[0] != "Z" else "Y", 1)
        for changed in ("", marker + invariant + marker + audiogram,
                        marker + invariant.replace(invariant_payload, changed_invariant_payload, 1) + marker2 + values,
                        marker + invariant.replace(coverage, full.DIRECT_PRIMITIVE_COVERAGE) + marker2 + values,
                        marker + invariant.replace(f"rule = {RULE}", "rule = 1") + marker2 + values,
                        marker + invariant.replace(KEY, "foreign") + marker2 + values,
                        marker + invariant.replace(PROFILE[1], "foreign") + marker2 + values,
                        marker + invariant.replace(PLAN, "0" * 64) + marker2 + values,
                        marker + invariant + marker2 + values.replace(coverage, full.DIRECT_PRIMITIVE_COVERAGE)):
            with self.assertRaises(ValueError):
                function(prefix + changed, coverage)

    def test_direct_primitive_bundle_rebind_preserves_every_historical_pin(self):
        prefix = f'prefix\n        "{profiles.REVISION}": ["{full.PRIOR_COVERAGE}", "{full.FULL_COVERAGE}", "{full.COMBINED_COVERAGE}"],\nsuffix\n'
        with patch.object(full, "COMBINED_BUNDLE_CATALOG", profiles.digest(prefix.encode())):
            updated = full.rebind_bundle_catalog(prefix, full.DIRECT_PRIMITIVE_COVERAGE)
            for pin in (full.PRIOR_COVERAGE, full.FULL_COVERAGE, full.COMBINED_COVERAGE, full.DIRECT_PRIMITIVE_COVERAGE):
                self.assertIn(pin, updated)
            self.assertEqual(full.rebind_bundle_catalog(updated, full.DIRECT_PRIMITIVE_COVERAGE), updated)
            with self.assertRaises(ValueError):
                full.rebind_bundle_catalog(updated + "changed", full.DIRECT_PRIMITIVE_COVERAGE)

    def test_profile_cli_checks_all_generated_members_and_preserves_files_on_failure(self):
        script = Path(__file__).resolve().parents[1] / "generate-grove-fhir-swift-contract.py"
        scope = runpy.run_path(str(script))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            paths = {key: root / key for key in ("validation", "coverage", "timezone", "provenance", "opaque", "static", "bundle")}
            paths["bundle"].write_text("prior-bundle")
            prior = root / "prior"
            prior.write_bytes(b"reviewed")
            argv = [str(script), "--profile-source-evidence", "source", "--profile-validator-assets", "assets",
                    "--profile-prior-coverage", str(prior), "--profile-plan-compiler", "compiler"]
            for key, path in paths.items():
                option = "bundle-catalog" if key == "bundle" else key + "-output"
                argv += ["--profile-" + option, str(path)]
            with patch.object(profiles, "generate_source", return_value=("validation", self.raw.decode(), "timezone", "provenance")), \
                    patch.object(full, "verify_append_only") as verify, \
                    patch.object(full, "rebind_bundle_catalog", return_value="bundle") as bundle, \
                    patch.object(opaque, "render", return_value="opaque") as render, \
                    patch("runpy.run_path", return_value={"render_all": lambda *args: "static", "verify_static_pins": lambda *args: None}), \
                    patch.object(sys, "argv", argv):
                verify.side_effect = ValueError("prior failed")
                with self.assertRaisesRegex(ValueError, "prior failed"):
                    scope["main"]()
                self.assertEqual(paths["bundle"].read_text(), "prior-bundle")
                self.assertFalse(paths["validation"].exists())
                render.assert_not_called()
                verify.side_effect = None
                self.assertEqual(scope["main"](), 0)
                verify.assert_called_with(b"reviewed", self.raw)
                render.assert_called_with(self.raw, expected_coverage=self.sha)
                bundle.assert_called_with("prior-bundle", self.sha)
                self.assertEqual({name: path.read_text() for name, path in paths.items()},
                                 {"validation": "validation", "coverage": self.raw.decode(), "timezone": "timezone",
                                  "provenance": "provenance", "opaque": "opaque", "static": "static", "bundle": "bundle"})
                paths["static"].write_text("stale")
                with patch.object(sys, "argv", argv + ["--check"]), redirect_stderr(io.StringIO()):
                    self.assertEqual(scope["main"](), 1)
                self.assertEqual(paths["static"].read_text(), "stale")

    def test_profile_write_refuses_missing_verified_baseline_or_compiler(self):
        script = Path(__file__).resolve().parents[1] / "generate-grove-fhir-swift-contract.py"
        scope = runpy.run_path(str(script))
        with patch.object(sys, "argv", [str(script), "--profile-source-evidence", "source",
                                       "--profile-validator-assets", "assets"]), \
                patch.object(profiles, "generate_source") as produce, redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as failure:
                scope["main"]()
            self.assertEqual(failure.exception.code, 2)
            produce.assert_not_called()


if __name__ == "__main__":
    unittest.main()
