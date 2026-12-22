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
        self.assert_pinned_inherited_coverage(report, nested)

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

    def assert_pinned_inherited_coverage(self, report, nested):
        from generate_grove_fhir_inherited_invariants import EXPRESSIONS

        inherited = report["inheritedInvariantCoverage"]
        profiles = inherited["profiles"]
        members, shapes, fields = (inherited[key] for key in ("members", "shapes", "fields"))
        self.assertEqual(len(profiles), 305)
        applications = {"urlSliceApplications": 0, "effectiveChoiceApplications": 0, "identifierSliceApplications": 0,
                        "componentApplications": 0}
        binding = report["requiredBindingCoverage"]
        binding_profiles = {tuple(profile["identity"]): profile for profile in binding["profiles"]}
        prior = {tuple(profile["identity"]): profile for profile in nested["profiles"]}
        snapshots = {tuple(row["identity"]): row for row in report["snapshots"]}
        self.assertEqual({tuple(profile["identity"]) for profile in profiles}, set(prior))
        for profile in profiles:
            identity = tuple(profile["identity"])
            row = snapshots[identity]
            selected_bindings = binding_profiles[identity]
            binding_ids = [binding["fields"][i]["ruleID"] for i in selected_bindings["fieldIndexes"]]
            unresolved_bindings = [item["ruleID"] for item in selected_bindings["unmapped"]]
            inapplicable_bindings = selected_bindings["inapplicable"]
            required = {i for i in row["snapshotRules"] if report["rules"][i]["kind"] == "binding"
                        and report["rules"][i]["value"]["strength"] == "required"}
            accounted = binding_ids + unresolved_bindings + inapplicable_bindings
            self.assertEqual(len(accounted), len(set(accounted)))
            self.assertEqual(set(accounted), required)
            mapped = set()
            for field_index in profile["fieldIndexes"]:
                field = fields[field_index]
                path_members = [members[i] for i in field["parents"] + [field["target"]]]
                self.assertTrue(all(member["arms"] for member in path_members))
                path = ".".join([row["type"]] + [
                    member["logical"] + ("[x]" if member["choice"] else "") for member in path_members
                ])
                expected_element = path
                if "identifierSliceBindingField" in field:
                    applications["identifierSliceApplications"] += len(field["checks"])
                    binding_index = field["identifierSliceBindingField"]
                    self.assertIn(binding_index, selected_bindings["fieldIndexes"])
                    descriptor = binding["fields"][binding_index]
                    role = descriptor["identifierSlice"]["name"]
                    root = row["type"] + ".identifier"
                    self.assertEqual(report["rules"][descriptor["ruleID"]]["element"], root + ":" + role + ".use")
                    self.assertTrue(path == root or path.startswith(root + "."))
                    expected_element = root + ":" + role + path[len(root):]
                if "effectiveChoice" in field:
                    applications["effectiveChoiceApplications"] += len(field["checks"])
                    if choice_element := field["effectiveChoice"].get("element"):
                        expected_element = choice_element + path[len("Observation.effective[x]"):]
                if "urlSlice" in field:
                    if "effectiveChoice" not in field:
                        applications["urlSliceApplications"] += len(field["checks"])
                    expected_element = field["urlSlice"]["element"]
                if occurrence := field.get("componentOccurrence"):
                    applications["componentApplications"] += len(field["checks"])
                    expected_element = occurrence["element"] + path[len("Observation.component"):]
                    partition = inherited["componentPartitions"][occurrence["partition"]]
                    pattern = partition["patterns"][occurrence["pattern"]]
                    self.assertTrue(any(report["rules"][i]["element"] == occurrence["element"] + ".code"
                                        and report["rules"][i]["kind"] == "patternCodeableConcept"
                                        and report["rules"][i]["value"] == {"coding": [pattern]}
                                        for i in row["snapshotRules"]))
                for check in field["checks"]:
                    identifier = check["ruleID"]
                    self.assertNotIn(identifier, mapped)
                    mapped.add(identifier)
                    rule = report["rules"][identifier]
                    source, expression, predicate = EXPRESSIONS[rule["value"]["key"]]
                    self.assertEqual(rule["element"], expected_element)
                    self.assertEqual(rule["path"], path)
                    self.assertEqual(rule["value"]["expression"], expression)
                    self.assertEqual(rule["value"]["severity"], "error")
                    self.assertEqual(check["predicate"], predicate)
                    self.assertIn(rule["value"]["source"], {generator.FHIR + source, generator.FHIR + source + "|4.0.1"})
            fixed_codes = profile.get("componentFixedCodes", [])
            if identity[1].endswith("/grove-mobile-blood-pressure"):
                self.assertEqual([check["ruleID"] for check in fixed_codes], [16452, 16549])
            else:
                self.assertEqual(fixed_codes, [])
            for check in fixed_codes:
                identifier = check["ruleID"]
                self.assertNotIn(identifier, mapped)
                mapped.add(identifier)
                self.assertIn(check["fieldIndex"], profile["fieldIndexes"])
                field = fields[check["fieldIndex"]]
                occurrence = field["componentOccurrence"]
                self.assertEqual([members[i]["logical"] for i in field["parents"]], ["component", "value"])
                self.assertEqual([arm["typeCode"] for arm in members[field["parents"][-1]]["arms"]], ["Quantity"])
                self.assertEqual([arm["typeCode"] for arm in members[field["target"]]["arms"]], ["code"])
                rule = report["rules"][identifier]
                self.assertEqual(rule["element"], occurrence["element"] + ".value[x].code")
                self.assertEqual(rule["path"], "Observation.component.value[x].code")
                self.assertEqual(rule["kind"], "fixedCode")
                self.assertEqual(rule["value"], check["value"])
                self.assertEqual(rule["value"], "mm[Hg]")
            residual = set(profile["unmappedRuleIDs"])
            self.assertEqual(mapped | residual, set(prior[identity]["unmappedRuleIDs"]))
            self.assertFalse(mapped & residual)
            for key in ("effectiveRuleCount", "unresolvedReferenceIDs", "requiredImposedProfiles", "unresolvedProfileReferenceIDs"):
                self.assertEqual(profile[key], prior[identity][key])
            self.assertFalse(profile["complete"])

        self.assertEqual(inherited["componentFixedCodeApplications"], 2)
        self.assertEqual(applications, {key: inherited[key] for key in applications})
        self.assertTrue(all(applications.values()))
        self.assertTrue(all(count >= 0 for count in inherited["excludedRuleCounts"].values()))

        voltage = {"system": "urn:iso:std:iso:11073:10101", "code": "131329"}
        [ecg_partition] = [partition for partition in inherited["componentPartitions"] if voltage in partition["patterns"]]

        def child(shape, logical):
            [member] = [members[i] for i in shapes[shape]["children"] if members[i]["logical"] == logical]
            return member

        [sampled] = [arm for arm in child(ecg_partition["shape"], "value")["arms"] if arm["typeCode"] == "SampledData"]
        [origin] = child(sampled["shape"], "origin")["arms"]
        self.assertEqual(origin["typeCode"], "Quantity")
        self.assertEqual(child(origin["shape"], "value")["arms"][0]["typeCode"], "decimal")

        [mobile] = [profile for profile in profiles if profile["identity"][1] == generator.MOBILE]
        mobile_fields = [fields[i] for i in mobile["fieldIndexes"]]
        [extension] = [field for field in mobile_fields if not field["parents"] and "urlSlice" not in field and members[field["target"]]["logical"] == "extension"]
        [arm] = members[extension["target"]]["arms"]
        [child] = [members[i] for i in shapes[arm["shape"]]["children"] if members[i]["logical"] == "extension"]
        self.assertTrue(child["repeating"])
        self.assertEqual([arm["typeCode"] for arm in child["arms"]], ["Extension"])
        [choice] = [field for field in mobile_fields if not field["parents"] and members[field["target"]]["logical"] == "value"]
        self.assertEqual([arm["name"] for arm in members[choice["target"]]["arms"]], ["valueQuantity"])
        self.assertIn("valueString", members[choice["target"]]["knownNames"])

    @unittest.skipUnless(os.getenv("GROVE_PROFILE_SOURCE_EVIDENCE") and os.getenv("GROVE_PROFILE_VALIDATOR_ASSETS"),
                         "exact offline package evidence is not configured")
    def test_inherited_invariants_refuse_semantic_drift_and_slice_ancestors(self):
        from generate_grove_fhir_inherited_invariants import generated_inherited_invariants

        source = generator.read_source(Path(os.environ["GROVE_PROFILE_SOURCE_EVIDENCE"]))
        assets = Path(os.environ["GROVE_PROFILE_VALIDATOR_ASSETS"])
        packages, archives, roots, closure = generator.verified_inputs(source, assets)
        index = generator.load_resources(packages, archives, closure, assets)
        report = generator.inventory(index, roots, packages, closure, generator.heart_rate_facts(index, roots, source.machine))
        direct = generator.structural_rule_coverage(index, report)
        nested = generator.nested_structural_rule_coverage(index, report, direct)
        inherited = generated_inherited_invariants(index, report, direct, nested)
        [mobile] = [p for p in inherited["profiles"] if p["identity"][1] == generator.MOBILE]
        checks = [check for i in mobile["fieldIndexes"] for check in inherited["fields"][i]["checks"]]
        [rule_id] = [check["ruleID"] for check in checks if report["rules"][check["ruleID"]]["element"] == "Observation.status"]
        for change in ({"expression": "true"}, {"source": "http://example.org/Other"}):
            rules = list(report["rules"])
            rules[rule_id] = deepcopy(rules[rule_id])
            rules[rule_id]["value"].update(change)
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, "inherited invariant provenance disagreement"):
                generated_inherited_invariants(index, {**report, "rules": rules}, direct, nested)
        [questionnaire] = [p for p in inherited["profiles"] if p["identity"][1].endswith("/grove-questionnaire")]
        resource = index.resources[(*questionnaire["identity"], "StructureDefinition")]
        item = generator.rows(resource)["Questionnaire.item"]
        item["slicing"] = {"discriminator": [{"type": "value", "path": "linkId"}], "rules": "open"}
        updated = generated_inherited_invariants(index, report, direct, nested)
        [profile] = [p for p in updated["profiles"] if p["identity"] == questionnaire["identity"]]
        for field_index in profile["fieldIndexes"]:
            field = updated["fields"][field_index]
            self.assertFalse(any(updated["members"][member]["logical"] == "item" for member in field["parents"]))

        self.assert_component_partition(index, report)
        self.assert_url_slices(index, inherited)
        self.assert_effective_choices(index, report)


    def assert_component_partition(self, index, report):
        from generate_grove_fhir_required_bindings import component_slice_selectors

        panel_url = generator.GROVE + "mobile/StructureDefinition/grove-mobile-blood-pressure"
        core_url = generator.FHIR + "bp"
        [panel] = [row for row in report["snapshots"] if row["identity"][1] == panel_url]
        [core] = [row for row in report["snapshots"] if row["identity"][1] == core_url]
        root = "Observation.component"
        systolic, diastolic = root + ":systolic", root + ":diastolic"
        elements = generator.rows(index.resources[(*panel["identity"], "StructureDefinition")])
        expected = {systolic: {"system": "http://loinc.org", "code": "8480-6"},
                    diastolic: {"system": "http://loinc.org", "code": "8462-4"}}
        self.assertEqual(component_slice_selectors(index, panel, elements), (False, expected))
        self.assertIsNone(component_slice_selectors(
            index, core, generator.rows(index.resources[(*core["identity"], "StructureDefinition")])
        ))

        altered = deepcopy(elements)
        altered[root]["slicing"]["rules"] = "closed"
        self.assertEqual(component_slice_selectors(index, panel, altered), (True, expected))
        for path, change in (
            (root, {"slicing": {**elements[root]["slicing"], "ordered": True}}),
            (root, {"isModifier": True}),
            (diastolic, {"max": "0"}),
            (diastolic, {"slicing": elements[root]["slicing"]}),
            (diastolic + ".code", {"patternCodeableConcept": {"coding": [{"system": "http://LOINC.org", "code": "8480-6"}]}}),
            (diastolic + ".code", {"patternCodeableConcept": {"coding": [expected[systolic], expected[diastolic]]}}),
            (diastolic + ".code", {"fixedCodeableConcept": {"coding": [expected[diastolic]]}}),
        ):
            with self.subTest(path=path, change=change):
                altered = deepcopy(elements)
                altered[path].update(change)
                self.assertIsNone(component_slice_selectors(index, panel, altered))

    def assert_url_slices(self, index, inherited):
        from generate_grove_fhir_inherited_invariants import extension_slice_selectors
        [mobile] = [p for p in inherited["profiles"] if p["identity"][1] == generator.MOBILE]
        resource = index.resources[(*mobile["identity"], "StructureDefinition")]
        elements = generator.rows(resource)
        aggregate = elements["Observation.extension"]
        selectors = extension_slice_selectors(index, mobile["identity"][0], aggregate, elements)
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
                    index, mobile["identity"][0], changed["Observation.extension"], changed), {})
        target = index.resources[(*writer["profile"], "StructureDefinition")]
        for location in ("Observation.extension", "Observation.extension:recordingMethod", "Observation.extension:gatewayDevice.url"):
            changed = deepcopy(elements)
            changed[location]["isModifier"] = True
            with self.subTest(modifierLocation=location):
                self.assertEqual(extension_slice_selectors(
                    index, mobile["identity"][0], changed["Observation.extension"], changed), {})
        target_root = generator.rows(target)["Extension"]
        saved_root = deepcopy(target_root)
        try:
            target_root["isModifier"] = True
            self.assertEqual(extension_slice_selectors(index, mobile["identity"][0], aggregate, elements), {})
        finally:
            target_root.clear()
            target_root.update(saved_root)
        url_element = generator.rows(target)["Extension.url"]
        original = deepcopy(url_element)
        try:
            url_element["patternUri"] = "https://example.org/conflict"
            self.assertEqual(extension_slice_selectors(index, mobile["identity"][0], aggregate, elements), {})
        finally:
            url_element.clear()
            url_element.update(original)
        original_base = target["baseDefinition"]
        try:
            target["baseDefinition"] = "http://hl7.org/fhir/StructureDefinition/Element"
            self.assertEqual(extension_slice_selectors(index, mobile["identity"][0], aggregate, elements), {})
        finally:
            target["baseDefinition"] = original_base

    def assert_effective_choices(self, index, report):
        from generate_grove_fhir_inherited_invariants import effective_choice_slices
        mobile = next(row for row in report["snapshots"] if row["identity"][1] == generator.MOBILE)
        narrowed = next(row for row in report["snapshots"] if row["identity"][1].endswith("/grove-mobile-step-count"))
        for row, expected in ((mobile, {"dateTime", "Period"}), (narrowed, {"Period"})):
            elements = generator.rows(index.resources[(*row["identity"], "StructureDefinition")])
            proof = effective_choice_slices(index, row["identity"][0], elements)
            self.assertIsNotNone(proof)
            self.assertEqual(set(proof[2].values()), expected)
        elements = generator.rows(index.resources[(*mobile["identity"], "StructureDefinition")])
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
                self.assertIsNone(effective_choice_slices(index, mobile["identity"][0], changed))
        changed = deepcopy(elements)
        changed["Observation.effective[x]"]["type"] = [{"code": "Period"}]
        changed["Observation.effective[x]:effectiveDateTime"]["min"] = 1
        self.assertIsNone(effective_choice_slices(index, mobile["identity"][0], changed))


if __name__ == "__main__":
    unittest.main()
