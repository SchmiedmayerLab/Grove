# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

from copy import deepcopy
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parents[1]))
import generate_grove_fhir_profile_validation as generator


CORE = "hl7.fhir.r4.core#4.0.1"
EXAMPLES = "hl7.fhir.r4.examples#4.0.1"
GUIDE = "example.guide#1"
OTHER = "example.other#1"
PROFILE = "https://example.org/Profile"


def package(*dependencies):
    return {"dependencies": list(dependencies), "sha256": "test-hash"}


def definition(url, elements=(), base=None, imposed=(), version="4.0.1"):
    resource = {
        "resourceType": "StructureDefinition", "url": url, "version": version,
        "kind": "resource", "type": "Observation", "derivation": "constraint",
        "snapshot": {"element": list(elements)},
        "extension": [{"url": generator.IMPOSE, "valueCanonical": item} for item in imposed],
    }
    if base:
        resource["baseDefinition"] = base
    return resource


class ProfileGenerationTests(unittest.TestCase):
    def test_heart_rate_untyped_identifier_subset_requires_open_optional_type(self):
        root = "Observation.identifier"
        core = {root: {"min": 0, "max": "*", "type": [{"code": "Identifier"}]}}
        named = {
            root: {**core[root], "min": 2, "slicing": {"discriminator": [{"type": "pattern", "path": "type"}], "rules": "open"}},
            root + ".type": {"min": 0, "max": "1", "type": [{"code": "CodeableConcept"}]},
        }
        generator.verify_open_heart_rate_identifiers(((named, True), (core, False)))
        for change in ({"rules": "closed"}, {"ordered": True}, {"discriminator": [{"type": "value", "path": "system"}]}):
            mutated = deepcopy(named)
            mutated[root]["slicing"].update(change)
            with self.assertRaisesRegex(ValueError, "slicing changed"):
                generator.verify_open_heart_rate_identifiers(((mutated, True),))
        for change in ({"min": 1}, {"fixedCodeableConcept": {"text": "tag"}}):
            mutated = deepcopy(named)
            mutated[root + ".type"].update(change)
            with self.assertRaisesRegex(ValueError, "member .+ changed"):
                generator.verify_open_heart_rate_identifiers(((mutated, True),))

    def test_device_version_display_requires_one_complete_pinned_edition(self):
        source = "org.grovealliance.fhir.mobile#" + generator.VERSION
        index = generator.ResourceIndex({source: package()})
        system = {"resourceType": "CodeSystem", "url": generator.VERSION_SYSTEM, "version": generator.VERSION,
                  "caseSensitive": True, "content": "complete", "count": 2,
                  "concept": [{"code": "os-version", "display": "Source display"},
                              {"code": "build", "display": "Build display"}]}
        index.add(source, system)
        self.assertEqual(generator.device_version_display(index, source, "os-version"), "Source display")
        self.assertEqual(generator.device_version_display(index, source, "build"), "Build display")
        with self.assertRaises(ValueError):
            generator.device_version_display(index, source, "missing")
        for change in ({"content": "not-present"}, {"count": 3}, {"caseSensitive": False},
                       {"concept": [{"code": "os-version"}, {"code": "build", "display": "Build display"}]}):
            with patch.dict(system, change), self.assertRaises(ValueError):
                generator.device_version_display(index, source, "os-version")
        for version in ("", "0.11.0"):
            other = generator.ResourceIndex({source: package()})
            other.add(source, {**system, "version": version})
            with self.assertRaises(ValueError):
                generator.device_version_display(other, source, "os-version")
            other.add(source, system)
            with self.assertRaises(ValueError):
                generator.device_version_display(other, source, "os-version")

    def test_package_dependency_resolution_preserves_versions_and_reports_ties(self):
        packages = {GUIDE: package(CORE, OTHER), CORE: package(), OTHER: package()}
        index = generator.ResourceIndex(packages)
        index.add(CORE, definition(PROFILE))
        index.add(OTHER, definition(PROFILE, version="1"))
        self.assertEqual(len(index.resolve(GUIDE, PROFILE)), 2)
        self.assertEqual(index.one(GUIDE, PROFILE + "|4.0.1")[0], CORE)
        self.assertEqual(index.resolve(CORE, PROFILE + "|1"), [])
        with self.assertRaisesRegex(ValueError, "missing dependency"):
            generator.distances(GUIDE, {GUIDE: package(OTHER)})

    def test_only_equal_non_narrative_r4_examples_prefer_core(self):
        packages = {GUIDE: package(CORE, EXAMPLES), CORE: package(), EXAMPLES: package()}
        index = generator.ResourceIndex(packages)
        original = definition(PROFILE)
        index.add(CORE, {**original, "text": {"div": "core"}})
        index.add(EXAMPLES, {**original, "text": {"div": "example"}})
        self.assertEqual(index.one(GUIDE, PROFILE)[0], CORE)
        self.assertEqual(len(index.available(GUIDE, PROFILE)), 2)
        changed = generator.ResourceIndex(packages)
        changed.add(CORE, original)
        changed.add(EXAMPLES, {**original, "abstract": True})
        self.assertEqual(changed.resolve(GUIDE, PROFILE), [])
        self.assertEqual(generator.reference(changed, GUIDE, "base", PROFILE)["resolution"], "conflicting")

    def test_conflicting_same_version_at_unequal_distances_is_never_selected(self):
        bridge = "bridge#1"
        packages = {GUIDE: package(CORE, bridge), CORE: package(), bridge: package(OTHER), OTHER: package()}
        index = generator.ResourceIndex(packages)
        index.add(CORE, definition(PROFILE))
        index.add(OTHER, {**definition(PROFILE), "abstract": True})
        for canonical in (PROFILE, PROFILE + "|4.0.1"):
            ref = generator.reference(index, GUIDE, "typeProfile", canonical)
            self.assertEqual(ref["resolution"], "conflicting")
            self.assertEqual(ref["candidates"], [])
            self.assertEqual(len(ref["definitionConflicts"][0]["definitions"]), 2)
            self.assertEqual([key[0] for key in index.available(GUIDE, canonical)], [CORE, OTHER])
        self.assertEqual(index.one(CORE, PROFILE)[0], CORE)

    def test_narrative_exception_is_specific_to_core_and_examples(self):
        index = generator.ResourceIndex({GUIDE: package(CORE, OTHER), CORE: package(), OTHER: package()})
        original = definition(PROFILE)
        index.add(CORE, {**original, "text": {"div": "core"}})
        index.add(OTHER, {**original, "text": {"div": "other"}})
        self.assertEqual(generator.reference(index, GUIDE, "base", PROFILE)["resolution"], "conflicting")

    def test_resource_type_and_duplicate_definitions_in_one_package(self):
        index = generator.ResourceIndex({CORE: package()})
        value_set = {"resourceType": "ValueSet", "url": PROFILE, "version": "4.0.1", "status": "active"}
        index.add(CORE, definition(PROFILE))
        index.add(CORE, value_set)
        index.add(CORE, {**value_set, "status": "draft"})
        self.assertEqual(index.one(CORE, PROFILE)[3], "StructureDefinition")
        ref = generator.reference(index, CORE, "binding", PROFILE, "ValueSet")
        self.assertEqual(ref["resolution"], "conflicting")
        self.assertEqual(len(ref["definitionConflicts"][0]["definitions"]), 2)

    def test_content_references_and_reference_target_instances_remain_unresolved(self):
        index = generator.ResourceIndex({GUIDE: package(CORE), CORE: package()})
        base = generator.FHIR + "Observation"
        root = {"id": "Observation", "min": 0, "max": "*"}
        local = {"id": "Observation.local", "contentReference": "#Observation"}
        external = {"id": "Observation.external", "contentReference": base + "#Observation"}
        missing = {"id": "Observation.missing", "contentReference": "#Observation.absent"}
        subject = {"id": "Observation.subject", "type": [
            {"code": "Reference", "targetProfile": [base, "https://example.org/absent"]}]}
        index.add(CORE, definition(base, [root]))
        index.add(GUIDE, definition(PROFILE, [root, local, external, missing, subject]))
        report = generator.inventory(index, [GUIDE], index.packages, set(index.packages), {})
        row = next(row for row in report["snapshots"] if row["identity"][0] == GUIDE)
        refs = [report["references"][ident] for ident in row["references"]]
        content = {ref["element"]: ref for ref in refs if ref["relation"] == "contentReference"}
        self.assertEqual(content[local["id"]]["resolution"], "resolved")
        self.assertEqual(content[external["id"]]["targetElement"], "Observation")
        self.assertEqual(content[missing["id"]]["resolution"], "missing")
        self.assertTrue(all(ref["executionStatus"] == "unresolved" for ref in content.values()))
        targets = [ref for ref in refs if ref["relation"] == "referenceTarget"]
        self.assertEqual({ref["resolution"] for ref in targets}, {"missing", "resolved"})
        self.assertTrue(all(ref["targetInstanceResolution"] == "unresolved" for ref in targets))

    def test_catalog_and_candidate_modes_cannot_mix(self):
        script = Path(__file__).parents[1] / "generate-grove-fhir-swift-contract.py"
        result = subprocess.run([sys.executable, str(script), "--catalog-directory", "/missing-catalog",
                                 "--profile-source-evidence", "/missing-candidate",
                                 "--profile-validator-assets", "/missing-assets", "--check"],
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("separate guide revisions", result.stderr)

    def test_candidate_gate_refuses_missing_evidence(self):
        root = Path(__file__).parents[2]
        script = root / "Scripts/validate-fhir-conformance.sh"
        env = {key: value for key, value in os.environ.items()
               if key not in {"GROVE_PROFILE_GUIDE_EVIDENCE", "GROVE_PROFILE_SOURCE_EVIDENCE", "GROVE_PROFILE_VALIDATOR_ASSETS"}}
        result = subprocess.run(["bash", str(script), "profile-candidate"], env=env, cwd=root,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GROVE_PROFILE_SOURCE_EVIDENCE", result.stderr)
        env["GROVE_PROFILE_SOURCE_EVIDENCE"] = str(root)
        result = subprocess.run(["bash", str(script), "profile-candidate"], env=env, cwd=root,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GROVE_PROFILE_VALIDATOR_ASSETS", result.stderr)
        env["GROVE_PROFILE_GUIDE_EVIDENCE"] = str(root)
        result = subprocess.run(["bash", str(script), "profile-candidate"], env=env, cwd=root,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exactly one evidence input", result.stderr)

    def test_inventory_distinguishes_base_imposed_conditional_and_unresolved(self):
        packages = {GUIDE: package(CORE), CORE: package()}
        index = generator.ResourceIndex(packages)
        base = generator.FHIR + "Observation"
        imposed = generator.FHIR + "heartrate"
        quantity = generator.FHIR + "Quantity"
        root = {"id": "Observation", "min": 0, "max": "*", "constraint": [
            {"key": "one", "severity": "error", "expression": "value.exists()"},
            {"key": "two", "severity": "error", "expression": "subject.exists()"},
        ]}
        value = {"id": "Observation.value[x]", "min": 0, "max": "1", "type": [{"code": "Quantity"}],
                 "binding": {"strength": "required", "valueSet": "https://example.org/unavailable"}}
        prohibited = {"id": "Observation.component", "min": 0, "max": "0"}
        child = {"id": "Observation.component:optional.value[x]", "min": 1, "max": "1",
                 "type": [{"code": "Quantity"}]}
        index.add(CORE, definition(base, [root]))
        index.add(CORE, definition(imposed, [root], base=base))
        index.add(CORE, definition(quantity, [{"id": "Quantity", "min": 0, "max": "*"}]))
        index.add(GUIDE, definition(PROFILE, [root, value, prohibited, child], base=base, imposed=[imposed]))
        report = generator.inventory(index, [GUIDE], packages, set(packages), {})
        self.assertFalse(report["nativeAdmissionQualified"])
        self.assertEqual(report["ruleExecutionStatus"], "unresolved")
        self.assertTrue(all(rule["executionStatus"] == "unresolved" for rule in report["rules"]))
        self.assertEqual(len(report["guideProfiles"]), 1)
        self.assertEqual(len(report["snapshots"]), 4)
        row = next(row for row in report["snapshots"] if row["identity"][0] == GUIDE)
        self.assertEqual(set(row["prohibitedElements"]), {prohibited["id"], child["id"]})
        references = [report["references"][ident] for ident in row["references"]]
        self.assertIn(("base", "resolved", "profile"), {
            (ref["relation"], ref["resolution"], ref["applicability"]) for ref in references})
        self.assertIn(("imposed", "resolved", "profile"), {
            (ref["relation"], ref["resolution"], ref["applicability"]) for ref in references})
        self.assertIn(("binding", "missing", "conditional"), {
            (ref["relation"], ref["resolution"], ref["applicability"]) for ref in references})
        self.assertIn(("datatype", "resolved", "prohibited"), {
            (ref["relation"], ref["resolution"], ref["applicability"]) for ref in references})
        self.assertEqual([rule["value"]["key"] for rule in report["rules"] if rule["kind"] == "constraint"],
                         ["one", "two"])
        self.assertEqual(report, generator.inventory(index, [GUIDE], packages, set(packages), {}))

    def test_wrong_archive_hash_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "package.tgz"
            path.write_bytes(b"original")
            self.assertEqual(generator.verified(path, generator.digest(b"original")), b"original")
            path.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                generator.verified(path, generator.digest(b"original"))

    def test_study_context_snapshots_extend_the_guide_closure_without_renumbering(self):
        packages = {GUIDE: package(CORE), CORE: package()}
        index = generator.ResourceIndex(packages)
        observation = generator.FHIR + "Observation"
        index.add(CORE, definition(observation, [{"id": "Observation.status", "min": 1, "max": "1"}]))
        index.add(GUIDE, definition(PROFILE, [{"id": "Observation.code", "min": 1, "max": "1"}], base=observation))
        support = []
        for name in generator.R4_STUDY_CONTEXT:
            url = generator.FHIR + name
            resource = definition(url, [{
                "id": name + ".status", "min": 1, "max": "1",
                "binding": {"strength": "required", "valueSet": "https://example.org/ValueSet/" + name},
            }])
            resource["type"] = name
            index.add(CORE, resource)
            support.append(index.one(CORE, url))

        old = generator.inventory(index, [GUIDE], packages, set(packages), {})
        new = generator.inventory(index, [GUIDE], packages, set(packages), {}, support_profiles=support)
        self.assertEqual(new["guideProfiles"], old["guideProfiles"])
        self.assertEqual(new["rules"][:len(old["rules"])], old["rules"])
        self.assertEqual(new["references"][:len(old["references"])], old["references"])
        snapshots = {tuple(row["identity"]): row for row in new["snapshots"]}
        for row in old["snapshots"]:
            self.assertEqual(row, snapshots[tuple(row["identity"])])
        for key, name in zip(support, generator.R4_STUDY_CONTEXT, strict=True):
            row = snapshots[key[:3]]
            self.assertEqual(row["type"], name)
            self.assertTrue(all(rule >= len(old["rules"]) for rule in row["snapshotRules"]))
        self.assertFalse(new["nativeAdmissionQualified"])

    def test_resource_loader_rechecks_archive_bytes_before_parsing(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            archive = root / "package.tgz"
            archive.write_bytes(b"tampered after package metadata inspection")
            packages = {CORE: {"dependencies": [], "sha256": generator.digest(b"original")}}
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                generator.load_resources(packages, {CORE: archive}, {CORE}, root)

    def test_complete_nested_status_codes_include_corrected(self):
        index = generator.ResourceIndex({CORE: package()})
        value_set = {"resourceType": "ValueSet", "url": "https://example.org/vs",
                     "compose": {"include": [{"system": "https://example.org/status"}]}}
        system = {"resourceType": "CodeSystem", "url": "https://example.org/status",
                  "content": "complete", "caseSensitive": True,
                  "concept": [{"code": "amended", "concept": [{"code": "corrected"}]}, {"code": "final"}]}
        index.add(CORE, value_set)
        index.add(CORE, system)
        self.assertEqual(generator.complete_binding_codes(index, CORE, value_set["url"]),
                         ["amended", "corrected", "final"])

    def test_scalar_domain_refuses_unknown_bounds_and_coding_shapes(self):
        measurement = {"id": "step-count", "quantity": {"valueDomain": {
            "integerOnly": True, "minimum": {"value": 0, "inclusive": True}}}}
        elements = {"Observation.value[x].value": {"type": [{"code": "decimal"}], "minValueDecimal": 0}}
        low, high, integral, rules = generator.scalar_domain(measurement, elements)
        self.assertEqual((low, high, integral), (0, None, True))
        self.assertIn("(value.ofType(Quantity).value mod 1) = 0", rules["grove-mobile-step-count-value-domain-1"])
        measurement["quantity"]["valueDomain"]["minimum"]["inclusive"] = False
        with self.assertRaisesRegex(ValueError, "domain disagrees"):
            generator.scalar_domain(measurement, elements)
        with self.assertRaisesRegex(ValueError, "coding pattern"):
            generator.scalar_pattern({"id": "Observation.category", "fixedCodeableConcept": {"text": "activity"}})

    @unittest.skipUnless(os.getenv("GROVE_PROFILE_SOURCE_EVIDENCE") and os.getenv("GROVE_PROFILE_VALIDATOR_ASSETS"),
                         "exact offline package evidence is not configured")
    def test_pinned_package_generation_matches_checked_in_swift(self):
        evidence = Path(os.environ["GROVE_PROFILE_SOURCE_EVIDENCE"])
        assets = Path(os.environ["GROVE_PROFILE_VALIDATOR_ASSETS"])
        swift, coverage, timezone_swift, provenance_swift = generator.generate_source(evidence, assets)
        checked_in = Path(__file__).parents[2] / "Sources/GroveFHIRContract/GeneratedProfileValidation.swift"
        self.assertEqual(swift, checked_in.read_text())
        self.assertEqual(timezone_swift, checked_in.with_name("GeneratedTimezoneRules.swift").read_text())
        self.assertEqual(provenance_swift, checked_in.with_name("GeneratedProvenanceValidation.swift").read_text())
        prior = Path(os.environ["GROVE_PROFILE_PRIOR_COVERAGE"]).read_bytes()
        full_prior = Path(os.environ["GROVE_PROFILE_FULL_PRIOR_COVERAGE"]).read_bytes()
        self.assert_profile_inventory(coverage.encode(), prior, swift, full_prior=full_prior)

    def assert_profile_inventory(self, coverage, prior, swift, *, full_prior=None):
        from generate_grove_fhir_full_guide import verify_append_only

        self.assertIn(f'coverageSHA256 = "{generator.digest(coverage)}"', swift)
        if full_prior is not None:
            verify_append_only(full_prior, coverage)
            coverage = full_prior
        self.assert_historical_profile_inventory(coverage, prior)

    def assert_historical_profile_inventory(self, coverage, prior):
        from generate_grove_fhir_full_guide import verify_append_only

        self.assertEqual(generator.digest(prior), "4332229810baafeda3359aeb05653a21d6d9ce41d5b836321a18b1e4f655a05a")
        self.assertEqual(generator.digest(coverage), "9f316b01ef2f607aa245a5a6d76873fc30c63bd9003ab4e1a47bd4c028a91c57")
        verify_append_only(prior, coverage)
        current = json.loads(coverage)
        report = json.loads(prior)
        self.assertFalse(current["nativeAdmissionQualified"])
        current_bindings = current["requiredBindingCoverage"]
        self.assertEqual(current_bindings["counts"], {
            "fieldCount": 144, "mappedApplications": 2240, "mappedProfiles": 296, "mappedRuleIDs": 121,
            "prohibitedApplications": 386, "requiredApplications": 2995, "tableCount": 85, "unmappedApplications": 369,
            "unmappedReasons": {"complexCompose": 4, "nonDirectOrChoice": 263, "notConcreteResource": 81, "terminologyExtension": 21},
        })
        self.assertFalse(current_bindings["nativeAdmissionQualified"])
        self.assertEqual(len(current_bindings["tables"]), 85)
        self.assertEqual(len(current_bindings["fields"]), 144)
        self.assertEqual(current_bindings["tables"][75:77], report["requiredBindingCoverage"]["tables"][75:77])
        self.assertEqual([table["valueSet"]["identity"] for table in current_bindings["tables"][75:77]], [
            ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-source-type", "0.10.0"],
            ["org.grovealliance.fhir.providers#0.10.0", "https://grovealliance.org/fhir/providers/ValueSet/provider-source-type", "0.10.0"],
        ])
        self.assertEqual([len(table["codes"]) for table in current_bindings["tables"][75:77]], [221, 69])
        self.assertEqual([(field["ruleID"], field["table"]) for field in current_bindings["fields"][110:112]], [(14823, 75), (19181, 76)])
        self.assertEqual(len(current_bindings["selectedSourceTypeExtensions"]["selected"]), 127)
        self.assertEqual(current_bindings["selectedSourceTypeExtensions"]["unresolved"], [])
        for row, snapshot in zip(current_bindings["profiles"], current["snapshots"], strict=True):
            expected = [rule_id for rule_id in snapshot["snapshotRules"] if current["rules"][rule_id]["kind"] == "binding"
                        and current["rules"][rule_id]["value"]["strength"] == "required"]
            actual = ([current_bindings["fields"][index]["ruleID"] for index in row["fieldIndexes"]]
                      + [item["ruleID"] for item in row["unmapped"]] + row["inapplicable"])
            self.assertEqual(row["identity"], snapshot["identity"])
            self.assertCountEqual(actual, expected)
        # The historical rollback witnesses operate on the exact predecessor after the append-only gate.
        self.assertEqual(len(report["guideProfiles"]), 316)
        self.assertEqual(sum(package["inClosure"] for package in report["packages"].values()), 23)
        self.assertTrue(all(row["snapshotPresent"] for row in report["snapshots"]))
        self.assertFalse(report["nativeAdmissionQualified"])
        # Restore the immediately preceding complete inventory, proving only the appended
        # structural applications and their unmapped entries changed.
        nested = report["nestedStructuralRuleCoverage"]
        inherited = {tuple(row["identity"]): row for row in report["inheritedInvariantCoverage"]["profiles"]}
        new_fields = {i for i, field in enumerate(nested["fields"]) if "identifierSliceBindingField" in field}
        self.assertEqual(new_fields, set(range(361, len(nested["fields"]))))
        counts = {"minimum": 0, "maximum": 0, "identifierRolePattern": 0}
        restored_children = 0
        for profile in nested["profiles"]:
            removed = [i for i in profile["fieldIndexes"] if i in new_fields]
            ids = [check["ruleID"] for i in removed for check in nested["fields"][i]["checks"]]
            self.assertFalse(set(ids) & set(profile["unmappedRuleIDs"]))
            profile["fieldIndexes"] = [i for i in profile["fieldIndexes"] if i not in new_fields]
            profile["unmappedRuleIDs"] = sorted(profile["unmappedRuleIDs"] + ids)
            inherited_profile = inherited[tuple(profile["identity"])]
            self.assertFalse(set(ids) & set(inherited_profile["unmappedRuleIDs"]))
            inherited_profile["unmappedRuleIDs"] = sorted(inherited_profile["unmappedRuleIDs"] + ids)
            if removed:
                self.assertTrue(profile.pop("identifierSliceBindings"))
            for i in removed:
                field = nested["fields"][i]
                restored_children += bool(field["parents"])
                for check in field["checks"]:
                    counts[check["predicate"]] += 1
        self.assertEqual(counts, nested.pop("identifierSliceApplications"))
        self.assertEqual(counts, {"minimum": 1356, "maximum": 6880, "identifierRolePattern": 860})
        nested["fields"] = nested["fields"][:361]
        nested["excludedElementCounts"]["sliceOrUnsupportedDepth"] += restored_children
        nested["scope"] = "Positive minima and finite maxima at each exactly reached unsliced nested parent."
        self.assertEqual(generator.digest((generator.canonical_json(report) + "\n").encode()),
                         "4703ff536afe02718d8fb83dd24cbde324876da4e6adae5ebe666d9cb8d05773")
        binding_inventory = {key: value for key, value in report.items() if key != "inheritedInvariantCoverage"}
        self.assertEqual(generator.digest((generator.canonical_json(binding_inventory) + "\n").encode()),
                         "6ba11ab7e42a0e3d57e5503f7198d9f7f9297f5762ea665018c745925979c6ae")
        inherited_inventory = {key: value for key, value in report.items() if key != "requiredBindingCoverage"}
        prior_inherited = deepcopy(inherited_inventory["inheritedInvariantCoverage"])
        fields = prior_inherited["fields"]
        root_fields = {i for i, field in enumerate(fields) if "rootQuantity" in field or "categoryCodingOccurrence" in field}
        self.assertEqual(root_fields, set(range(1883, len(fields))))
        counts = {"rootQuantity": 0, "categoryCodingOccurrence": 0}
        for profile in prior_inherited["profiles"]:
            removed = [index for index in profile["fieldIndexes"] if index in root_fields]
            ids = [check["ruleID"] for index in removed for check in fields[index]["checks"]]
            self.assertFalse(set(ids) & set(profile["unmappedRuleIDs"]))
            profile["fieldIndexes"] = [index for index in profile["fieldIndexes"] if index not in root_fields]
            profile["unmappedRuleIDs"] = sorted(profile["unmappedRuleIDs"] + ids)
            for index in removed:
                field = fields[index]
                family = "rootQuantity" if "rootQuantity" in field else "categoryCodingOccurrence"
                counts[family] += len(field["checks"])
                prior_inherited["excludedRuleCounts"][field[family]["previousExclusion"]] += len(field["checks"])
        self.assertEqual(counts["rootQuantity"], prior_inherited.pop("rootQuantityApplications"))
        self.assertEqual(counts["categoryCodingOccurrence"], prior_inherited.pop("categoryCodingApplications"))
        self.assertEqual(counts, {"rootQuantity": 965, "categoryCodingOccurrence": 181})
        prior_inherited["fields"] = fields[:1883]
        prior_inherited["members"] = prior_inherited["members"][:505]
        prior_inherited["shapes"] = prior_inherited["shapes"][:59]
        prior_inherited["scope"] = "Exact inherited ele-1 and ext-1 at proved unsliced paths, selected URL-discriminated Extension and type-pattern Identifier paths and collections, closed effective choice slices, and code-pattern component paths; other slices and references remain unresolved."
        inherited_inventory["inheritedInvariantCoverage"] = prior_inherited
        self.assertEqual(generator.digest((generator.canonical_json(inherited_inventory) + "\n").encode()),
                         "10f981da3ca0f01cdaaf46ee445a55b288775f2c198b987e184e7076b3de2985")
        fields = prior_inherited["fields"]
        collection_fields = {i for i, field in enumerate(fields) if "identifierCollection" in field}
        self.assertEqual(collection_fields, set(range(len(fields) - len(collection_fields), len(fields))))
        collection_count = 0
        root_count = 0
        aggregate_count = 0
        for profile in prior_inherited["profiles"]:
            removed = [index for index in profile["fieldIndexes"] if index in collection_fields]
            ids = [check["ruleID"] for index in removed for check in fields[index]["checks"]]
            self.assertFalse(set(ids) & set(profile["unmappedRuleIDs"]))
            profile["fieldIndexes"] = [index for index in profile["fieldIndexes"] if index not in collection_fields]
            profile["unmappedRuleIDs"] = sorted(profile["unmappedRuleIDs"] + ids)
            collection_count += len(ids)
            for index in removed:
                field = fields[index]
                if not field["identifierCollection"].get("extensionSlice"):
                    aggregate_count += len(field["checks"])
                    if not field["parents"]:
                        root_count += len(field["checks"])
        self.assertEqual(collection_count, prior_inherited.pop("identifierCollectionApplications"))
        self.assertEqual((collection_count, aggregate_count, root_count), (3177, 1345, 265))
        prior_inherited["fields"] = fields[:-len(collection_fields)]
        prior_inherited["members"] = prior_inherited["members"][:503]
        prior_inherited["shapes"] = prior_inherited["shapes"][:58]
        prior_inherited["excludedRuleCounts"]["ambiguousTarget"] += root_count
        prior_inherited["excludedRuleCounts"]["ambiguousOrProhibitedAncestor"] += aggregate_count - root_count
        prior_inherited["excludedRuleCounts"]["sliceRootOrDepth"] += collection_count - aggregate_count
        prior_inherited["scope"] = "Exact inherited ele-1 and ext-1 at proved unsliced paths, selected URL-discriminated Extension and type-pattern Identifier paths, closed effective choice slices, and code-pattern component paths; other slices and references remain unresolved."
        inherited_inventory["inheritedInvariantCoverage"] = prior_inherited
        self.assertEqual(generator.digest((generator.canonical_json(inherited_inventory) + "\n").encode()),
                         "f7333b5ffea5f8bfcef75088ee9f8ab364375d40188a86602eb5671a75584983")
        fields = prior_inherited["fields"]
        component_fields = {i for i, field in enumerate(fields) if "componentOccurrence" in field}
        self.assertEqual(component_fields, set(range(len(fields) - len(component_fields), len(fields))))
        component_count = 0
        root_count = 0
        aggregate_count = 0
        for profile in prior_inherited["profiles"]:
            removed = [index for index in profile["fieldIndexes"] if index in component_fields]
            ids = [check["ruleID"] for index in removed for check in fields[index]["checks"]]
            self.assertFalse(set(ids) & set(profile["unmappedRuleIDs"]))
            profile["fieldIndexes"] = [index for index in profile["fieldIndexes"] if index not in component_fields]
            profile["unmappedRuleIDs"] = sorted(profile["unmappedRuleIDs"] + ids)
            component_count += len(ids)
            for index in removed:
                field = fields[index]
                if "pattern" not in field["componentOccurrence"]:
                    aggregate_count += len(field["checks"])
                    if not field["parents"]:
                        root_count += len(field["checks"])
        self.assertEqual(component_count, prior_inherited.pop("componentApplications"))
        self.assertEqual((component_count, aggregate_count, root_count), (2625, 910, 130))
        prior_inherited["fields"] = fields[:-len(component_fields)]
        prior_inherited["members"] = prior_inherited["members"][:499]
        prior_inherited["shapes"] = prior_inherited["shapes"][:57]
        prior_inherited["excludedRuleCounts"]["ambiguousTarget"] += root_count
        prior_inherited["excludedRuleCounts"]["ambiguousOrProhibitedAncestor"] += aggregate_count - root_count
        prior_inherited["excludedRuleCounts"]["sliceRootOrDepth"] += component_count - aggregate_count
        prior_inherited["scope"] = "Exact inherited ele-1 and ext-1 at proved unsliced paths, selected URL-discriminated Extension and type-pattern Identifier paths, and closed effective choice slices; other slices and references remain unresolved."
        inherited_inventory["inheritedInvariantCoverage"] = prior_inherited
        self.assertEqual(generator.digest((generator.canonical_json(inherited_inventory) + "\n").encode()),
                         "7009d7a5e78162df58d138fc21f360b84788e86f1b09ca8fc3dbdbea042d82b8")
        fields = prior_inherited["fields"]
        effective_fields = {i for i, field in enumerate(fields) if "effectiveChoice" in field}
        self.assertEqual(effective_fields, set(range(len(fields) - len(effective_fields), len(fields))))
        effective_count = 0
        root_count = 0
        for profile in prior_inherited["profiles"]:
            removed = [index for index in profile["fieldIndexes"] if index in effective_fields]
            ids = [check["ruleID"] for index in removed for check in fields[index]["checks"]]
            self.assertFalse(set(ids) & set(profile["unmappedRuleIDs"]))
            profile["fieldIndexes"] = [index for index in profile["fieldIndexes"] if index not in effective_fields]
            profile["unmappedRuleIDs"] = sorted(profile["unmappedRuleIDs"] + ids)
            effective_count += len(ids)
            root_count += sum(len(fields[index]["checks"]) for index in removed
                              if fields[index]["effectiveChoice"]["type"] is None)
        self.assertEqual(effective_count, prior_inherited.pop("effectiveChoiceApplications"))
        self.assertEqual((effective_count, root_count), (2890, 248))
        prior_inherited["fields"] = fields[:-len(effective_fields)]
        prior_inherited["members"] = prior_inherited["members"][:494]
        prior_inherited["shapes"] = prior_inherited["shapes"][:56]
        prior_inherited["excludedRuleCounts"]["ambiguousTarget"] += root_count
        prior_inherited["excludedRuleCounts"]["sliceRootOrDepth"] += effective_count - root_count
        prior_inherited["scope"] = "Exact inherited ele-1 and ext-1 at proved unsliced paths and selected URL-discriminated Extension or type-pattern Identifier slices; other slices and references remain unresolved."
        inherited_inventory["inheritedInvariantCoverage"] = prior_inherited
        self.assertEqual(generator.digest((generator.canonical_json(inherited_inventory) + "\n").encode()),
                         "3841784c20a3ca217914ac77b75b6f30ceb0394034af9e712b110e7861a00b6a")
        fields = prior_inherited["fields"]
        identifier_fields = {i for i, field in enumerate(fields) if "identifierSliceBindingField" in field}
        self.assertEqual(identifier_fields, set(range(len(fields) - len(identifier_fields), len(fields))))
        identifier_count = 0
        for profile in prior_inherited["profiles"]:
            removed = [index for index in profile["fieldIndexes"] if index in identifier_fields]
            ids = [check["ruleID"] for index in removed for check in fields[index]["checks"]]
            self.assertFalse(set(ids) & set(profile["unmappedRuleIDs"]))
            profile["fieldIndexes"] = [index for index in profile["fieldIndexes"] if index not in identifier_fields]
            profile["unmappedRuleIDs"] = sorted(profile["unmappedRuleIDs"] + ids)
            identifier_count += len(ids)
        self.assertEqual(identifier_count, prior_inherited.pop("identifierSliceApplications"))
        self.assertEqual(identifier_count, 6412)
        prior_inherited["fields"] = fields[:-len(identifier_fields)]
        prior_inherited["excludedRuleCounts"]["sliceRootOrDepth"] += identifier_count
        prior_inherited["scope"] = "Exact inherited ele-1 and ext-1 at proved unsliced paths and selected URL-discriminated Extension slices; other slices and references remain unresolved."
        inherited_inventory["inheritedInvariantCoverage"] = prior_inherited
        self.assertEqual(generator.digest((generator.canonical_json(inherited_inventory) + "\n").encode()),
                         "5bb96ffd2645c9eae004ec23245c82a8cae6c617a8ba2f74525380dad77b6481")
        fields = prior_inherited["fields"]
        additions = {i for i, field in enumerate(fields) if "urlSlice" in field}
        self.assertEqual(additions, set(range(len(fields) - len(additions), len(fields))))
        count = 0
        for profile in prior_inherited["profiles"]:
            removed = [index for index in profile["fieldIndexes"] if index in additions]
            ids = [check["ruleID"] for index in removed for check in fields[index]["checks"]]
            self.assertFalse(set(ids) & set(profile["unmappedRuleIDs"]))
            profile["fieldIndexes"] = [index for index in profile["fieldIndexes"] if index not in additions]
            profile["unmappedRuleIDs"] = sorted(profile["unmappedRuleIDs"] + ids)
            count += len(ids)
        self.assertEqual(count, prior_inherited.pop("urlSliceApplications"))
        self.assertEqual(count, 2824)
        prior_inherited["fields"] = fields[:-len(additions)]
        prior_inherited["excludedRuleCounts"]["sliceRootOrDepth"] += count
        prior_inherited["scope"] = "Exact inherited ele-1 and ext-1 at proved unsliced resource member paths; reference and slice coverage remains unresolved."
        inherited_inventory["inheritedInvariantCoverage"] = prior_inherited
        self.assertEqual(generator.digest((generator.canonical_json(inherited_inventory) + "\n").encode()),
                         "ab00976d43fd3dc43ea2544898ab55f0989f92f2da510d208a7a20fb59b4dc52")
        bindings = report["requiredBindingCoverage"]
        self.assertEqual(bindings["counts"]["mappedApplications"], 2222)
        self.assertEqual(bindings["counts"]["mappedRuleIDs"], 112)
        self.assertEqual(bindings["counts"]["requiredApplications"], 2995)
        self.assertEqual(bindings["counts"]["tableCount"], 77)
        self.assertFalse(bindings["nativeAdmissionQualified"])
        self.assertEqual(sum("identifierSlice" in bindings["fields"][index]
                             for profile in bindings["profiles"] for index in profile["fieldIndexes"]), 916)
        identifier_use = next(table for table in bindings["tables"]
                              if table["valueSet"]["identity"][1].endswith("/identifier-use"))
        self.assertEqual(identifier_use["codes"], ["official", "old", "secondary", "temp", "usual"])
        self.assertEqual(identifier_use["versions"], ["4.0.1"])
        component_bindings = [bindings["fields"][index]
                              for profile in bindings["profiles"] for index in profile["fieldIndexes"]
                              if bindings["fields"][index].get("componentDataAbsentReason")
                              and not bindings["fields"][index].get("componentAbsencePartition")]
        self.assertEqual(len(component_bindings), 116)
        self.assertEqual({(field["ruleID"], field["table"]) for field in component_bindings}, {(1326, 17)})
        partition_fields = {index for index, field in enumerate(bindings["fields"]) if field.get("componentAbsencePartition")}
        self.assertEqual(partition_fields, set(range(112, 135)))
        self.assertEqual(bindings["counts"]["fieldCount"], 135)
        self.assertEqual(bindings["counts"]["unmappedApplications"], 387)
        self.assertEqual({(bindings["fields"][index]["ruleID"], bindings["fields"][index]["table"])
                          for index in partition_fields}, {(1326, 17)})
        counts = {}
        for profile in bindings["profiles"]:
            selected = partition_fields.intersection(profile["fieldIndexes"])
            if selected:
                self.assertEqual(len(selected), 1)
                package = profile["identity"][0]
                counts[package] = counts.get(package, 0) + 1
                self.assertFalse(any(item["ruleID"] == 1326 for item in profile["unmapped"]))
        self.assertEqual(counts, {"org.grovealliance.fhir.healthkit#0.10.0": 116,
                                  "org.grovealliance.fhir.sensorkit#0.10.0": 9,
                                  "org.grovealliance.fhir.mobile#0.10.0": 5})
        for index in partition_fields:
            patterns = bindings["fields"][index]["componentAbsencePartition"]["patterns"]
            self.assertEqual(len(patterns), len({(pattern["system"], pattern["code"]) for pattern in patterns}))
        motion_bindings = [bindings["fields"][index]
                           for profile in bindings["profiles"] for index in profile["fieldIndexes"]
                           if bindings["fields"][index].get("componentSlice")]
        self.assertEqual(len(motion_bindings), 116)
        self.assertEqual({(field["ruleID"], field["table"]) for field in motion_bindings}, {(2731, 31)})
        self.assertEqual(bindings["tables"][31]["codes"], ["active", "not-set", "sedentary"])
        self.assertEqual(bindings["tables"][31]["versions"], ["0.10.0"])
        choices = [bindings["fields"][index]
                   for profile in bindings["profiles"] for index in profile["fieldIndexes"]
                   if bindings["fields"][index].get("rootValueChoice")]
        self.assertEqual(len(choices), 77)
        self.assertEqual(len({field["ruleID"] for field in choices}), 41)
        self.assertEqual(len({tuple(field["rootValueChoice"]) for field in choices}), 1)
        self.assertTrue(all(field["name"] == "valueCodeableConcept" and field["kind"] == "concept" for field in choices))
        aggregates = [bindings["fields"][index]
                      for profile in bindings["profiles"] for index in profile["fieldIndexes"]
                      if bindings["fields"][index].get("identifierAggregate")]
        self.assertEqual(len(aggregates), 135)
        self.assertTrue(all(field["table"] == 30 and field["name"] == "use" for field in aggregates))
        comparators = [bindings["fields"][index]
                       for profile in bindings["profiles"] for index in profile["fieldIndexes"]
                       if bindings["fields"][index].get("quantityComparatorChoice")]
        providers = [bindings["fields"][index]
                     for profile in bindings["profiles"] for index in profile["fieldIndexes"]
                     if bindings["fields"][index].get("providerExtension")]
        self.assertEqual(len(comparators), 11)
        self.assertEqual({field["ruleID"] for field in comparators}, {1147, 27693})
        self.assertEqual(len(providers), 3)
        self.assertEqual({field["ruleID"] for field in providers}, {1368})
        source_types = bindings["fields"][110:112]
        self.assertEqual([(field["ruleID"], field["table"]) for field in source_types], [(14823, 75), (19181, 76)])
        self.assertTrue(all(field["sourceTypeExtensionChoice"] and field["kind"] == "code" for field in source_types))
        self.assertEqual([len(table["codes"]) for table in bindings["tables"][75:77]], [221, 69])
        self.assertIn("HKQuantityTypeIdentifierHeartRate", bindings["tables"][75]["codes"])
        self.assertIn("withings/getmeas:11", bindings["tables"][76]["codes"])
        selected = bindings["selectedSourceTypeExtensions"]
        self.assertEqual(len(selected["selected"]), 127)
        self.assertEqual(selected["unresolved"], [])
        self.assertEqual({row["fieldIndex"] for row in selected["selected"]}, {110, 111})
        for row in selected["selected"]:
            owner = next(profile for profile in bindings["profiles"] if profile["identity"] == row["extensionIdentity"])
            self.assertIn(row["fieldIndex"], owner["fieldIndexes"])
            self.assertEqual(row["url"], owner["identity"][1])
        ucum = bindings["ucumComponentApplicability"]
        self.assertEqual([row["identity"][1].rsplit("/", 1)[-1] for row in ucum], ["heartrate", "vitalsigns"])
        for row in ucum:
            self.assertEqual(row["ruleID"], 27282)
            self.assertEqual(row["applicableTypes"], ["Quantity", "CodeableConcept"])
            owner = next(profile for profile in bindings["profiles"] if profile["identity"] == row["identity"])
            self.assertIn(27282, [item["ruleID"] for item in owner["unmapped"]])
        unchanged = {key: value for key, value in binding_inventory.items() if key != "requiredBindingCoverage"}
        self.assertEqual(generator.digest((generator.canonical_json(unchanged) + "\n").encode()),
                         "4719ee607e4ee7f1b057648d6411399101c1b8d528c305a543b31a11341e8758")
        for table in bindings["tables"]:
            self.assertTrue(table["codes"] and table["versions"])
            self.assertEqual(len(table["codes"]), len(set(table["codes"])))
            self.assertTrue(all(len(item["sha256"]) == 64 for item in [table["valueSet"], *table["codeSystems"]]))
        absent = next(table for table in bindings["tables"] if table["valueSet"]["identity"][1].endswith("/data-absent-reason"))
        self.assertEqual(absent["versions"], ["2.0.0", "4.0.1"])
        self.assertEqual(len(absent["codes"]), 15)
        self.assertIn("not-performed", absent["codes"])
        # Every original required-binding rule application is mapped, explicitly unresolved, or prohibited.
        for row, source in zip(bindings["profiles"], report["snapshots"]):
            expected = [rule_id for rule_id in source["snapshotRules"] if report["rules"][rule_id]["kind"] == "binding"
                        and report["rules"][rule_id]["value"]["strength"] == "required"]
            actual = ([bindings["fields"][index]["ruleID"] for index in row["fieldIndexes"]]
                      + [item["ruleID"] for item in row["unmapped"]] + row["inapplicable"])
            self.assertEqual(row["identity"], source["identity"])
            self.assertCountEqual(actual, expected)
        direct_inventory = {key: value for key, value in unchanged.items() if key != "nestedStructuralRuleCoverage"}
        self.assertEqual(generator.digest((generator.canonical_json(direct_inventory) + "\n").encode()),
                         "9cbc374a50c0f7539bdfc30c82339a7da13647c44e8c4b0a9b63a7567e3dcdcc")
        preceding_inventory = {key: value for key, value in direct_inventory.items() if key != "structuralRuleCoverage"}
        self.assertEqual(generator.digest((generator.canonical_json(preceding_inventory) + "\n").encode()),
                         "6e6a66fac37bcc1eb396ffc0fabca3896ea5c54ef7399dffcea9f9ac07e9480e")
        base_inventory = {key: value for key, value in preceding_inventory.items() if key != "heartRateRuleCoverage"}
        self.assertEqual(generator.digest((generator.canonical_json(base_inventory) + "\n").encode()),
                         "90dd61032fb10656dba6e5e29c734a059b527b98be74f1d9ec119577f5131c77")
        self.assertEqual(len(report["rules"]), 29859)
        self.assertEqual(len(report["snapshots"]), 449)
        self.assertTrue(all(rule["executionStatus"] == "unresolved" for rule in report["rules"]))
        for profile in report["heartRateRuleCoverage"]:
            [row] = [row for row in report["snapshots"] if row["identity"] == profile["identity"]]
            mapped_ids = set()
            for mapping in profile["mapped"].values():
                identifier = mapping["ruleID"]
                mapped_ids.add(identifier)
                self.assertIn(identifier, row["snapshotRules"])
                self.assertEqual(mapping["fingerprint"], generator.digest(generator.canonical_json({
                    "profile": profile["identity"], "rule": report["rules"][identifier],
                }).encode()))
            self.assertEqual(mapped_ids | set(profile["unmappedRuleIDs"]), set(row["snapshotRules"]))
            self.assertFalse(mapped_ids & set(profile["unmappedRuleIDs"]))
            self.assertEqual(set(profile["unresolvedReferenceIDs"]), set(row["references"]))
            self.assertEqual(profile["executionStatus"], "unresolved")
            self.assertFalse(profile["complete"])
        facts = report["heartRateFacts"]
        self.assertEqual(facts["imposedProfiles"], [generator.HEART_RATE])
        self.assertEqual(facts["inheritedProfiles"], [generator.VITAL_SIGNS])
        self.assertEqual(facts["quantityUnit"], [1, 1])
        questionnaire = "org.grovealliance.fhir.questionnaire#0.10.0"
        reachable = generator.distances(questionnaire, report["packages"])
        for kind, url in (("CodeSystem", "http://hl7.org/fhir/version-algorithm"),
                          ("ValueSet", "http://hl7.org/fhir/ValueSet/version-algorithm")):
            [conflict] = [item for item in report["reachableDefinitionConflicts"]
                          if item["resourceType"] == kind and item["canonical"] == url
                          and questionnaire in item["roots"] and item["businessVersion"] == "5.0.0"]
            self.assertGreater(len({reachable[item["identity"][0]] for item in conflict["definitions"]}), 1)
            self.assertGreater(len({item["sha256"] for item in conflict["definitions"]}), 1)
        version_binding = [ref for ref in report["references"]
                           if ref["canonical"] == "http://hl7.org/fhir/ValueSet/version-algorithm"
                           and ref["resolution"] == "conflicting"]
        self.assertTrue(version_binding)
        self.assertTrue(all(not ref["candidates"] for ref in version_binding))
        self.assertTrue(any(ref["relation"] == "contentReference" and ref["executionStatus"] == "unresolved"
                            for ref in report["references"]))
        self.assertTrue(all(ref["targetInstanceResolution"] == "unresolved" for ref in report["references"]
                            if ref["relation"] == "referenceTarget"))
        self.assertEqual(facts["categorySlice"], [1, 1])
        self.assertEqual(facts["codeSlice"], [1, 1])
        self.assertEqual(facts["value"], [0, 1])
        self.assertEqual(facts["quantityComparator"], [0, 0])
        self.assertIn("corrected", facts["statusCodes"])
        self.assertTrue(facts["preservesWithingsSourceInstant"])
        self.assertEqual(facts["healthKitHeartRateSourceCodes"], ["HKQuantityTypeIdentifierHeartRate"])
        self.assertEqual(facts["withingsHeartRateSourceCodes"], ["withings/getmeas:11"])
        self.assertEqual(set(facts["healthKitMotionContextCodes"]), {"not-set", "sedentary", "active"})
        self.assertEqual(facts["withingsProvider"]["fixedCode"], "withings")
        self.assertFalse(any(ref["resolution"] != "resolved" for ref in report["references"]
                             if ref["relation"] in {"base", "imposed"}))


class DeviceVersionCatalogTests(unittest.TestCase):
    def catalog(self):
        mobile = generator.GROVE + "mobile/StructureDefinition/"
        concepts = {code: {"display": "Synthetic " + code, "status": "verified"}
                    for code in ("531974", "531975", "531976")}
        projection = [[generator.MDC_SYSTEM, code, item["display"]] for code, item in concepts.items()]
        return {
            "schemaVersion": 0, "system": generator.MDC_SYSTEM, "concepts": concepts,
            "deviceVersion": {
                "r4Path": "Device.version.type.coding", "edition": "synthetic-edition", "language": "en",
                "producerRequiresVersion": True, "versionlessDisplayCheck": "exact-match-only",
                "profiles": {
                    mobile + "grove-recording-device": {"role": "recording-device", "slices": {
                        "hardwareVersion": "531974", "softwareVersion": "531975", "firmwareVersion": "531976"}},
                    mobile + "grove-application-device": {"role": "application", "slices": {"applicationVersion": "531975"}},
                    generator.GROVE + "healthkit/StructureDefinition/healthkit-application-device": {
                        "role": "application", "slices": {"applicationVersion": "531975"}},
                },
                "source": {"version": "different-guide-version",
                           "projectionSHA256": generator.digest(generator.canonical_json(projection).encode())},
            },
        }

    def test_catalog_reads_the_terminology_edition_only_for_scoped_slices(self):
        facts = generator.device_version_catalog(json.dumps(self.catalog()).encode())
        self.assertEqual(sum(len(slices) for slices in facts.values()), 5)
        for slices in facts.values():
            for value in slices.values():
                self.assertEqual(value["preferredVersion"], "synthetic-edition")
                self.assertEqual(value["preferredDisplay"], "Synthetic " + value["code"])

    def test_catalog_requires_the_r4_path_key(self):
        for keep_r4 in (False, True):
            with self.subTest(keep_r4=keep_r4):
                catalog = self.catalog()
                contract = catalog["deviceVersion"]
                contract["path"] = contract["r4Path"]
                if not keep_r4:
                    del contract["r4Path"]
                with self.assertRaisesRegex(ValueError, "unsupported Device version terminology contract"):
                    generator.device_version_catalog(json.dumps(catalog).encode())

    def test_catalog_refuses_duplicate_member(self):
        raw = json.dumps(self.catalog()).replace('"schemaVersion": 0', '"schemaVersion": 1, "schemaVersion": 0')
        with self.assertRaisesRegex(ValueError, "duplicate"):
            generator.device_version_catalog(raw.encode())

    def test_catalog_refuses_scope_or_projection_changes(self):
        for change in ("profile", "role", "code", "display", "status", "projection", "policy"):
            with self.subTest(change=change):
                catalog = self.catalog()
                contract = catalog["deviceVersion"]
                scope = next(iter(contract["profiles"].values()))
                if change == "profile":
                    contract["profiles"].pop(next(iter(contract["profiles"])))
                elif change == "role":
                    scope["role"] = "host"
                elif change == "code":
                    scope["slices"]["hardwareVersion"] = "131329"
                elif change == "display":
                    catalog["concepts"]["531974"]["display"] = "Wrong"
                elif change == "status":
                    catalog["concepts"]["531974"]["status"] = "unverified"
                elif change == "projection":
                    contract["source"]["projectionSHA256"] = "0" * 64
                else:
                    contract["versionlessDisplayCheck"] = "any"
                with self.assertRaises(ValueError):
                    generator.device_version_catalog(json.dumps(catalog).encode())


@unittest.skipUnless(os.getenv("GROVE_PROFILE_SOURCE_EVIDENCE") and os.getenv("GROVE_PROFILE_VALIDATOR_ASSETS"),
                     "exact offline package evidence is not configured")
class PinnedScalarTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        evidence = Path(os.environ["GROVE_PROFILE_SOURCE_EVIDENCE"])
        assets = Path(os.environ["GROVE_PROFILE_VALIDATOR_ASSETS"])
        source, packages, archives, cls.roots, closure, _ = generator.verify_public_source(evidence, assets)
        cls.index = generator.load_resources(packages, archives, closure, assets)
        cls.catalogs = generator.catalogs_from_files(source.machine)
        cls.device_versions = generator.device_version_catalog(source.machine[generator.MDC_CATALOG])
        cls.heart = generator.heart_rate_facts(cls.index, cls.roots, cls.catalogs)
        cls.report = generator.inventory(cls.index, cls.roots, packages, closure, cls.heart, generator.SOURCE_EVIDENCE_SHA)
        cls.rule_coverage = generator.heart_rate_rule_coverage(cls.index, cls.report, cls.heart)
        cls.structural = generator.structural_rule_coverage(cls.index, cls.report)
        cls.nested = generator.nested_structural_rule_coverage(cls.index, cls.report, cls.structural)
        from generate_grove_fhir_required_bindings import binding_coverage
        cls.report["requiredBindingCoverage"] = binding_coverage(cls.index, cls.report, archives, assets)
        from generate_grove_fhir_identifier_structural import append_identifier_slice_structural
        append_identifier_slice_structural(cls.index, cls.report, cls.nested)
        from generate_grove_fhir_inherited_invariants import generated_inherited_invariants
        cls.inherited = generated_inherited_invariants(cls.index, cls.report, cls.structural, cls.nested)

    def test_mobile_and_imposed_quantity_shapes_and_source_dispatch(self):
        facts = generator.scalar_profiles(self.index, self.roots, self.catalogs, self.heart)
        by_name = {item["measurementID"]: item for item in facts}
        expected = {
            "body-weight": ("29463-7", "kg", "BodyMass", "getmeas:1"),
            "heart-rate-variability-rmssd": ("heart-rate-variability-rmssd", "ms", "HeartRateVariabilityRMSSD", None),
            "heart-rate-variability-sdnn": ("112429-6", "ms", "HeartRateVariabilitySDNN", None),
            "oxygen-saturation": ("2708-6", "%", "OxygenSaturation", "getmeas:54"),
            "step-count": ("step-count-total", "{steps}", "StepCount", "getactivity:steps"),
        }
        self.assertEqual(by_name.keys(), expected.keys())
        for name, (code, unit, hk, provider) in expected.items():
            item = by_name[name]
            with self.subTest(name=name):
                _, profile = generator.guide_profile(self.index, self.roots, item["mobileProfile"])
                elements = {e["id"]: e for e in profile["snapshot"]["element"]}
                self.assertEqual(item["effectiveTypes"], [t["code"] for t in elements["Observation.effective[x]"]["type"]])
                self.assertEqual(item["code"]["code"], code)
                self.assertEqual(item["quantityCode"], unit)
                self.assertEqual(item["quantitySystem"], "http://unitsofmeasure.org")
                self.assertEqual(item["healthKitSourceCodes"], ["HKQuantityTypeIdentifier" + hk])
                self.assertEqual(item["withingsSourceCodes"], ["withings/" + provider] if provider else [])
                if provider:
                    self.assertEqual(item["withingsProvider"]["fixedCode"], "withings")
                    self.assertIsNotNone(item["withingsSourceType"])
                else:
                    self.assertIsNone(item["withingsProvider"])
                    self.assertIsNone(item["withingsSourceType"])
                self.assertEqual(item["quantityValue"], [1, 1])
                self.assertEqual(item["quantityComparator"], [0, 0])
                self.assertEqual(item["value"], [0, 1])
        weight, oxygen, steps = (by_name[k] for k in ("body-weight", "oxygen-saturation", "step-count"))
        rmssd, sdnn = (by_name[k] for k in ("heart-rate-variability-rmssd", "heart-rate-variability-sdnn"))
        for item in (rmssd, sdnn):
            self.assertEqual(item["imposedProfiles"], [])
            self.assertEqual(item["inheritedProfiles"], [])
            self.assertEqual(item["constraintKeys"], [])
            self.assertIsNone(item["category"])
            self.assertEqual(item["categoryCardinality"], [0, None])
            self.assertIsNone(item["categorySlice"])
            self.assertIsNone(item["codeSlice"])
            self.assertEqual(item["quantityUnit"], [0, 1])
            self.assertFalse(item["quantityUnitMustSupport"])
            self.assertIsNone(item["quantityCodeValueSet"])
            self.assertEqual((item["minimumValue"], item["maximumValue"], item["integerOnly"]), (None, None, False))
        self.assertEqual(rmssd["code"]["system"], generator.GROVE + "mobile/CodeSystem/grove-mobile-measurement")
        self.assertEqual(rmssd["codeValueSet"], generator.GROVE + "mobile/ValueSet/grove-mobile-measurement")
        self.assertEqual(rmssd["effectiveTypes"], ["dateTime", "Period"])
        self.assertEqual(rmssd["periodStart"], [1, 1])
        self.assertEqual(rmssd["periodEnd"], [0, 1])
        self.assertEqual(sdnn["code"]["system"], "http://loinc.org")
        self.assertIsNone(sdnn["codeValueSet"])
        self.assertEqual(sdnn["effectiveTypes"], ["dateTime"])
        self.assertIsNone(sdnn["periodStart"])
        self.assertIsNone(sdnn["periodEnd"])
        for item, imposed in [(weight, "bodyweight"), (oxygen, "oxygensat")]:
            self.assertEqual(item["imposedProfiles"], [generator.FHIR + imposed])
            self.assertEqual(item["inheritedProfiles"], [generator.VITAL_SIGNS])
            self.assertEqual(item["category"]["code"], "vital-signs")
            self.assertEqual(item["categorySlice"], [1, 1])
            self.assertEqual(item["codeSlice"], [1, 1])
            self.assertEqual(item["quantityUnit"], [1, 1])
            self.assertEqual(item["effectiveTypes"], ["dateTime"])
            self.assertIsNone(item["periodStart"])
            self.assertTrue({"vs-1", "vs-2", "vs-3"} <= set(item["constraintKeys"]))
        self.assertTrue(weight["quantityCodeValueSet"].endswith("/ucum-bodyweight|4.0.1"))
        self.assertIsNone(weight["minimumValue"])
        self.assertEqual((oxygen["minimumValue"], oxygen["maximumValue"], oxygen["integerOnly"]), (0, 100, False))
        self.assertEqual((steps["minimumValue"], steps["maximumValue"], steps["integerOnly"]), (0, None, True))
        self.assertIsNone(steps["category"])
        self.assertEqual(steps["categoryCardinality"], [0, None])
        self.assertIsNone(steps["codeSlice"])
        self.assertEqual(steps["imposedProfiles"], [])
        self.assertEqual(steps["quantityUnit"], [0, 1])
        self.assertTrue(steps["quantityUnitMustSupport"])
        self.assertEqual(steps["effectiveTypes"], ["Period"])
        self.assertEqual(steps["periodStart"], steps["periodEnd"])
        self.assertEqual(steps["periodEnd"], [1, 1])
        self.assertEqual(set(steps["constraintKeys"]), {
            "grove-mobile-step-count-value-domain-1", "grove-step-count-result-1", "grove-step-count-period-1"})

        # Shuffling catalogs cannot change the Swift bytes or the original rule inventory digest.
        shuffled = deepcopy(self.catalogs)
        shuffled[0]["measurements"].reverse()
        shuffled[2]["rows"].reverse()
        other = generator.scalar_profiles(self.index, self.roots, shuffled, self.heart)
        displays = generator.recording_method_displays(self.index, self.roots)
        coverage = generator.digest((generator.canonical_json({
            **self.report, "heartRateRuleCoverage": self.rule_coverage, "structuralRuleCoverage": self.structural,
            "nestedStructuralRuleCoverage": self.nested, "inheritedInvariantCoverage": self.inherited,
        }) + "\n").encode())
        devices = generator.device_facts(self.index, self.roots, self.device_versions)
        original_panel = generator.blood_pressure_facts(self.index, self.roots, self.catalogs, self.heart)
        shuffled_panel = generator.blood_pressure_facts(self.index, self.roots, shuffled, self.heart)
        arguments = (self.rule_coverage, self.structural, self.report["rules"], self.nested, self.inherited, generator.SOURCE_EVIDENCE_SHA)
        self.assertEqual(
            generator.swift(self.heart, coverage, other, displays, shuffled_panel, devices, *arguments),
            generator.swift(self.heart, coverage, facts, displays, original_panel, devices, *arguments),
        )


    def test_structural_descriptors_use_exact_profile_members_and_wire_cardinality(self):
        rules = self.report["rules"]
        snapshots = {tuple(row["identity"]): row for row in self.report["snapshots"]}
        self.assertEqual(len(self.structural["profiles"]) + len(self.structural["unmappedAbstractProfiles"]), 311)
        used = set()
        for profile in self.structural["profiles"]:
            row = snapshots[tuple(profile["identity"])]
            elements = generator.rows(self.index.resources[(*profile["identity"], "StructureDefinition")])
            names = set()
            for field_index in profile["fieldIndexes"]:
                used.add(field_index)
                field = self.structural["fields"][field_index]
                element_id = profile["resourceType"] + "." + field["field"]
                element = elements[element_id]
                self.assertNotIn(field["field"], names)
                names.add(field["field"])
                self.assertEqual(field["repeating"], element["base"]["max"] == "*")
                self.assertNotIn("[", element_id)
                self.assertFalse(any(other.startswith(element_id + ":") for other in elements))
                self.assertNotIn("extension", element_id.lower())
                for check in field["checks"]:
                    rule = rules[check["ruleID"]]
                    self.assertIn(check["ruleID"], row["snapshotRules"])
                    self.assertEqual(rule["element"], element_id)
                    self.assertIn((rule["kind"], rule["value"]), list(generator.element_rules(element)))
            self.assertFalse(profile["complete"])
            self.assertEqual(profile["executionStatus"], "unresolved")
        self.assertEqual(used, set(range(len(self.structural["fields"]))))
        [mobile] = [p for p in self.structural["profiles"] if p["identity"][1] == generator.MOBILE]
        mapped = [self.structural["fields"][i] for i in mobile["fieldIndexes"]]
        self.assertIn("status", {field["field"] for field in mapped})
        self.assertNotIn("effective[x]", {field["field"] for field in mapped})
        self.assertNotIn("extension", {field["field"] for field in mapped})

    def test_structural_refuses_stale_inventory_and_excludes_ambiguous_wire_shapes(self):
        [mobile] = [p for p in self.structural["profiles"] if p["identity"][1] == generator.MOBILE]
        [status] = [self.structural["fields"][i] for i in mobile["fieldIndexes"]
                    if self.structural["fields"][i]["field"] == "status"]
        [minimum] = [check for check in status["checks"] if check["predicate"] == "minimum"]
        rules = list(self.report["rules"])
        rule_id = minimum["ruleID"]
        rules[rule_id] = {**rules[rule_id], "value": 2}
        with self.assertRaisesRegex(ValueError, "structural rule inventory disagreement"):
            generator.structural_rule_coverage(self.index, {**self.report, "rules": rules})

        # The changed element cannot be projected using the previous base wire multiplicity.
        resource = self.index.resources[(*mobile["identity"], "StructureDefinition")]
        entry = generator.rows(resource)["Observation.status"]
        original = entry["base"]
        try:
            entry["base"] = {**original, "max": "unknown"}
            coverage = generator.structural_rule_coverage(self.index, self.report)
            [changed] = [p for p in coverage["profiles"] if p["identity"] == mobile["identity"]]
            self.assertNotIn("status", {coverage["fields"][i]["field"] for i in changed["fieldIndexes"]})
        finally:
            entry["base"] = original

        [questionnaire] = [p for p in self.structural["profiles"] if p["identity"][1].endswith("/grove-questionnaire")]
        resource = self.index.resources[(*questionnaire["identity"], "StructureDefinition")]
        entry = generator.rows(resource)["Questionnaire.subjectType"]
        original = entry["base"]
        try:
            entry["base"] = {**original, "max": "1"}
            coverage = generator.structural_rule_coverage(self.index, self.report)
            [changed] = [p for p in coverage["profiles"] if p["identity"] == questionnaire["identity"]]
            self.assertNotIn("subjectType", {coverage["fields"][i]["field"] for i in changed["fieldIndexes"]})
        finally:
            entry["base"] = original

    def test_nested_projection_accounts_for_exact_effective_obligations(self):
        snapshots = {tuple(row["identity"]): row for row in self.report["snapshots"]}
        direct = {tuple(row["identity"]): row for row in self.structural["profiles"]}
        for profile in self.nested["profiles"]:
            identity = tuple(profile["identity"])
            row = snapshots[identity]
            direct_ids = {check["ruleID"] for i in direct[identity]["fieldIndexes"]
                          for check in self.structural["fields"][i]["checks"]}
            nested_ids = {check["ruleID"] for i in profile["fieldIndexes"] for check in self.nested["fields"][i]["checks"]}
            self.assertFalse(direct_ids & nested_ids)
            self.assertEqual(direct_ids | nested_ids | set(profile["unmappedRuleIDs"]), set(row["snapshotRules"]))
            self.assertEqual(set(profile["unresolvedReferenceIDs"]), set(row["references"]))
            self.assertEqual(profile["effectiveRuleCount"], len(set(row["snapshotRules"])))
            for field_index in profile["fieldIndexes"]:
                field = self.nested["fields"][field_index]
                parts = [item["field"] for item in field["parents"]] + [field["field"]]
                path = profile["resourceType"] + "." + ".".join(parts)
                for check in field["checks"]:
                    rule = self.report["rules"][check["ruleID"]]
                    self.assertEqual(rule["element"], field.get("identifierSliceElement", path))
                    self.assertEqual(rule["path"], path)
                    self.assertIn(rule["kind"], {"min", "max", "patternCodeableConcept"} if "identifierSliceBindingField" in field else {"min", "max"})
                    self.assertIn(check["ruleID"], row["snapshotRules"])
        [heart_rate] = [p for p in self.nested["profiles"] if p["identity"][1] == generator.MOBILE]
        self.assertEqual([p[1] for p in heart_rate["requiredImposedProfiles"]], [generator.HEART_RATE])
        self.assertFalse(heart_rate["complete"])
        self.assertEqual(heart_rate["executionStatus"], "unresolved")

    def test_named_observation_identifier_structural_proves_exact_sibling_roles(self):
        bindings = self.report["requiredBindingCoverage"]
        fields = self.nested["fields"]
        expected = {791, 792, 796, 810, 816, 817, 819, 823, 829, 834, 839}
        [mobile] = [p for p in self.nested["profiles"] if p["identity"][1] == generator.MOBILE]
        source_record = {check["ruleID"] for i in mobile["fieldIndexes"]
                         if fields[i].get("identifierSliceElement", "").startswith("Observation.identifier:sourceRecord")
                         for check in fields[i]["checks"]}
        self.assertEqual(source_record, expected)
        self.assertEqual(self.nested["identifierSliceApplications"],
                         {"identifierRolePattern": 860, "maximum": 6880, "minimum": 1356})
        for profile in self.nested["profiles"]:
            selectors = profile.get("identifierSliceBindings", [])
            if not selectors:
                continue
            binding_profile = next(p for p in bindings["profiles"] if p["identity"] == profile["identity"])
            self.assertTrue(set(selectors) <= set(binding_profile["fieldIndexes"]))
            for i in profile["fieldIndexes"]:
                field = fields[i]
                selector_index = field.get("identifierSliceBindingField")
                if selector_index is None:
                    continue
                self.assertIn(selector_index, selectors)
                selector = bindings["fields"][selector_index]["identifierSlice"]
                root = "Observation.identifier:" + selector["name"]
                self.assertTrue(field["identifierSliceElement"] == root or field["identifierSliceElement"].startswith(root + "."))
                self.assertEqual(bool(field["parents"]), field["identifierSliceElement"] != root)

    def test_structural_identifier_selector_refuses_changed_role_and_overlapping_sibling(self):
        from generate_grove_fhir_identifier_structural import append_identifier_slice_structural
        [mobile] = [p for p in self.nested["profiles"] if p["identity"][1] == generator.MOBILE]
        resource = self.index.resources[(*mobile["identity"], "StructureDefinition")]
        elements = generator.rows(resource)
        target = elements["Observation.identifier:sourceRecord.type"]
        original = deepcopy(target["patternCodeableConcept"])
        source_output = elements["Observation.identifier:sourceOutput.type"]["patternCodeableConcept"]
        changed_role = deepcopy(original)
        changed_role["coding"][0]["code"] = "other-role"
        for pattern in [changed_role, deepcopy(source_output)]:
            try:
                target["patternCodeableConcept"] = pattern
                updated = {**self.nested, "profiles": [deepcopy(mobile)]}
                with self.subTest(pattern=pattern), self.assertRaisesRegex(ValueError, "identifier selector"):
                    append_identifier_slice_structural(self.index, self.report, updated)
            finally:
                target["patternCodeableConcept"] = deepcopy(original)

    def test_nested_core_chain_and_ancestor_mutations(self):
        [questionnaire] = [p for p in self.nested["profiles"] if p["identity"][1].endswith("/grove-questionnaire")]
        def paths(coverage, profile):
            return {
                ".".join([member["field"] for member in coverage["fields"][i]["parents"]] + [coverage["fields"][i]["field"]]):
                coverage["fields"][i] for i in profile["fieldIndexes"]
            }
        fields = paths(self.nested, questionnaire)
        question = fields["item.enableWhen.question"]
        self.assertEqual([(x["field"], x["repeating"]) for x in question["parents"]], [("item", True), ("enableWhen", True)])
        self.assertNotIn("item.item.linkId", fields)
        # A narrowed effective array still uses the core wire multiplicity; changing an ancestor's source
        # base or introducing a slice must remove every descendant from the projection.
        resource = self.index.resources[(*questionnaire["identity"], "StructureDefinition")]
        entry = generator.rows(resource)["Questionnaire.item"]
        original = deepcopy(entry)
        for change in ({"base": {**entry["base"], "max": "1"}},
                       {"slicing": {"discriminator": [{"type": "value", "path": "linkId"}], "rules": "open"}}):
            try:
                entry.update(change)
                updated = generator.nested_structural_rule_coverage(self.index, self.report, self.structural)
                [profile] = [p for p in updated["profiles"] if p["identity"] == questionnaire["identity"]]
                self.assertFalse(any(path.startswith("item.") for path in paths(updated, profile)))
            finally:
                entry.clear()
                entry.update(deepcopy(original))
        [minimum] = [x for x in question["checks"] if x["predicate"] == "minimum"]
        rule_id = minimum["ruleID"]
        rules = list(self.report["rules"])
        rules[rule_id] = {**rules[rule_id], "value": 2}
        with self.assertRaisesRegex(ValueError, "nested rule inventory disagreement"):
            generator.nested_structural_rule_coverage(self.index, {**self.report, "rules": rules}, self.structural)

    def test_inherited_invariant_projection_owns_exact_unsliced_rules(self):
        from generate_grove_fhir_inherited_invariants import EXPRESSIONS
        prior = {tuple(profile["identity"]): profile for profile in self.nested["profiles"]}
        snapshots = {tuple(row["identity"]): row for row in self.report["snapshots"]}
        members = self.inherited["members"]
        fields = self.inherited["fields"]
        for profile in self.inherited["profiles"]:
            identity = tuple(profile["identity"])
            row = snapshots[identity]
            mapped = set()
            for field_index in profile["fieldIndexes"]:
                field = fields[field_index]
                path = ".".join([row["type"]] + [
                    members[i]["logical"] + ("[x]" if members[i]["choice"] else "")
                    for i in field["parents"] + [field["target"]]
                ])
                self.assertTrue(all(members[i]["arms"] for i in field["parents"] + [field["target"]]))
                for check in field["checks"]:
                    rule = self.report["rules"][check["ruleID"]]
                    source, expression, predicate = EXPRESSIONS[rule["value"]["key"]]
                    expected_element = field.get("urlSlice", {}).get("element", path)
                    if "identifierSliceBindingField" in field:
                        binding = self.report["requiredBindingCoverage"]["fields"][field["identifierSliceBindingField"]]
                        slice_id = self.report["rules"][binding["ruleID"]]["element"].removesuffix(".use")
                        aggregate = row["type"] + ".identifier"
                        self.assertTrue(path == aggregate or path.startswith(aggregate + "."))
                        expected_element = slice_id + path[len(aggregate):]
                    if field.get("effectiveChoice", {}).get("type") is not None and "urlSlice" not in field:
                        aggregate = "Observation.effective[x]"
                        self.assertTrue(path == aggregate or path.startswith(aggregate + "."))
                        expected_element = field["effectiveChoice"]["element"] + path[len(aggregate):]
                    if "componentOccurrence" in field:
                        aggregate = "Observation.component"
                        self.assertTrue(path == aggregate or path.startswith(aggregate + "."))
                        expected_element = field["componentOccurrence"]["element"] + path[len(aggregate):]
                    for family in ("rootQuantity", "categoryCodingOccurrence"):
                        if family in field:
                            expected_element = field[family]["element"]
                    self.assertEqual(rule["element"], expected_element)
                    self.assertEqual(rule["path"], path)
                    self.assertEqual(rule["value"]["expression"], expression)
                    self.assertEqual(check["predicate"], predicate)
                    self.assertIn(rule["value"]["source"], {generator.FHIR + source, generator.FHIR + source + "|4.0.1"})
                    self.assertIn(check["ruleID"], row["snapshotRules"])
                    mapped.add(check["ruleID"])
            self.assertEqual(mapped | set(profile["unmappedRuleIDs"]), set(prior[identity]["unmappedRuleIDs"]))
            self.assertFalse(mapped & set(profile["unmappedRuleIDs"]))
            self.assertEqual(profile["unresolvedReferenceIDs"], prior[identity]["unresolvedReferenceIDs"])
            self.assertFalse(profile["complete"])
        [mobile] = [p for p in self.inherited["profiles"] if p["identity"][1] == generator.MOBILE]
        fields_by_id = {check["ruleID"]: fields[i] for i in mobile["fieldIndexes"] for check in fields[i]["checks"]}
        [extension] = [field for i, field in fields_by_id.items() if self.report["rules"][i]["element"] == "Observation.extension"
                       and self.report["rules"][i]["value"]["key"] == "ext-1"]
        self.assertEqual(members[extension["target"]]["logical"], "extension")
        [extension_arm] = members[extension["target"]]["arms"]
        children = self.inherited["shapes"][extension_arm["shape"]]["children"]
        [child] = [members[i] for i in children if members[i]["logical"] == "extension"]
        self.assertEqual([arm["typeCode"] for arm in child["arms"]], ["Extension"])
        self.assertTrue(child["repeating"])
        [choice] = [field for i, field in fields_by_id.items() if self.report["rules"][i]["element"] == "Observation.value[x]"]
        self.assertEqual([arm["name"] for arm in members[choice["target"]]["arms"]], ["valueQuantity"])
        self.assertIn("valueString", members[choice["target"]]["knownNames"])

    def test_root_observation_occurrences_use_exact_core_discriminators(self):
        from generate_grove_fhir_inherited_invariants import CATEGORY, PRIMARY_CODING, ROOT_QUANTITY, literal_coding_slices, quantity_roots
        [profile] = [p for p in self.inherited["profiles"] if p["identity"][1] == generator.HEART_RATE]
        resource = self.index.resources[(*profile["identity"], "StructureDefinition")]
        source = profile["identity"][0]
        elements = generator.rows(resource)
        self.assertEqual(quantity_roots(self.index, source, elements), [ROOT_QUANTITY, ROOT_QUANTITY + ":valueQuantity"])
        self.assertEqual(literal_coding_slices(self.index, source, elements, CATEGORY),
                         {CATEGORY + ":VSCat": {"system": "http://terminology.hl7.org/CodeSystem/observation-category", "code": "vital-signs"}})
        self.assertEqual(literal_coding_slices(self.index, source, elements, PRIMARY_CODING),
                         {PRIMARY_CODING + ":HeartRateCode": {"system": "http://loinc.org", "code": "8867-4"}})
        mutations = [
            (ROOT_QUANTITY, ROOT_QUANTITY, "slicing", {"rules": "open", "discriminator": [{"type": "type", "path": "$this"}]}),
            (ROOT_QUANTITY, ROOT_QUANTITY + ":valueQuantity", "type", [{"code": "CodeableConcept"}]),
            (CATEGORY, CATEGORY, "slicing", {"rules": "open", "discriminator": [{"type": "value", "path": "coding.code"}]}),
            (CATEGORY, CATEGORY + ":VSCat.coding", "min", 0),
            (CATEGORY, CATEGORY + ":VSCat.coding.code", "patternCode", "other"),
            (PRIMARY_CODING, PRIMARY_CODING + ":HeartRateCode.system", "max", "*"),
            (PRIMARY_CODING, PRIMARY_CODING + ":HeartRateCode.system", "fixedUri", ""),
            (PRIMARY_CODING, PRIMARY_CODING + ":HeartRateCode", "sliceName", "HeartRateCode/reslice"),
        ]
        for root, element_id, key, value in mutations:
            changed = deepcopy(elements)
            changed[element_id][key] = value
            with self.subTest(root=root, element=element_id, key=key):
                if root == ROOT_QUANTITY:
                    self.assertEqual(quantity_roots(self.index, source, changed), [])
                else:
                    self.assertEqual(literal_coding_slices(self.index, source, changed, root), {})
        for root, name in ((CATEGORY, "VSCat"), (PRIMARY_CODING, "HeartRateCode")):
            changed = deepcopy(elements)
            old = root + ":" + name
            duplicate = root + ":duplicate"
            for element_id, element in elements.items():
                if element_id == old or element_id.startswith(old + "."):
                    new_id = duplicate + element_id[len(old):]
                    changed[new_id] = deepcopy(element)
                    changed[new_id]["id"] = new_id
                    if element_id == old:
                        changed[new_id]["sliceName"] = "duplicate"
            self.assertEqual(literal_coding_slices(self.index, source, changed, root), {})
        mapped = {self.report["rules"][check["ruleID"]]["element"]
                  for i in profile["fieldIndexes"] for check in self.inherited["fields"][i]["checks"]}
        for element_id in (ROOT_QUANTITY + ":valueQuantity.value", ROOT_QUANTITY + ":valueQuantity.extension",
                           CATEGORY + ":VSCat.coding.code", PRIMARY_CODING + ":HeartRateCode.code"):
            self.assertIn(element_id, mapped)

    def test_identifier_collections_reuse_signed_selector_and_explicit_extension_wire(self):
        inherited = self.inherited
        bindings = self.report["requiredBindingCoverage"]
        by_profile = {tuple(profile["identity"]): profile for profile in bindings["profiles"]}
        count = slices = 0
        ids = set()
        for profile in inherited["profiles"]:
            for index in profile["fieldIndexes"]:
                field = inherited["fields"][index]
                collection = field.get("identifierCollection")
                if collection is None:
                    continue
                count += len(field["checks"])
                ids.update(check["ruleID"] for check in field["checks"])
                if collection.get("extensionSlice"):
                    slices += len(field["checks"])
                    binding_index = field["identifierSliceBindingField"]
                    self.assertIn(binding_index, by_profile[tuple(profile["identity"])]["fieldIndexes"])
                    binding = bindings["fields"][binding_index]
                    slice_id = self.report["rules"][binding["ruleID"]]["element"].removesuffix(".use")
                    self.assertEqual(collection["element"], slice_id + ".extension")
                    member = inherited["members"][field["target"]]
                    self.assertEqual(member["logical"], "extension")
                    self.assertTrue(member["repeating"])
                    self.assertEqual([arm["typeCode"] for arm in member["arms"]], ["Extension"])
                    self.assertEqual({check["predicate"] for check in field["checks"]}, {"element", "extension"})
                else:
                    self.assertNotIn("identifierSliceBindingField", field)
        self.assertEqual((count, slices, len(ids)), (3177, 1832, 75))

    def test_component_occurrences_require_distinct_literal_code_patterns(self):
        from generate_grove_fhir_inherited_invariants import component_slice_selectors
        row = next(row for row in self.report["snapshots"] if row["identity"][1].endswith("/healthkit-audiogram-panel"))
        elements = generator.rows(self.index.resources[(*row["identity"], "StructureDefinition")])
        proof = component_slice_selectors(self.index, row["identity"][0], elements)
        self.assertIsNotNone(proof)
        self.assertEqual(len(proof[2]), 23)
        self.assertEqual(proof[2]["Observation.component:left-250"], {"system": "http://loinc.org", "code": "91375-6"})
        self.assertEqual(proof[2]["Observation.component:right-250"], {"system": "http://loinc.org", "code": "91374-9"})
        for mutation in ("wrongDiscriminator", "duplicatePattern", "multipleCoding", "metadataPattern", "reslice", "wrongWire", "foreignBase"):
            changed = deepcopy(elements)
            root = changed["Observation.component"]
            code = changed["Observation.component:left-250.code"]
            if mutation == "wrongDiscriminator":
                root["slicing"]["discriminator"] = [{"type": "value", "path": "code"}]
            elif mutation == "duplicatePattern":
                code["patternCodeableConcept"] = deepcopy(changed["Observation.component:right-250.code"]["patternCodeableConcept"])
            elif mutation == "multipleCoding":
                code["patternCodeableConcept"]["coding"].append({"system": "http://loinc.org", "code": "other"})
            elif mutation == "metadataPattern":
                code["patternCodeableConcept"]["coding"][0]["display"] = "Other"
            elif mutation == "reslice":
                changed["Observation.component:left-250"]["sliceName"] = "left-250/other"
            elif mutation == "wrongWire":
                code["max"] = "*"
            else:
                code["base"]["path"] = "Other.code"
            with self.subTest(mutation=mutation):
                self.assertIsNone(component_slice_selectors(self.index, row["identity"][0], changed))
        count = 0
        rule_ids = set()
        reused = 0
        reused_profiles = set()
        reused_fields = set()
        bindings = self.report["requiredBindingCoverage"]
        by_profile = {tuple(p["identity"]): p for p in bindings["profiles"]}
        for profile in self.inherited["profiles"]:
            for i in profile["fieldIndexes"]:
                field = self.inherited["fields"][i]
                if "componentOccurrence" not in field:
                    continue
                count += len(field["checks"])
                rule_ids.update(check["ruleID"] for check in field["checks"])
                pattern = field["componentOccurrence"].get("pattern", {})
                if "bindingField" in pattern:
                    identity = tuple(profile["identity"])
                    self.assertIn(pattern["bindingField"], by_profile[identity]["fieldIndexes"])
                    binding = bindings["fields"][pattern["bindingField"]]
                    self.assertEqual(pattern["bindingField"], 63)
                    self.assertEqual(set(pattern), {"bindingField", "shape"})
                    self.assertEqual(binding["componentSlice"]["name"], "heartRateMotionContext")
                    self.assertEqual(binding["ruleID"], 2731)
                    reused += len(field["checks"])
                    reused_profiles.add(identity)
                    reused_fields.add(i)
        self.assertEqual((count, len(rule_ids)), (2625, 978))
        self.assertEqual((reused, len(reused_profiles), len(reused_fields)), (696, 116, 5))

    def test_effective_choice_proves_closed_datatype_partition_and_narrows_optional_siblings(self):
        from generate_grove_fhir_inherited_invariants import effective_choice_slices
        mobile = next(row for row in self.report["snapshots"] if row["identity"][1] == generator.MOBILE)
        narrowed = next(row for row in self.report["snapshots"] if row["identity"][1].endswith("/grove-mobile-step-count"))
        for row, expected in ((mobile, {"dateTime", "Period"}), (narrowed, {"Period"})):
            elements = generator.rows(self.index.resources[(*row["identity"], "StructureDefinition")])
            proof = effective_choice_slices(self.index, row["identity"][0], elements)
            self.assertIsNotNone(proof)
            self.assertEqual(set(proof[2].values()), expected)
        elements = generator.rows(self.index.resources[(*mobile["identity"], "StructureDefinition")])
        for mutation in ("open", "ordered", "wrongDiscriminator", "duplicateType", "missingSibling", "reslice"):
            changed = deepcopy(elements)
            root = changed["Observation.effective[x]"]
            if mutation == "open":
                root["slicing"]["rules"] = "open"
            elif mutation == "ordered":
                root["slicing"]["ordered"] = True
            elif mutation == "wrongDiscriminator":
                root["slicing"]["discriminator"] = [{"type": "value", "path": "$this"}]
            elif mutation == "duplicateType":
                changed["Observation.effective[x]:effectivePeriod"]["type"] = [{"code": "dateTime"}]
            elif mutation == "missingSibling":
                del changed["Observation.effective[x]:effectivePeriod"]
            else:
                changed["Observation.effective[x]:effectivePeriod"]["sliceName"] = "effectivePeriod/other"
            with self.subTest(mutation=mutation):
                self.assertIsNone(effective_choice_slices(self.index, mobile["identity"][0], changed))
        changed = deepcopy(elements)
        changed["Observation.effective[x]"]["type"] = [{"code": "Period"}]
        changed["Observation.effective[x]:effectiveDateTime"]["min"] = 1
        self.assertIsNone(effective_choice_slices(self.index, mobile["identity"][0], changed))

        count = 0
        rule_ids = set()
        for profile in self.inherited["profiles"]:
            for i in profile["fieldIndexes"]:
                field = self.inherited["fields"][i]
                if "effectiveChoice" not in field:
                    continue
                count += len(field["checks"])
                rule_ids.update(check["ruleID"] for check in field["checks"])
        self.assertEqual((count, len(rule_ids)), (2890, 19))

    def test_inherited_identifier_slices_reuse_exact_binding_selectors(self):
        from generate_grove_fhir_inherited_invariants import prove_identifier_binding_selector
        inherited = self.inherited
        bindings = self.report["requiredBindingCoverage"]
        binding_profiles = {tuple(profile["identity"]): profile for profile in bindings["profiles"]}
        snapshots = {tuple(row["identity"]): row for row in self.report["snapshots"]}
        count = 0
        ids = set()
        for profile in inherited["profiles"]:
            for index in profile["fieldIndexes"]:
                field = inherited["fields"][index]
                selector_index = field.get("identifierSliceBindingField")
                if selector_index is None or "identifierCollection" in field:
                    continue
                identity = tuple(profile["identity"])
                self.assertIn(selector_index, binding_profiles[identity]["fieldIndexes"])
                self.assertIn("identifierSlice", bindings["fields"][selector_index])
                self.assertEqual(len(field["checks"]), 1)
                [check] = field["checks"]
                self.assertEqual(check["predicate"], "element")
                count += 1
                ids.add(check["ruleID"])
        self.assertEqual((count, len(ids)), (6412, 182))

        [mobile] = [profile for profile in inherited["profiles"] if profile["identity"][1] == generator.MOBILE]
        identity = tuple(mobile["identity"])
        resource = self.index.resources[(*identity, "StructureDefinition")]
        elements = generator.rows(resource)
        row = snapshots[identity]
        fields = [bindings["fields"][i] for i in binding_profiles[identity]["fieldIndexes"]]
        [record] = [field for field in fields if field.get("identifierSlice", {}).get("name") == "sourceRecord"]
        rules = self.report["rules"]
        self.assertEqual(prove_identifier_binding_selector(self.index, row, elements, rules, record), "Observation.identifier:sourceRecord")
        for mutation in ("wrongRoleCode", "foreignBindingRule", "wrongFieldKind"):
            changed = deepcopy(record)
            if mutation == "wrongRoleCode":
                changed["identifierSlice"]["code"] = "wrong"
            elif mutation == "foreignBindingRule":
                changed["ruleID"] = next(field["ruleID"] for field in fields
                                         if field.get("identifierSlice", {}).get("name") == "sourceOutput")
            else:
                changed["kind"] = "concept"
            with self.subTest(mutation=mutation), self.assertRaisesRegex(ValueError, "identifier selector"):
                prove_identifier_binding_selector(self.index, row, elements, rules, changed)

        changed_elements = deepcopy(elements)
        changed_elements["Observation.identifier:sourceOutput.type"]["patternCodeableConcept"] = deepcopy(
            changed_elements["Observation.identifier:sourceRecord.type"]["patternCodeableConcept"])
        with self.assertRaisesRegex(ValueError, "identifier selector wire proof disagreement"):
            prove_identifier_binding_selector(self.index, row, changed_elements, rules, record)

    def test_inherited_extension_slice_proves_all_sibling_urls(self):
        from generate_grove_fhir_inherited_invariants import extension_slice_selectors
        [mobile] = [p for p in self.inherited["profiles"] if p["identity"][1] == generator.MOBILE]
        resource = self.index.resources[(*mobile["identity"], "StructureDefinition")]
        elements = generator.rows(resource)
        aggregate = elements["Observation.extension"]
        selectors = extension_slice_selectors(self.index, mobile["identity"][0], aggregate, elements)
        self.assertEqual(set(selectors), {
            "Observation.extension:writerRecordVersion", "Observation.extension:recordingMethod",
            "Observation.extension:gatewayDevice", "Observation.extension:researchStudy",
        })
        writer = selectors["Observation.extension:writerRecordVersion"]
        self.assertEqual(writer["url"], generator.GROVE + "mobile/StructureDefinition/grove-writer-record-version")
        self.assertEqual(writer["profile"][1], writer["url"])
        for mutation in ("wrongDiscriminator", "duplicateURL", "unknownProfile", "reslice", "localURL", "rootPattern"):
            changed = deepcopy(elements)
            if mutation == "wrongDiscriminator":
                changed["Observation.extension"]["slicing"]["discriminator"][0]["path"] = "value"
            elif mutation == "duplicateURL":
                changed["Observation.extension:recordingMethod"]["type"] = deepcopy(
                    changed["Observation.extension:writerRecordVersion"]["type"])
            elif mutation == "unknownProfile":
                changed["Observation.extension:recordingMethod"]["type"][0]["profile"] = ["https://example.org/unknown"]
            elif mutation == "reslice":
                e = changed["Observation.extension:recordingMethod"]
                e["slicing"] = {"discriminator": [{"type": "value", "path": "url"}], "rules": "open"}
            elif mutation == "localURL":
                changed["Observation.extension:gatewayDevice.url"]["fixedUri"] = "https://example.org/other"
            else:
                changed["Observation.extension:gatewayDevice"]["patternExtension"] = {"url": "https://example.org/other"}
            with self.subTest(mutation=mutation):
                self.assertEqual(extension_slice_selectors(
                    self.index, mobile["identity"][0], changed["Observation.extension"], changed), {})
        target = self.index.resources[(*writer["profile"], "StructureDefinition")]
        url_element = generator.rows(target)["Extension.url"]
        original = deepcopy(url_element)
        try:
            url_element["patternUri"] = "https://example.org/conflict"
            self.assertEqual(extension_slice_selectors(self.index, mobile["identity"][0], aggregate, elements), {})
        finally:
            url_element.clear()
            url_element.update(original)
        original_base = target["baseDefinition"]
        try:
            target["baseDefinition"] = "http://hl7.org/fhir/StructureDefinition/Element"
            self.assertEqual(extension_slice_selectors(self.index, mobile["identity"][0], aggregate, elements), {})
        finally:
            target["baseDefinition"] = original_base

    def test_inherited_invariant_refuses_stale_expression_and_slice_ancestor(self):
        from generate_grove_fhir_inherited_invariants import generated_inherited_invariants
        [mobile] = [p for p in self.inherited["profiles"] if p["identity"][1] == generator.MOBILE]
        checks = [check for i in mobile["fieldIndexes"] for check in self.inherited["fields"][i]["checks"]]
        [rule_id] = [check["ruleID"] for check in checks if self.report["rules"][check["ruleID"]]["element"] == "Observation.status"]
        for change in ({"expression": "true"}, {"source": "http://example.org/Other"}):
            rules = list(self.report["rules"])
            rule = deepcopy(rules[rule_id])
            rule["value"].update(change)
            rules[rule_id] = rule
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, "inherited invariant provenance disagreement"):
                generated_inherited_invariants(self.index, {**self.report, "rules": rules}, self.structural, self.nested)
        [questionnaire] = [p for p in self.inherited["profiles"] if p["identity"][1].endswith("/grove-questionnaire")]
        resource = self.index.resources[(*questionnaire["identity"], "StructureDefinition")]
        item = generator.rows(resource)["Questionnaire.item"]
        original = deepcopy(item)
        try:
            item["slicing"] = {"discriminator": [{"type": "value", "path": "linkId"}], "rules": "open"}
            updated = generated_inherited_invariants(self.index, self.report, self.structural, self.nested)
            [profile] = [p for p in updated["profiles"] if p["identity"] == questionnaire["identity"]]
            for index in profile["fieldIndexes"]:
                field = updated["fields"][index]
                self.assertFalse(any(updated["members"][member]["logical"] == "item" for member in field["parents"]))
        finally:
            item.clear()
            item.update(original)

    def test_heart_rate_rule_mapping_refuses_semantic_drift(self):
        [mobile] = [p for p in self.rule_coverage if p["identity"][1] == generator.MOBILE]
        for check, replacement in (
            ("obs6", {"expression": "true"}),
            ("mobileResult", {"expression": "value.exists()"}),
            ("statusBinding", {"strength": "preferred"}),
            ("statusBinding", {"valueSet": "http://example.org/ValueSet/unrelated"}),
        ):
            original_id = mobile["mapped"][check]["ruleID"]
            rules = list(self.report["rules"])
            rule = deepcopy(rules[original_id])
            rule["value"].update(replacement)
            rules[original_id] = rule
            with self.subTest(check=check, replacement=replacement), self.assertRaisesRegex(ValueError, f"unsupported {check}"):
                generator.heart_rate_rule_coverage(self.index, {**self.report, "rules": rules}, self.heart)

        [imposed] = [p for p in self.rule_coverage if p["identity"][1] == generator.HEART_RATE]
        rules = list(self.report["rules"])
        identifier = imposed["mapped"]["vs2"]["ruleID"]
        rule = deepcopy(rules[identifier])
        rule["value"]["expression"] = "component.exists()"
        rules[identifier] = rule
        with self.assertRaisesRegex(ValueError, "unsupported vs2"):
            generator.heart_rate_rule_coverage(self.index, {**self.report, "rules": rules}, self.heart)

        # A key or a rule ID alone cannot claim a mapping to a different element.
        rules = list(self.report["rules"])
        identifier = mobile["mapped"]["primaryPattern"]["ruleID"]
        rules[identifier] = {**rules[identifier], "element": "Observation.component.code"}
        with self.assertRaisesRegex(ValueError, "unsupported primaryPattern"):
            generator.heart_rate_rule_coverage(self.index, {**self.report, "rules": rules}, self.heart)

    def test_heart_rate_mapping_refuses_changed_source_path_discriminator_and_fixed_fields(self):
        [mobile] = [p for p in self.rule_coverage if p["identity"][1] == generator.MOBILE]
        [imposed] = [p for p in self.rule_coverage if p["identity"][1] == generator.HEART_RATE]
        for profile, check, replacement in (
            (mobile, "obs6", {"source": "http://example.org/StructureDefinition/Other"}),
            (mobile, "statusMinimum", {"path": "Observation.component.status"}),
            (imposed, "sliceSystem", {"value": "http://example.org"}),
            (imposed, "sliceCode", {"value": "1234-5"}),
        ):
            identifier = profile["mapped"][check]["ruleID"]
            rules = list(self.report["rules"])
            rule = deepcopy(rules[identifier])
            resource = self.index.resources[(*profile["identity"], "StructureDefinition")]
            element = generator.rows(resource)[rule["element"]]
            original_element = deepcopy(element)
            try:
                if "source" in replacement:
                    [constraint] = [item for item in element["constraint"] if item["key"] == rule["value"]["key"]]
                    constraint.update(replacement)
                    rule["value"].update(replacement)
                elif "path" in replacement:
                    element["path"] = replacement["path"]
                    rule.update(replacement)
                else:
                    element[rule["kind"]] = replacement["value"]
                    rule.update(replacement)
                rules[identifier] = rule
                with self.subTest(check=check), self.assertRaisesRegex(ValueError, f"unsupported {check}"):
                    generator.heart_rate_rule_coverage(self.index, {**self.report, "rules": rules}, self.heart)
            finally:
                element.clear()
                element.update(original_element)

        resource = self.index.resources[(*imposed["identity"], "StructureDefinition")]
        slice_parent = generator.rows(resource)["Observation.code.coding"]
        original = deepcopy(slice_parent["slicing"])
        try:
            slice_parent["slicing"]["discriminator"] = [{"type": "value", "path": "code"}]
            with self.assertRaisesRegex(ValueError, "unsupported heart-rate slice discriminator"):
                generator.heart_rate_rule_coverage(self.index, self.report, self.heart)
        finally:
            slice_parent["slicing"] = original


    def test_device_facts_use_pinned_open_slices_and_required_terminology(self):
        devices = generator.device_facts(self.index, self.roots, self.device_versions)
        by_name = {key.rsplit("/", 1)[1]: value for key, value in devices.items()}
        application = by_name["grove-application-device"]
        healthkit = by_name["healthkit-application-device"]
        host = by_name["grove-host-device"]
        recording = by_name["grove-recording-device"]
        self.assertEqual(len(devices), 4)
        for profile in devices.values():
            self.assertEqual(profile["cardinality"]["identifier.system"], [1, 1])
            self.assertEqual(profile["cardinality"]["identifier.value"], [1, 1])
            self.assertEqual(profile["bindings"]["status"], ["active", "entered-in-error", "inactive", "unknown"])
            self.assertIn("user-friendly-name", profile["bindings"]["deviceName.type"])
            self.assertNotIn("Active", profile["bindings"]["status"])
        self.assertEqual(application["parent"], generator.GROVE + "mobile/StructureDefinition/grove-host-device")
        self.assertEqual(healthkit["parent"], application["parent"])
        self.assertEqual(application["slices"]["deviceName"], [{
            "name": "applicationName", "cardinality": [1, 1], "code": "user-friendly-name"}])
        self.assertEqual(healthkit["slices"]["deviceName"], application["slices"]["deviceName"])
        self.assertEqual({s["code"] for s in healthkit["slices"]["identifier"]}, {"device-snapshot", "apple-bundle-id"})
        apple = next(s for s in healthkit["slices"]["identifier"] if s["code"] == "apple-bundle-id")
        self.assertEqual(apple["fixedSystem"], generator.GROVE + "healthkit/NamingSystem/apple-bundle-id")
        self.assertEqual({s["code"]: s["cardinality"] for s in host["slices"]["version"]},
                         {"os-version": [1, 1], "os-name": [0, 1], "os-build": [0, 1]})
        self.assertEqual({s["code"] for s in recording["slices"]["version"]},
                         {"531974", "531975", "531976", "os-version", "os-name", "os-build"})
        for profile in devices.values():
            for item in profile["slices"]["version"]:
                terminology = self.device_versions.get(profile["identity"][1], {}).get(item["name"])
                if terminology:
                    self.assertEqual(item["preferredDisplay"], terminology["preferredDisplay"])
                    self.assertEqual(item["preferredVersion"], "2024-12-05")
                else:
                    expected = {"build": "Build", "os-version": "Operating system version",
                                "os-name": "Operating system name", "os-build": "Operating system build"}.get(item["code"])
                    self.assertEqual(item.get("preferredDisplay"), expected)
                    self.assertEqual(item.get("preferredVersion"), generator.VERSION if expected else None)
        self.assertEqual(recording["cardinality"]["version.type"], [1, 1])
        self.assertEqual({s["code"] for s in recording["slices"]["identifier"]},
                         {"device-snapshot", "recording-device", "device-local-identifier"})
        key, original = generator.guide_profile(self.index, self.roots, application["parent"])
        changed = deepcopy(original)
        generator.rows(changed)["Device.version"]["slicing"]["rules"] = "closed"
        with patch.dict(self.index.resources, {key: changed}), self.assertRaisesRegex(ValueError, "Device slicing"):
            generator.device_facts(self.index, self.roots, self.device_versions)

    def test_unknown_choice_constraint_and_adapter_status_fail_generation(self):
        measurement = next(m for m in self.catalogs[0]["measurements"] if m["id"] == "step-count")
        canonical = self.catalogs[0]["canonicalRoot"] + "/" + measurement["profile"]
        key, real = generator.guide_profile(self.index, self.roots, canonical)
        for field in ("effective", "rule"):
            changed = deepcopy(real)
            elements = generator.rows(changed)
            if field == "effective":
                elements["Observation.effective[x]"]["type"].append({"code": "Timing"})
            else:
                rule = next(c for c in elements["Observation"]["constraint"] if c["key"] == "grove-step-count-period-1")
                rule["expression"] = "true"
            with self.subTest(field=field), patch.dict(self.index.resources, {key: changed}), self.assertRaises(ValueError):
                generator.scalar_facts(self.index, self.roots, measurement, self.catalogs, self.heart)
        changed = deepcopy(self.catalogs)
        provider = next(p for p in changed[3]["providers"] if p["id"] == "withings")
        row = next(r for r in provider["sourceTypes"] if r["token"] == "getactivity:steps")
        row["elements"][0]["status"] = "deferred"
        with self.assertRaisesRegex(ValueError, "source catalog"):
            generator.scalar_facts(self.index, self.roots, measurement, changed, self.heart)

    def test_blood_pressure_panel_intersection_and_grouped_source(self):
        panel = generator.blood_pressure_facts(self.index, self.roots, self.catalogs, self.heart)
        self.assertEqual(panel["imposedProfiles"], [generator.FHIR + "bp"])
        self.assertEqual(panel["inheritedProfiles"], [generator.VITAL_SIGNS])
        self.assertEqual(panel["code"], {"system": "http://loinc.org", "code": "85354-9"})
        self.assertEqual(panel["codeSlice"], [1, 1])
        self.assertEqual(panel["categorySlice"], [1, 1])
        self.assertEqual(panel["categoryCardinality"], [1, None])
        self.assertEqual(panel["effectiveTypes"], ["dateTime"])
        self.assertEqual(panel["value"], [0, 0])
        self.assertIsNone(panel["quantityValue"])
        self.assertIsNone(panel["quantityUnit"])
        self.assertEqual(panel["componentCardinality"], [2, None])
        self.assertIn("vs-3", panel["constraintKeys"])
        self.assertEqual(panel["healthKitSourceCodes"], ["HKCorrelationTypeIdentifierBloodPressure"])
        self.assertEqual(panel["withingsSourceCodes"], ["withings/getmeas:9+10"])
        self.assertEqual(panel["withingsPanelMemberCodes"], ["withings/getmeas:10", "withings/getmeas:9"])
        components = {c["id"]: c for c in panel["componentSlices"]}
        self.assertEqual(set(components), {"systolic", "diastolic"})
        for name, code in (("systolic", "8480-6"), ("diastolic", "8462-4")):
            item = components[name]
            self.assertEqual(item["code"], {"system": "http://loinc.org", "code": code})
            self.assertEqual(item["cardinality"], [1, 1])
            self.assertEqual(item["codeSlice"], [1, 1])
            self.assertEqual(item["value"], [0, 1])
            self.assertEqual(item["quantitySystem"], "http://unitsofmeasure.org")
            self.assertEqual(item["quantityCode"], "mm[Hg]")
            self.assertEqual(item["quantityCodeValueSet"], "http://hl7.org/fhir/ValueSet/ucum-vitals-common|4.0.1")
            for field in ("quantityValue", "quantityUnit", "quantitySystemCardinality", "quantityCodeCardinality"):
                self.assertEqual(item[field], [1, 1], field)
            self.assertEqual(item["quantityComparator"], [0, 1])
            self.assertEqual(item["dataAbsentReason"], [0, 1])

        changed = deepcopy(self.catalogs)
        provider = next(p for p in changed[3]["providers"] if p["id"] == "withings")
        provider["groupedMappings"][0]["members"].pop()
        with self.assertRaisesRegex(ValueError, "grouped panel source lineage"):
            generator.blood_pressure_facts(self.index, self.roots, changed, self.heart)
        swapped = deepcopy(self.catalogs)
        provider = next(p for p in swapped[3]["providers"] if p["id"] == "withings")
        for row in provider["sourceTypes"]:
            if row["token"] in ("getmeas:9", "getmeas:10"):
                for element in row["elements"]:
                    if element.get("groupedMapping") == "getmeas:9+10":
                        element["component"] = "systolic" if row["token"] == "getmeas:9" else "diastolic"
        with self.assertRaisesRegex(ValueError, "grouped panel source lineage"):
            generator.blood_pressure_facts(self.index, self.roots, swapped, self.heart)

        [unit_set] = self.index.resolve("hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/ValueSet/ucum-vitals-common|4.0.1", "ValueSet")
        without_mmhg = deepcopy(self.index.resources[unit_set])
        [include] = without_mmhg["compose"]["include"]
        include["concept"] = [concept for concept in include["concept"] if concept["code"] != "mm[Hg]"]
        with patch.dict(self.index.resources, {unit_set: without_mmhg}), self.assertRaisesRegex(ValueError, "outside imposed binding"):
            generator.blood_pressure_facts(self.index, self.roots, self.catalogs, self.heart)

        key = self.index.one("org.grovealliance.fhir.mobile#0.10.0", generator.FHIR + "bp")
        resource = deepcopy(self.index.resources[key])
        generator.rows(resource)["Observation.component"]["slicing"]["rules"] = "closed"
        with patch.dict(self.index.resources, {key: resource}), self.assertRaisesRegex(ValueError, "component slicing"):
            generator.blood_pressure_facts(self.index, self.roots, self.catalogs, self.heart)

    def test_hrv_refuses_unverified_withings_alias_and_missing_required_coding(self):
        rmssd = next(m for m in self.catalogs[0]["measurements"] if m["id"] == "heart-rate-variability-rmssd")
        sdnn = next(m for m in self.catalogs[0]["measurements"] if m["id"] == "heart-rate-variability-sdnn")
        for measurement in (rmssd, sdnn):
            changed = deepcopy(measurement)
            changed["coverage"]["withings"] = "supported"
            with self.assertRaisesRegex(ValueError, "unsupported adapter mapping"):
                generator.scalar_facts(self.index, self.roots, changed, self.catalogs, self.heart)
            changed = deepcopy(measurement)
            changed["requiredCodings"] = [{"system": "http://loinc.org", "code": "8867-4"}]
            with self.assertRaisesRegex(ValueError, "unsupported scalar profile shape"):
                generator.scalar_facts(self.index, self.roots, changed, self.catalogs, self.heart)

        changed = deepcopy(self.catalogs)
        provider = next(p for p in changed[3]["providers"] if p["id"] == "withings")
        row = next(r for r in provider["sourceTypes"] if r["token"] == "getmeas:11")
        next(e for e in row["elements"] if e["status"] == "supported")["measurementIds"].append(rmssd["id"])
        with self.assertRaisesRegex(ValueError, "source catalog adapter support"):
            generator.scalar_facts(self.index, self.roots, rmssd, changed, self.heart)

        changed = deepcopy(self.catalogs)
        row = next(r for r in changed[2]["rows"] if r["sourceTypeIdentifier"] == "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD")
        row["measurementIDs"].append(sdnn["id"])
        row["profiles"].append(changed[0]["canonicalRoot"] + "/" + sdnn["profile"])
        with self.assertRaisesRegex(ValueError, "ambiguous HealthKit adapter mapping"):
            generator.scalar_facts(self.index, self.roots, rmssd, changed, self.heart)

        source = "org.grovealliance.fhir.mobile#0.10.0"
        [key] = self.index.resolve(source, generator.GROVE + "mobile/CodeSystem/grove-mobile-measurement", "CodeSystem")
        system = deepcopy(self.index.resources[key])
        system["concept"] = [c for c in system["concept"] if c["code"] != rmssd["code"]["code"]]
        with patch.dict(self.index.resources, {key: system}), self.assertRaisesRegex(ValueError, "primary coding is outside"):
            generator.scalar_facts(self.index, self.roots, rmssd, self.catalogs, self.heart)

    def test_recording_method_preferred_displays_require_complete_unique_system(self):
        source = "org.grovealliance.fhir.mobile#0.10.0"
        [key] = self.index.resolve(source, generator.RECORDING_METHOD_SYSTEM, "CodeSystem")
        system = self.index.resources[key]
        expected = {c["code"]: c["display"] for c in system["concept"]}
        self.assertEqual(generator.recording_method_displays(self.index, self.roots), expected)
        self.assertIn("manual-entry", expected)
        for change in [{"content": "fragment"}, {"count": 4}, {"concept": [*system["concept"], system["concept"][0]]},
                       {"concept": [{"code": "manual-entry", "designation": [{"value": "other"}]}]}]:
            with patch.dict(self.index.resources, {key: {**system, **change}}), self.assertRaises(ValueError):
                generator.recording_method_displays(self.index, self.roots)
        conflicting = dict(self.index.fingerprints[key], alternative="different content")
        with patch.dict(self.index.fingerprints, {key: conflicting}), self.assertRaises(ValueError):
            generator.recording_method_displays(self.index, self.roots)


if __name__ == "__main__":
    unittest.main()
