# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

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
               if key not in {"GROVE_PROFILE_SOURCE_EVIDENCE", "GROVE_PROFILE_VALIDATOR_ASSETS"}}
        result = subprocess.run(["bash", str(script), "profile-candidate"], env=env, cwd=root,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GROVE_PROFILE_SOURCE_EVIDENCE", result.stderr)
        env["GROVE_PROFILE_SOURCE_EVIDENCE"] = str(root)
        result = subprocess.run(["bash", str(script), "profile-candidate"], env=env, cwd=root,
                                capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GROVE_PROFILE_VALIDATOR_ASSETS", result.stderr)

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

    @unittest.skipUnless(os.getenv("GROVE_PROFILE_SOURCE_EVIDENCE") and os.getenv("GROVE_PROFILE_VALIDATOR_ASSETS"),
                         "exact offline package evidence is not configured")
    def test_pinned_package_generation_matches_checked_in_swift(self):
        evidence = Path(os.environ["GROVE_PROFILE_SOURCE_EVIDENCE"])
        assets = Path(os.environ["GROVE_PROFILE_VALIDATOR_ASSETS"])
        swift, coverage = generator.generate(evidence, assets)
        checked_in = Path(__file__).parents[2] / "Sources/GroveFHIRContract/GeneratedProfileValidation.swift"
        self.assertEqual(swift, checked_in.read_text())
        report = json.loads(coverage)
        self.assertEqual(len(report["guideProfiles"]), 316)
        self.assertEqual(sum(package["inClosure"] for package in report["packages"].values()), 23)
        self.assertTrue(all(row["snapshotPresent"] for row in report["snapshots"]))
        self.assertEqual(report["guideRevision"], generator.REVISION)
        self.assertEqual(report["sourceEvidenceSHA256"], generator.SOURCE_EVIDENCE_SHA)
        self.assertEqual(report["buildProvenanceSHA256"], generator.PROVENANCE_SHA)
        self.assertEqual(report["ruleExecutionStatus"], "unresolved")
        self.assertFalse(report["nativeAdmissionQualified"])
        direct = report["structuralRuleCoverage"]
        nested = report["nestedStructuralRuleCoverage"]
        snapshots = {tuple(row["identity"]): set(row["snapshotRules"]) for row in report["snapshots"]}
        direct_profiles = {tuple(profile["identity"]): profile for profile in direct["profiles"]}
        self.assertTrue(nested["profiles"])
        for profile in nested["profiles"]:
            identity = tuple(profile["identity"])
            direct_ids = {
                check["ruleID"] for field in direct_profiles[identity]["fieldIndexes"] for check in direct["fields"][field]["checks"]
            }
            nested_ids = {
                check["ruleID"] for field in profile["fieldIndexes"] for check in nested["fields"][field]["checks"]
            }
            unresolved_ids = set(profile["unmappedRuleIDs"])
            self.assertFalse(direct_ids & nested_ids)
            self.assertFalse((direct_ids | nested_ids) & unresolved_ids)
            self.assertEqual(snapshots[identity], direct_ids | nested_ids | unresolved_ids)
            self.assertFalse(profile["complete"])
        facts = report["heartRateFacts"]
        self.assertEqual(facts["imposedProfiles"], [generator.HEART_RATE])
        self.assertEqual(facts["inheritedProfiles"], [generator.VITAL_SIGNS])
        self.assertEqual(facts["quantityUnit"], [1, 1])
        self.assertIn(f'coverageSHA256 = "{generator.digest(coverage.encode())}"', swift)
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


if __name__ == "__main__":
    unittest.main()
