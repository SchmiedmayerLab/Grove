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
import tempfile
import unittest
from unittest.mock import sentinel, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import generate_grove_fhir_profile_validation as profiles
import generate_grove_fhir_full_guide as full
import generate_grove_fhir_active_provenance as provenance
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
            ("generate_grove_fhir_full_guide.exchange_envelope_swift", "envelope"),
            ("generate_grove_fhir_full_guide.exchange_entry_key_absence_swift", "entry-key"),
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
            self.assertEqual(actual, "wearable|clinical|recording|questionnaire|study|adapter|observation|active|envelope|entry-key|retraction|")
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
                                                     sentinel.domain, profiles.REVISION, self.sha, self.protocol)
            render["adapter"].assert_called_once_with(*shared, self.claims, self.protocol,
                                                       sentinel.opaque, sentinel.presence, coverage_sha=self.sha)
            render["observation"].assert_called_once_with(self.coverage, self.sha, sentinel.opaque, sentinel.presence, self.protocol)
            render["active"].assert_called_once_with(self.coverage, self.claims, sentinel.opaque, sentinel.presence, self.sha, self.protocol)
            render["envelope"].assert_called_once_with(sentinel.index, self.coverage, self.sha)
            render["entry-key"].assert_called_once_with(self.coverage, self.protocol)
            render["retraction"].assert_called_once_with(*shared, self.protocol, sentinel.opaque, sentinel.presence, profiles.REVISION, self.sha)

    def test_entry_key_binding_requires_exact_reviewed_guide_and_core_evidence(self):
        element = "Extension.value[x].type"
        canonical = "http://hl7.org/fhir/ValueSet/identifier-type"
        system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
        value_set = f"{canonical}|4.0.1"
        roles = ["context-snapshot", "device-snapshot", "record-version", "source-output"]
        policy = {
            "r4Element": element, "strength": "extensible", "valueSet": value_set,
            "corePackageSHA256": "a" * 64, "codingSystem": system,
            "noApplicableMember": dict.fromkeys(roles, "Reviewed for this entry key."),
        }
        protocol = {"entryIdentity": {"identifierTypeBinding": policy}, "codeSystems": {"identifierRole": system}}
        rule = {"element": element, "path": element, "kind": "binding",
                "value": {"strength": "extensible", "valueSet": value_set}}
        reference = {"element": element, "relation": "binding", "canonical": value_set,
                     "resourceType": "ValueSet", "applicability": "conditional", "resolution": "resolved",
                     "candidates": [[full.CORE, canonical, "4.0.1"]]}
        coverage = {"packages": {full.CORE: {"sha256": "a" * 64}}, "rules": [rule], "references": [reference]}
        profile = {"snapshotRules": [0], "references": [0]}
        self.assertIsNone(full.exchange_entry_key_role_binding(coverage, profile, self.protocol))
        self.assertEqual(full.exchange_entry_key_role_binding(coverage, profile, protocol), (0, 0, roles))
        for row, key, value in (
            (policy, "r4Element", "Observation.identifier.type"),
            (policy, "corePackageSHA256", "b" * 64),
            (policy, "noApplicableMember", {"recording-device": "Unreviewed."}),
            (rule["value"], "strength", "preferred"),
            (reference, "candidates", [["unreviewed", canonical, "4.0.1"]]),
        ):
            with self.subTest(key=key), patch.dict(row, {key: value}), self.assertRaises(ValueError):
                full.exchange_entry_key_role_binding(coverage, profile, protocol)

    def test_record_version_copy_requires_policy_and_exact_nested_edges(self):
        version = [full.MOBILE, provenance.RECORD_VERSION, "0.10.0"]
        identity = [full.MOBILE, "https://grovealliance.org/fhir/mobile/StructureDefinition/mobile-conversion-provenance", "0.10.0"]
        system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
        canonical = "http://hl7.org/fhir/ValueSet/identifier-type"
        value_set = canonical + "|4.0.1"
        element = "Extension.value[x].type"
        containing = "Provenance.extension:recordVersion"

        def rule(element, kind, value, *, path=None):
            return {"element": element, "path": path or element, "kind": kind, "value": value,
                    "executionStatus": "unresolved"}

        def edge(element, relation, canonical, kind, target):
            return {"element": element, "relation": relation, "canonical": canonical, "resourceType": kind,
                    "candidates": [target], "availableCandidates": [target], "definitionConflicts": [],
                    "applicability": "conditional", "resolution": "resolved", "executionStatus": "unresolved"}

        policy = {
            "r4Element": element, "strength": "extensible", "valueSet": value_set, "codingSystem": system,
            "corePackageSHA256": "a" * 64, "noApplicableMember": {"record-version": "Reviewed occurrence."},
        }
        protocol = {"entryIdentity": {"identifierTypeBinding": policy}, "codeSystems": {"identifierRole": system}}
        coverage = {
            "guideRevision": profiles.RESOURCE_COPY_REVISION,
            "packages": {full.CORE: {"sha256": "a" * 64}},
            "rules": [
                rule(containing, "type", [{"code": "Extension", "profile": [version[1]]}], path="Provenance.extension"),
                rule(element, "binding", {"valueSet": value_set, "strength": "extensible"}),
                rule("Extension.value[x]", "type", [{"code": "Identifier"}]),
                rule(element, "patternCodeableConcept", {"coding": [{"system": system, "code": "record-version"}]}),
            ],
            "references": [
                edge(containing, "typeProfile", version[1], "StructureDefinition", version),
                edge(element, "binding", value_set, "ValueSet", [full.CORE, canonical, "4.0.1"]),
            ],
        }
        owner = {"identity": identity, "snapshotRules": [0], "references": [0], "prohibitedElements": []}
        extension = {"identity": version, "snapshotRules": [1, 2, 3], "references": [1], "prohibitedElements": [],
                     "snapshotPresent": True, "type": "Extension"}
        with patch.dict(coverage, {"guideRevision": profiles.ENTRY_KEY_POLICY_REVISION}):
            self.assertIsNone(provenance.record_version_copy_policy(coverage, protocol))
        with self.assertRaisesRegex(ValueError, "missing record-version copy policy"):
            provenance.record_version_copy_policy(coverage, protocol)
        policy["resourceCopies"] = {
            "lifecycle": "active", "entryKeyMatch": "exact-unextended-single-coding-identifier",
            "locationsByRole": {"record-version": [{"r4Element": "Provenance.extension.value[x].type", "extension": version[1]}]},
        }
        selected = provenance.record_version_copy_policy(coverage, protocol)
        rows = "\n".join(provenance.record_version_copy_rows(coverage, owner, extension, selected))
        for name, identifier in (("bindingRule", 1), ("bindingReference", 1),
                                 ("containingTypeRule", 0), ("containingProfileReference", 0)):
            self.assertIn(f"{name}: .init(id: {identifier},", rows)
        for row, key, value in (
            (policy["resourceCopies"], "lifecycle", "retraction"),
            (policy["resourceCopies"], "entryKeyMatch", "same-system-and-value"),
            (policy["resourceCopies"]["locationsByRole"], "record-version", [{"r4Element": "Provenance.entity.what.identifier.type"}]),
            (coverage, "guideRevision", profiles.ENTRY_KEY_POLICY_REVISION),
        ):
            with self.subTest(key=key), patch.dict(row, {key: value}), self.assertRaises(ValueError):
                provenance.record_version_copy_policy(coverage, protocol)
        for row, key, value in (
            (coverage["rules"][1]["value"], "strength", "preferred"),
            (coverage["rules"][3]["value"]["coding"][0], "code", "source-record"),
            (coverage["references"][0], "candidates", [identity]),
            (coverage["references"][1], "availableCandidates", []),
            (extension, "prohibitedElements", [element]),
        ):
            with self.subTest(key=key), patch.dict(row, {key: value}), self.assertRaises(ValueError):
                provenance.record_version_copy_rows(coverage, owner, extension, selected)

    def test_exchange_entry_descendants_exclude_parent_and_nonlocal_rules(self):
        response = "Bundle.entry.response"
        local = {
            "key": "ele-1",
            "expression": "hasValue() or (children().count() > id.count())",
            "source": "http://hl7.org/fhir/StructureDefinition/Element",
        }
        rules = [
            dict(element=response, kind="max"),
            dict(element=response + ".status", kind="min"),
            dict(element=response + ".status", kind="constraint", value=local),
            dict(element=response + ".status", kind="constraint", value=dict(local, expression="%resource.exists()")),
            dict(element=response + ".status", kind="constraint", value=dict(local, source="Element")),
            dict(element=response + ".modifierExtension", kind="isModifier"),
            dict(element="Bundle.entry.responseOther.status", kind="type"),
            dict(element=response + ".status", kind="type"),  # Not owned by this snapshot.
        ]
        self.assertEqual(full.exchange_entry_descendant_rules(rules, set(range(7)), "response"), {1, 2})

    def test_exchange_reference_absence_checks_only_conditional_or_prohibited_snapshot_edges(self):
        def edge(path, applicability="conditional", resolution="resolved"):
            return dict(element=path, applicability=applicability, resolution=resolution, canonical="urn:example:target")

        refs = [
            edge("Bundle.entry.request.method", "prohibited"),
            edge("Bundle.identifier.assigner"),
            edge("Bundle.language"),
            edge("Bundle.entry.extension:entryKey"),
            edge("$profile", "profile"),
            edge("Bundle.link", resolution="unresolved"),
            edge("Bundle.signature"),
        ]
        profile = dict(identity=["package", "urn:example:bundle", "revision"], references=list(range(6)))
        actual = "\n".join(full.exchange_reference_absence_rows(dict(references=refs), profile))
        self.assertIn('.init(scope: .entry, member: "request"', actual)
        self.assertIn('.init(scope: .identifier, member: "assigner"', actual)
        self.assertIn('.init(scope: .root, member: "language"', actual)
        self.assertNotIn('extension', actual)
        self.assertNotIn('link', actual)
        self.assertNotIn('signature', actual)
        self.assertEqual(actual.count('.init(id:'), 3)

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
            observation.observation_swift(self.coverage, "0" * 64, sentinel.opaque, sentinel.presence, self.protocol)
        with patch.object(opaque, "plans", return_value=({}, (), {})):
            self.assertIn(self.sha, opaque.render(self.raw, expected_coverage=self.sha))
            with self.assertRaises(ValueError):
                opaque.render(self.raw)

    def test_bundle_rebind_exact_current_catalog(self):
        root = Path(__file__).resolve().parents[2]
        text = (root / "Sources/GroveFHIRContract/BundleRuleAttributionCatalog.swift").read_text(encoding="utf-8")
        successor = full.bundle_inventory_row((profiles.RESOURCE_COPY_COVERAGE_SHA256,), revision=profiles.RESOURCE_COPY_REVISION) + "\n"
        predecessor = text.replace(successor, "", 1)
        self.assertEqual(predecessor.count(successor), 0)
        self.assertEqual(full.rebind_bundle_catalog(predecessor, profiles.RESOURCE_COPY_COVERAGE_SHA256), text)
        self.assertEqual(full.rebind_bundle_catalog(text, profiles.RESOURCE_COPY_COVERAGE_SHA256), text)
        with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
            full.rebind_bundle_catalog(text + successor, profiles.RESOURCE_COPY_COVERAGE_SHA256)
        predecessor_pin = full.RESOURCE_COPY_PREDECESSOR_COVERAGE
        predecessor_row = full.bundle_inventory_row((predecessor_pin,), revision=full.RESOURCE_COPY_PREDECESSOR_REVISION) + "\n"
        text = predecessor.replace(predecessor_row, "", 1)
        self.assertEqual(full.rebind_bundle_catalog(text, predecessor_pin), predecessor)
        with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
            full.rebind_bundle_catalog(text, profiles.RESOURCE_COPY_COVERAGE_SHA256)
        current_pin = profiles.ENTRY_KEY_POLICY_COVERAGE_SHA256
        current_row = full.bundle_inventory_row((current_pin,), revision=profiles.ENTRY_KEY_POLICY_REVISION) + "\n"
        historical_text = text.replace(current_row, "", 1)
        candidate_text = full.rebind_bundle_catalog(historical_text, current_pin)
        self.assertEqual(candidate_text.count(current_row), 1)
        self.assertEqual(candidate_text, text)
        self.assertEqual(full.rebind_bundle_catalog(candidate_text, current_pin), candidate_text)
        fingerprint = "2523b77928ba50667d8be41c3129e756285d41828e60cc769be57035a0248e79"
        self.assertIn(fingerprint, text)
        for invalid in (
            candidate_text + current_row,
            candidate_text.replace("effectiveRuleCount", "changedRuleCount", 1),
            candidate_text.replace(fingerprint, "3" + fingerprint[1:], 1),
            historical_text + current_row,
        ):
            with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
                full.rebind_bundle_catalog(invalid, current_pin)

    def test_bundle_rebind_historical_and_formatted_rows(self):
        # Keep transition tests independent of new attribution rows in the current catalog.
        anchor = '        "f6dd37f9a191a2579798bbaff6404097947562d4": ['
        current_legacy_pins = (
            full.PRIOR_COVERAGE, full.FULL_COVERAGE, full.COMBINED_COVERAGE,
            full.DIRECT_PRIMITIVE_COVERAGE, full.REQUIRED_BINDING_COVERAGE,
        )
        previous = (
            '    let inventories = [\n'
            '        "9979c5e1": ["prior"],\n'
            f'{full.bundle_inventory_row(current_legacy_pins)}\n'
            f'{anchor}"other"],\n'
            '    ]\n'
            '    let effectiveRuleCount = 42\n'
        )
        self.enterContext(patch.object(full, "EXACT_PREDECESSOR_CATALOG", profiles.digest(previous.encode())))
        old_row = f'        "{full.STUDY_CONDITION_REVISION}": ["{full.GUIDE_REPIN_COVERAGE}"],\n'
        successor = f'        "{full.STUDY_CONDITION_REVISION}": ["{full.GUIDE_REPIN_COVERAGE}", "{full.EXACT_GUIDE_COVERAGE}"],\n'
        condition_row = successor.removesuffix("],\n") + f', "{full.STUDY_CONDITION_COVERAGE}"],\n'
        formatted_condition_row = (
            f'        "{full.STUDY_CONDITION_REVISION}": [\n'
            f'            "{full.GUIDE_REPIN_COVERAGE}",\n'
            f'            "{full.EXACT_GUIDE_COVERAGE}",\n'
            f'            "{full.STUDY_CONDITION_COVERAGE}"\n'
            '        ],\n'
        )
        text = previous.replace(anchor, formatted_condition_row + anchor, 1)
        historical = text.replace(formatted_condition_row, successor, 1)
        self.assertEqual(full.rebind_bundle_catalog(previous, full.EXACT_GUIDE_COVERAGE), historical)
        self.assertEqual(full.rebind_bundle_catalog(historical, full.EXACT_GUIDE_COVERAGE), historical)
        self.assertEqual(full.rebind_bundle_catalog(text.replace(formatted_condition_row, old_row), full.EXACT_GUIDE_COVERAGE), historical)
        with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
            full.rebind_bundle_catalog(historical + old_row, full.EXACT_GUIDE_COVERAGE)
        with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
            full.rebind_bundle_catalog(historical + successor, full.EXACT_GUIDE_COVERAGE)
        self.assertEqual(full.rebind_bundle_catalog(historical, full.STUDY_CONDITION_COVERAGE), text)
        self.assertEqual(full.rebind_bundle_catalog(text, full.STUDY_CONDITION_COVERAGE), text)
        legacy_study = text.replace(formatted_condition_row, condition_row, 1)
        self.assertEqual(full.rebind_bundle_catalog(legacy_study, full.STUDY_CONDITION_COVERAGE), text)
        with patch.object(full, "REVISION", "0" * 40):
            self.assertEqual(full.rebind_bundle_catalog(historical, full.STUDY_CONDITION_COVERAGE), text)
        with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
            full.rebind_bundle_catalog(text, full.EXACT_GUIDE_COVERAGE)
        with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
            full.rebind_bundle_catalog(text + old_row, full.STUDY_CONDITION_COVERAGE)
        text = previous
        prior = (full.PRIOR_COVERAGE,)
        guide = (*prior, full.FULL_COVERAGE)
        combined = (*guide, full.COMBINED_COVERAGE)
        direct = (*combined, full.DIRECT_PRIMITIVE_COVERAGE)
        required = (*direct, full.REQUIRED_BINDING_COVERAGE)
        # Construct each exact source independently of the generator's row formatter.
        def row(pins, legacy=False):
            if legacy or len(pins) == 1:
                return f'        "{full.PREVIOUS_REVISION}": [' + ", ".join(f'"{pin}"' for pin in pins) + "],"
            return (f'        "{full.PREVIOUS_REVISION}": [\n'
                    + ",\n".join(f'            "{pin}"' for pin in pins) + "\n        ],")

        current = row(current_legacy_pins)
        self.assertEqual(text.count(current), 1)

        def catalog(pins, legacy=False):
            return text.replace(current, row(pins, legacy))

        for name, pins in (
            ("PRIOR_BUNDLE_CATALOG", prior),
            ("FULL_BUNDLE_CATALOG", guide),
            ("COMBINED_BUNDLE_CATALOG", combined),
            ("DIRECT_PRIMITIVE_BUNDLE_CATALOG", direct),
        ):
            self.enterContext(patch.object(full, name, profiles.digest(catalog(pins, legacy=True).encode())))
        transitions = (
            (prior, prior, full.PRIOR_BUNDLE_CATALOG),
            (prior, guide, full.PRIOR_BUNDLE_CATALOG),
            (guide, (*guide, full.PRIMITIVE_COVERAGE), full.FULL_BUNDLE_CATALOG),
            (guide, combined, full.FULL_BUNDLE_CATALOG),
            (combined, direct, full.COMBINED_BUNDLE_CATALOG),
            (direct, required, full.DIRECT_PRIMITIVE_BUNDLE_CATALOG),
        )
        for before, after, historical_digest in transitions:
            with self.subTest(coverage=after[-1]):
                self.assertEqual(profiles.digest(catalog(before, legacy=True).encode()), historical_digest)
                expected = catalog(after)
                for pins in (before, after):
                    for legacy in (True, False):
                        self.assertEqual(full.rebind_bundle_catalog(catalog(pins, legacy), after[-1]), expected)
                self.assertEqual(full.rebind_bundle_catalog(expected, after[-1]), expected)
                for pins in (before, after):
                    for legacy in (True, False):
                        source = catalog(pins, legacy)
                        for invalid in (
                            source + "changed",
                            source.replace("effectiveRuleCount", "changedRuleCount", 1),
                            source.replace("9979c5e1", "1979c5e1", 1),
                            source.replace(row(pins, legacy), row(pins, legacy) * 2),
                            source.replace(row(pins, legacy), " " + row(pins, legacy)),
                            source.replace(pins[0], "0" * 64, 1),
                            catalog((*pins, "0" * 64), legacy),
                        ):
                            with self.assertRaisesRegex(ValueError, "exact reviewed predecessor"):
                                full.rebind_bundle_catalog(invalid, after[-1])
                if len(after) > 1:
                    with self.assertRaises(ValueError):
                        full.rebind_bundle_catalog(catalog(tuple(reversed(after))), after[-1])
        for target in (full.PRIMITIVE_COVERAGE, full.COMBINED_COVERAGE, full.DIRECT_PRIMITIVE_COVERAGE, full.REQUIRED_BINDING_COVERAGE):
            with self.assertRaises(ValueError):
                full.rebind_bundle_catalog(catalog(prior), target)
        for target in ("0" * 64, "X" * 64, ""):
            with self.assertRaises(ValueError):
                full.rebind_bundle_catalog(text, target)
        with self.assertRaises(ValueError):
            full.rebind_bundle_catalog(catalog((*guide, full.PRIMITIVE_COVERAGE)), full.COMBINED_COVERAGE)
        with self.assertRaises(ValueError):
            full.rebind_bundle_catalog(catalog(combined), full.REQUIRED_BINDING_COVERAGE)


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
        coverage = profiles.RESOURCE_COPY_COVERAGE_SHA256
        function(text, coverage)
        predecessor = profiles.ENTRY_KEY_POLICY_COVERAGE_SHA256
        function(text.replace(coverage, predecessor), predecessor)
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


class ActiveProvenanceReferenceAbsenceTests(unittest.TestCase):
    def setUp(self):
        self.identity = ["example#1", "https://example.org/conversion-provenance", "1"]
        self.field = "Provenance.agent.onBehalfOf"
        self.slice_field = "Provenance.agent:assembler.onBehalfOf"
        self.ref = {"element": self.field, "relation": "datatype", "applicability": "conditional",
                    "resolution": "resolved", "canonical": "http://hl7.org/fhir/StructureDefinition/Reference"}
        self.coverage = {
            "snapshots": [{"identity": self.identity, "snapshotRules": [0, 1], "references": list(range(8))}],
            "rules": [
                {"kind": "type", "element": element, "path": self.field} for element in (self.field, self.slice_field)
            ],
            "references": [
                self.ref, dict(self.ref, element=self.slice_field),
                dict(self.ref, element="Provenance.agent:unknown.onBehalfOf"),
                dict(self.ref, element="Provenance.agent.onBehalfOf.extension:value"),
                dict(self.ref, element="Provenance.agent.onBehalfOf[x]"),
                dict(self.ref, relation="base", element="$profile"),
                dict(self.ref, resolution="missing"), dict(self.ref, applicability="profile"),
            ],
        }

    def test_exact_fields_only_and_slice_uses_unsliced_member(self):
        from generate_grove_fhir_active_provenance import reference_absence_rows
        from generate_grove_fhir_retraction_admission import fingerprint
        rows = reference_absence_rows(self.coverage, [self.identity])
        self.assertEqual(sum("member:" in row for row in rows), 1)
        self.assertIn('.init(scope: .agent, member: "onBehalfOf"', "\n".join(rows))
        refs = [row for row in rows if ".init(id:" in row]
        self.assertEqual(len(refs), 2)
        for number, row in enumerate(refs):
            self.assertIn(f".init(id: {number},", row)
            self.assertIn(fingerprint(self.identity, "reference", self.coverage["references"][number]), row)

    def test_refuses_path_that_does_not_match_the_original_field(self):
        from generate_grove_fhir_active_provenance import reference_absence_rows
        self.coverage["rules"][1]["path"] = self.field + "[x]"
        with self.assertRaisesRegex(ValueError, "reference field shape"):
            reference_absence_rows(self.coverage, [self.identity])

    def test_source_identifier_roster_requires_exact_conditional_field(self):
        from generate_grove_fhir_active_provenance import reference_absence_rows
        path = "Provenance.entity.what.identifier.use"
        ref = dict(self.ref, element=path, canonical="http://hl7.org/fhir/StructureDefinition/code")
        snapshot = self.coverage["snapshots"][0]
        self.coverage["rules"] = [{"kind": "type", "element": path, "path": path}]
        snapshot["snapshotRules"] = [0]
        self.coverage["references"] = [
            ref, dict(ref, applicability="profile"), dict(ref, resolution="missing"),
            dict(ref, element=path + ".extension"), dict(ref, relation="typeProfile"),
        ]
        snapshot["references"] = list(range(len(self.coverage["references"])))
        rows = reference_absence_rows(self.coverage, [self.identity])
        self.assertIn('.init(scope: .entityIdentifier, member: "use"', "\n".join(rows))
        self.assertEqual(sum(".init(id:" in row for row in rows), 1)
        self.coverage["rules"][0]["path"] = path + "[x]"
        with self.assertRaisesRegex(ValueError, "reference field shape"):
            reference_absence_rows(self.coverage, [self.identity])


if __name__ == "__main__":
    unittest.main()
