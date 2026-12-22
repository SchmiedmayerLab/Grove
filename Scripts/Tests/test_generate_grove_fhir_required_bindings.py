# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Mutation controls for the exact required-binding projection."""

import copy
import json
import os
import tarfile
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).parents[1]))
import generate_grove_fhir_profile_validation as base
import generate_grove_fhir_required_bindings as bindings

GUIDE = "example.guide#1"
OTHER = "example.other#1"
PROFILE = "https://example.org/Profile"
VALUE_SET = "https://example.org/ValueSet"
SYSTEM = "https://example.org/CodeSystem"


def package(*dependencies):
    return {"dependencies": list(dependencies), "sha256": "test"}


def definition(url, element, version="1", base_definition=None):
    resource = {"resourceType": "StructureDefinition", "url": url, "version": version, "type": "Observation",
                "kind": "resource", "abstract": False, "fhirVersion": "4.0.1", "snapshot": {"element": [element]}}
    if base_definition:
        resource["baseDefinition"] = base_definition
    return resource


def resources(kind="code", repeating=False, include=None, code_system=None, version="1"):
    wire = "*" if repeating else "1"
    core = {"id": "Observation.status", "path": "Observation.status", "min": 0, "max": wire,
            "type": [{"code": kind}], "base": {"path": "Observation.status", "min": 0, "max": wire}}
    element = {**copy.deepcopy(core), "max": "1", "binding": {"strength": "required", "valueSet": VALUE_SET + "|1"}}
    profile = definition(PROFILE, element, base_definition=base.FHIR + "Observation|4.0.1")
    vs = {"resourceType": "ValueSet", "url": VALUE_SET, "version": "1", "status": "draft",
          "compose": {"include": [include or {"system": SYSTEM}]}}
    cs = {"resourceType": "CodeSystem", "url": SYSTEM, "version": version, "status": "draft", "content": "complete",
          "caseSensitive": True, "concept": [{"code": "alpha", "concept": [{"code": "beta"}]}, {"code": "é"}]}
    if code_system:
        cs.update(code_system)
    return definition(base.FHIR + "Observation", core, "4.0.1"), profile, vs, cs


def projection(core, profile, value_set, system, extra=(), *, mutate_report=None, terminology_package=GUIDE):
    packages = {GUIDE: package(bindings.CORE, OTHER), bindings.CORE: package(), OTHER: package()}
    index = base.ResourceIndex(packages)
    for pkg, resource in ((bindings.CORE, core), (GUIDE, profile), (terminology_package, value_set), (terminology_package, system), *extra):
        index.add(pkg, resource)
    report = base.inventory(index, [GUIDE], packages, set(packages), {})
    if mutate_report:
        mutate_report(report)
    coverage = bindings.binding_coverage(index, report, {}, Path("unused"))
    selected = next(row for row in coverage["profiles"] if row["identity"][1] == PROFILE)
    return selected, coverage, report


class RequiredBindingGenerationTests(unittest.TestCase):
    def test_direct_wire_types_use_original_multiplicity_and_exact_shared_id(self):
        for kind, generated_kind in bindings.TYPES.items():
            with self.subTest(kind=kind):
                profile, coverage, inventory = projection(*resources(kind, repeating=True))
                [field_index] = profile["fieldIndexes"]
                field = coverage["fields"][field_index]
                self.assertEqual(field["kind"], generated_kind)
                self.assertTrue(field["repeating"])
                rule = inventory["rules"][field["ruleID"]]
                self.assertEqual((rule["element"], rule["kind"], rule["value"]["strength"]), ("Observation.status", "binding", "required"))
                table = coverage["tables"][field["table"]]
                self.assertEqual(table["codes"], ["alpha", "beta", "é"])
                self.assertEqual(table["versions"], ["1"])
                self.assertEqual(table["valueSet"]["identity"], [GUIDE, VALUE_SET, "1"])
                self.assertEqual(table["codeSystems"][0]["identity"], [GUIDE, SYSTEM, "1"])
                self.assertFalse(profile["complete"])
                self.assertFalse(coverage["nativeAdmissionQualified"])

    def test_explicit_subset_requires_exact_code_system_membership(self):
        core, profile, value_set, cs = resources("Coding", include={"system": SYSTEM, "version": "1", "concept": [{"code": "beta"}]})
        selected, coverage, _ = projection(core, profile, value_set, cs)
        self.assertEqual(coverage["tables"][0]["codes"], ["beta"])
        self.assertTrue(selected["fieldIndexes"])
        for bad in ("missing", "Beta", "e\u0301"):
            mutated = copy.deepcopy(value_set)
            mutated["compose"]["include"][0]["concept"][0]["code"] = bad
            row, _, _ = projection(core, profile, mutated, cs)
            self.assertEqual(row["unmapped"][0]["reason"], "unprovedExplicitConcept")

    def test_unversioned_visible_versions_must_agree_and_explicit_versions_are_exact(self):
        core, profile, value_set, cs = resources("CodeableConcept")
        another = {**copy.deepcopy(cs), "version": "2"}
        row, coverage, _ = projection(core, profile, value_set, cs, [(OTHER, another)], terminology_package=bindings.CORE)
        self.assertEqual(coverage["tables"][0]["versions"], ["1", "2"])
        self.assertTrue(coverage["tables"][0]["allowsImplicitVersion"])
        another["concept"].append({"code": "extra"})
        row, _, _ = projection(core, profile, value_set, cs, [(OTHER, another)], terminology_package=bindings.CORE)
        self.assertEqual(row["unmapped"][0]["reason"], "differentSystemVersionMembership")
        specified = copy.deepcopy(value_set)
        specified["compose"]["include"][0]["version"] = "1"
        row, coverage, _ = projection(core, profile, specified, cs, [(OTHER, another)], terminology_package=bindings.CORE)
        self.assertEqual(coverage["tables"][0]["versions"], ["1"])
        self.assertFalse(coverage["tables"][0]["allowsImplicitVersion"])
        specified["compose"]["include"][0]["version"] = "3"
        row, _, _ = projection(core, profile, specified, cs, [(OTHER, another)], terminology_package=bindings.CORE)
        self.assertFalse(row["fieldIndexes"])

    def test_conflicting_reachable_same_version_cannot_be_proved(self):
        core, profile, value_set, cs = resources()
        changed = copy.deepcopy(cs)
        changed["concept"].append({"code": "different"})
        row, _, _ = projection(core, profile, value_set, cs, [(OTHER, changed)])
        self.assertFalse(row["fieldIndexes"])
        self.assertEqual(row["unmapped"][0]["reason"], "unresolvedTerminologyDefinition")

    def test_excludes_other_compose_semantics_and_nonlocal_systems(self):
        core, profile, vs, cs = resources()
        for compose in (
            {"include": [{"system": SYSTEM, "filter": [{"property": "concept", "op": "is-a", "value": "alpha"}]}]},
            {"include": [{"valueSet": ["https://example.org/Other"]}]},
            {"include": [{"system": SYSTEM}, {"system": SYSTEM}]},
            {"include": [{"system": SYSTEM}], "exclude": [{"system": SYSTEM}]},
            {"include": [{"system": SYSTEM}], "inactive": False},
            {"include": [{"system": "http://unitsofmeasure.org"}]},
            {"include": [{"system": "http://snomed.info/sct"}]},
            {"include": [{"system": "http://loinc.org"}]},
        ):
            with self.subTest(compose=compose):
                row, _, _ = projection(core, profile, {**vs, "compose": compose}, cs)
                self.assertFalse(row["fieldIndexes"])
                self.assertTrue(row["unmapped"])

    def test_incomplete_case_insensitive_or_semantically_modified_systems_defer(self):
        core, profile, vs, cs = resources()
        mutations = (
            {"content": "fragment"}, {"caseSensitive": False}, {"version": ""},
            {"supplements": "https://example.org/Other"}, {"count": 12}, {"compositional": True}, {"versionNeeded": True},
            {"concept": [{"code": "alpha", "property": [{"code": "notSelectable", "valueBoolean": True}]}]},
            {"modifierExtension": [{"url": "https://example.org/unknown", "valueBoolean": True}]},
            {"extension": [{"url": "https://example.org/unknown", "valueBoolean": True}]},
        )
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                row, _, _ = projection(core, profile, vs, {**cs, **mutation})
                self.assertFalse(row["fieldIndexes"])
                self.assertTrue(row["unmapped"])
        altered = copy.deepcopy(cs)
        altered["concept"].append({"code": "alpha"})
        with self.assertRaisesRegex(ValueError, "duplicate code"):
            projection(core, profile, vs, altered)

    def test_not_a_direct_or_effective_binding_is_not_mapped(self):
        core, profile, vs, cs = resources("Coding")
        for mutation in ({"slicing": {"rules": "open"}}, {"sliceName": "slice"}, {"contentReference": "#Observation.status"},
                         {"id": "Observation.status:unknown"}, {"id": "Observation.value[x]", "path": "Observation.value[x]"},
                         {"base": {"path": "Observation.status", "max": "*"}}, {"type": [{"code": "Coding", "profile": [PROFILE]}]}):
            altered = copy.deepcopy(profile)
            altered["snapshot"]["element"][0].update(mutation)
            row, _, _ = projection(core, altered, vs, cs)
            self.assertFalse(row["fieldIndexes"])
            self.assertTrue(row["unmapped"])
        altered = copy.deepcopy(profile)
        altered["snapshot"]["element"][0]["max"] = "0"
        row, coverage, _ = projection(core, altered, vs, cs)
        self.assertEqual(len(row["inapplicable"]), 1)
        self.assertFalse(row["fieldIndexes"])
        self.assertEqual(coverage["counts"]["prohibitedApplications"], 1)

    def test_inventory_mismatch_is_a_generation_error(self):
        def mutate(report):
            [rule] = [rule for rule in report["rules"] if rule["kind"] == "binding"]
            rule["value"] = {**rule["value"], "valueSet": VALUE_SET + "|9"}
        with self.assertRaisesRegex(ValueError, "binding inventory disagreement"):
            projection(*resources(), mutate_report=mutate)

    def test_hydrated_existing_body_cannot_change_under_an_old_fingerprint(self):
        _, _, _, system = resources()
        index = base.ResourceIndex({GUIDE: package()})
        index.add(GUIDE, system)
        key = (GUIDE, SYSTEM, "1", "CodeSystem")
        index.resources[key]["concept"][0]["code"] = "changed"
        with self.assertRaisesRegex(ValueError, "disagrees with verified inventory"):
            bindings.hydrate(index, {}, Path("unused"), [key])

    def test_extensible_binding_is_not_a_required_obligation(self):
        core, profile, vs, cs = resources("CodeableConcept")
        profile["snapshot"]["element"][0]["binding"]["strength"] = "extensible"
        row, coverage, _ = projection(core, profile, vs, cs)
        self.assertFalse(row["fieldIndexes"])
        self.assertFalse(row["unmapped"])
        self.assertEqual(coverage["counts"]["requiredApplications"], 0)

    def test_reachable_supplement_blocks_uninterpreted_membership(self):
        core, profile, value_set, system = resources()
        supplement = {**copy.deepcopy(system), "url": "https://example.org/Supplement", "content": "supplement",
                      "supplements": SYSTEM + "|1"}
        row, _, _ = projection(core, profile, value_set, system, [(OTHER, supplement)])
        self.assertEqual(row["unmapped"][0]["reason"], "reachableCodeSystemSupplement")

    def test_identifier_slice_proves_core_shape_and_all_sibling_patterns(self):
        identifier_use = "http://hl7.org/fhir/ValueSet/identifier-use|4.0.1"
        root = "Observation.identifier"

        def member(identifier, path, datatype, base_path, *, maximum="1", minimum=0, **extra):
            return {"id": identifier, "path": path, "type": [{"code": datatype}], "min": minimum,
                    "max": maximum, "base": {"path": base_path, "min": 0, "max": "*" if datatype == "Identifier" else "1"}, **extra}

        core_parent = member(root, root, "Identifier", root, maximum="*")
        root_element = {**core_parent, "slicing": {"rules": "open", "discriminator": [{"type": "pattern", "path": "type"}]}}
        core_use = member("Identifier.use", "Identifier.use", "code", "Identifier.use",
                          binding={"strength": "required", "valueSet": identifier_use})
        core_type = member("Identifier.type", "Identifier.type", "CodeableConcept", "Identifier.type")
        core_observation = definition(base.FHIR + "Observation", core_parent, "4.0.1")
        core_identifier = definition(base.FHIR + "Identifier", core_use, "4.0.1")
        core_identifier.update(type="Identifier", kind="complex-type")
        core_identifier["snapshot"]["element"].append(core_type)
        aggregate_use = member(root + ".use", root + ".use", "code", "Identifier.use", binding=core_use["binding"])
        data = [root_element, aggregate_use]
        for name, code in (("sourceRecord", "source-record"), ("sourceOutput", "source-output")):
            slice_id = root + ":" + name
            data += [member(slice_id, root, "Identifier", root, sliceName=name),
                     member(slice_id + ".type", root + ".type", "CodeableConcept", "Identifier.type", minimum=1,
                            patternCodeableConcept={"coding": [{"system": SYSTEM, "code": code}]}),
                     member(slice_id + ".use", root + ".use", "code", "Identifier.use", binding=core_use["binding"])]
        profile = definition(PROFILE, root_element)
        profile["snapshot"]["element"] = data
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core_observation)
        index.add(bindings.CORE, core_identifier)
        index.add(GUIDE, profile)
        row = {"identity": [GUIDE, PROFILE, "1"], "kind": "resource", "type": "Observation"}
        use = root + ":sourceRecord.use"

        def prove(elements):
            return bindings.identifier_slice_occurrence(index, row, elements, elements[use])

        elements = base.rows(profile)
        self.assertEqual(prove(elements), ("use", "code", False, {"name": "sourceRecord", "system": SYSTEM, "code": "source-record"}))
        def prove_aggregate(edited):
            return bindings.identifier_aggregate_occurrence(index, row, edited, edited[root + ".use"])

        self.assertEqual(prove_aggregate(elements), ("use", "code", False))
        for changed in (
            {"binding": {"strength": "required", "valueSet": VALUE_SET}},
            {"max": "0"},
            {"base": {"path": "Identifier.use", "max": "*"}},
        ):
            edited = copy.deepcopy(elements)
            edited[root + ":sourceOutput.use"].update(changed)
            with self.assertRaises(bindings.Unproved):
                prove_aggregate(edited)
        edited = copy.deepcopy(elements)
        del edited[root + ":sourceOutput.use"]
        with self.assertRaises(bindings.Unproved):
            prove_aggregate(edited)
        siblings = root + ":sourceOutput.type"
        mutations = (
            (root, {"slicing": {"rules": "open", "discriminator": [{"type": "value", "path": "system"}]}}),
            (root, {"slicing": {**root_element["slicing"], "ordered": True}}),
            (siblings, {"patternCodeableConcept": {"coding": [{"system": SYSTEM, "code": "source-record"}]}}),
            (siblings, {"patternCodeableConcept": {"coding": [{"system": SYSTEM, "code": "source-output", "version": "1"}]}}),
            (siblings, {"patternCodeableConcept": {"coding": [{"system": SYSTEM, "code": "source-output"}], "text": "other"}}),
            (siblings, {"min": 0}),
            (root + ":sourceOutput", {"slicing": {"rules": "open"}}),
            (use, {"base": {"path": "Identifier.use", "max": "*"}}),
            (use, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
        )
        for target, mutation in mutations:
            with self.subTest(target=target, mutation=mutation):
                edited = copy.deepcopy(elements)
                edited[target].update(mutation)
                with self.assertRaises(bindings.Unproved):
                    prove(edited)
        missing = copy.deepcopy(elements)
        del missing[siblings]
        with self.assertRaises(bindings.Unproved):
            prove(missing)

    def test_plan_action_code_requires_exact_resolved_recursive_edge(self):
        root = "PlanDefinition.action"
        recursive = root + ".action"
        canonical = base.FHIR + "PlanDefinition"
        core_identity = [bindings.CORE, canonical, "4.0.1"]
        binding = {"strength": "required", "valueSet": "http://hl7.org/fhir/ValueSet/action-relationship-type|4.0.1"}
        def member(identifier, kind, maximum, minimum=0):
            return {"id": identifier, "path": identifier, "type": [{"code": kind}], "min": minimum, "max": maximum,
                    "base": {"path": identifier, "min": minimum, "max": maximum}}
        parent = member(root, "BackboneElement", "*")
        child = member(root + ".relatedAction", "BackboneElement", "*")
        path = child["id"] + ".relationship"
        leaf = {**member(path, "code", "1", 1), "binding": binding}
        edge = member(recursive, "BackboneElement", "*")
        edge.pop("type")
        edge["contentReference"] = "#" + root
        core = definition(canonical, parent, "4.0.1")
        core.update(type="PlanDefinition")
        core["snapshot"]["element"] += [child, leaf, edge]
        profile = definition(PROFILE, {**parent, "min": 1})
        profile.update(type="PlanDefinition")
        profile["snapshot"]["element"] += [child, leaf, {**edge, "contentReference": canonical + "#" + root}]
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        for owner, resource in ((bindings.CORE, core), (GUIDE, profile)):
            index.add(owner, resource)
        row = {"identity": [GUIDE, PROFILE, "1"], "kind": "resource", "type": "PlanDefinition", "prohibitedElements": [], "references": [0]}
        reference = {"relation": "contentReference", "element": recursive, "canonical": canonical + "#" + root,
                     "targetElement": root, "resolution": "resolved", "candidates": [core_identity], "definitionConflicts": [],
                     "resourceType": "StructureDefinition", "applicability": "conditional"}
        fields = base.rows(profile)
        def prove(edited, references=None, snapshot=row):
            return bindings.plan_action_code_occurrence(index, snapshot, edited, edited[path], references or [reference])
        self.assertEqual(prove(fields), ("relationship", "code", False, "relatedAction"))
        local = {**reference, "canonical": "#" + root}
        core_row = {**row, "identity": core_identity}
        self.assertEqual(prove(base.rows(core), [local], core_row), ("relationship", "code", False, "relatedAction"))
        for target, change in (
            (recursive, {"contentReference": "#wrong"}), (recursive, {"max": "0"}),
            (recursive, {"type": [{"code": "BackboneElement"}]}),
            (recursive, {"modifierExtension": [{"url": "urn:other"}]}),
            (root, {"slicing": {"rules": "open"}}), (child["id"], {"max": "1"}),
            (path, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
            (path, {"contentReference": "#other"}), (path, {"min": 0}),
            (path, {"extension": [{"url": "urn:other"}]}),
        ):
            changed = copy.deepcopy(fields)
            changed[target].update(change)
            with self.subTest(target=target, change=change), self.assertRaises(bindings.Unproved):
                prove(changed)
        for extra in (recursive + ".relatedAction", root + ":extra", path + ":extra"):
            with self.assertRaises(bindings.Unproved):
                prove({**fields, extra: {"id": extra}})
        for change in ({"targetElement": "PlanDefinition"}, {"resolution": "unresolved"}, {"resourceType": "Questionnaire"},
                       {"applicability": "unknown"},
                       {"candidates": [core_identity, [GUIDE, PROFILE, "1"]]}, {"definitionConflicts": ["different"]}):
            with self.subTest(reference=change), self.assertRaises(bindings.Unproved):
                prove(fields, [{**reference, **change}])
        with self.assertRaises(bindings.Unproved):
            prove(fields, snapshot={**row, "prohibitedElements": [recursive]})
        with self.assertRaises(bindings.Unproved):
            bindings.plan_action_code_occurrence(index, row, fields, {"id": recursive + ".priority"}, [reference])

    def test_document_relationship_requires_exact_inline_backbone_and_required_code(self):
        root = "DocumentReference.relatesTo"
        path = root + ".code"
        binding = {"strength": "required", "valueSet": "http://hl7.org/fhir/ValueSet/document-relationship-type|4.0.1"}
        parent = {"id": root, "path": root, "type": [{"code": "BackboneElement"}], "min": 0, "max": "*",
                  "base": {"path": root, "min": 0, "max": "*"}}
        leaf = {"id": path, "path": path, "type": [{"code": "code"}], "min": 1, "max": "1",
                "base": {"path": path, "min": 1, "max": "1"}, "binding": binding}
        core = definition(base.FHIR + "DocumentReference", parent, "4.0.1")
        core.update(type="DocumentReference")
        core["snapshot"]["element"] += [leaf]
        profile = definition(PROFILE, {**parent, "min": 1, "max": "1"})
        profile.update(type="DocumentReference")
        profile["snapshot"]["element"] += [leaf]
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core)
        index.add(GUIDE, profile)
        row = {"identity": [GUIDE, PROFILE, "1"], "kind": "resource", "type": "DocumentReference", "prohibitedElements": []}
        fields = base.rows(profile)
        def prove(edited, snapshot=row):
            return bindings.document_relationship_occurrence(index, snapshot, edited, edited[path])
        self.assertEqual(prove(fields), ("code", "code", False))
        for target, edit in (
            (root, {"max": "0"}), (root, {"contentReference": "#recursive"}),
            (root, {"slicing": {"rules": "open"}}), (root, {"extension": [{"url": "urn:unknown"}]}),
            (root, {"type": [{"code": "Reference"}]}), (root, {"isModifier": True}),
            (path, {"contentReference": "#recursive"}), (path, {"representation": ["xmlAttr"]}),
            (path, {"min": 0}), (path, {"max": "*"}),
            (path, {"modifierExtension": [{"url": "urn:unknown"}]}),
            (path, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
            (path, {"base": {"path": path, "min": 0, "max": "*"}}),
        ):
            changed = copy.deepcopy(fields)
            changed[target].update(edit)
            with self.subTest(target=target, edit=edit), self.assertRaises(bindings.Unproved):
                prove(changed)
        for sliced in (root + ":other", path + ":other", path + ".extension"):
            changed = {**fields, sliced: {"id": sliced}}
            with self.assertRaises(bindings.Unproved):
                prove(changed)
        with self.assertRaises(bindings.Unproved):
            prove(fields, {**row, "prohibitedElements": [root]})
        for unrelated in ("Questionnaire.item.item.type", "Task.identifier.use", "PlanDefinition.action.priority"):
            with self.subTest(path=unrelated), self.assertRaises(bindings.Unproved):
                bindings.document_relationship_occurrence(index, row, fields, {"id": unrelated, "path": unrelated})

    def test_component_data_absent_reason_requires_unsliced_r4_wire_chain(self):
        root = "Observation.component"
        path = root + ".dataAbsentReason"
        use = {"strength": "required", "valueSet": "http://hl7.org/fhir/ValueSet/data-absent-reason"}
        parent = {"id": root, "path": root, "type": [{"code": "BackboneElement"}], "min": 0, "max": "*",
                  "base": {"path": root, "min": 0, "max": "*"}}
        leaf = {"id": path, "path": path, "type": [{"code": "CodeableConcept"}], "min": 0, "max": "1",
                "base": {"path": path, "min": 0, "max": "1"}, "binding": use}
        core = definition(base.FHIR + "Observation", parent, "4.0.1")
        core["snapshot"]["element"].append(leaf)
        profile = definition(PROFILE, copy.deepcopy(parent))
        profile["snapshot"]["element"].append(copy.deepcopy(leaf))
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core)
        index.add(GUIDE, profile)
        row = {"identity": [GUIDE, PROFILE, "1"], "kind": "resource", "type": "Observation"}
        elements = base.rows(profile)

        def prove(edited):
            return bindings.component_data_absent_occurrence(index, row, edited, edited[path])

        self.assertEqual(prove(elements), ("dataAbsentReason", "concept", False))
        mutations = (
            (root, {"slicing": {"rules": "open", "discriminator": [{"type": "pattern", "path": "code"}]}}),
            (root, {"max": "0"}),
            (root, {"contentReference": "#other"}),
            (root, {"modifierExtension": [{"url": "urn:test"}]}),
            (root, {"base": {"path": root, "max": "1"}}),
            (path, {"slicing": {"rules": "open"}}),
            (path, {"type": [{"code": "Coding"}]}),
            (path, {"type": [{"code": "CodeableConcept", "profile": [PROFILE]}]}),
            (path, {"base": {"path": path, "max": "*"}}),
            (path, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
        )
        for target, mutation in mutations:
            with self.subTest(target=target, mutation=mutation):
                edited = copy.deepcopy(elements)
                edited[target].update(mutation)
                with self.assertRaises(bindings.Unproved):
                    prove(edited)
        for member in (root, path):
            edited = copy.deepcopy(elements)
            sliced_id = member + ":extra"
            edited[sliced_id] = {**edited[member], "id": sliced_id, "sliceName": "extra"}
            with self.assertRaises(bindings.Unproved):
                prove(edited)

    def test_sliced_component_absence_proves_all_named_slice_bindings_and_prohibitions(self):
        root = "Observation.component"
        path = root + ".dataAbsentReason"
        binding = {"strength": "required", "valueSet": "http://hl7.org/fhir/ValueSet/data-absent-reason"}
        parent = {"id": root, "path": root, "type": [{"code": "BackboneElement"}], "min": 0, "max": "*",
                  "base": {"path": root, "min": 0, "max": "*"}}
        leaf = {"id": path, "path": path, "type": [{"code": "CodeableConcept"}], "min": 0, "max": "1",
                "base": {"path": path, "min": 0, "max": "1"}, "binding": binding}
        code = {**leaf, "id": root + ".code", "path": root + ".code", "min": 1,
                "base": {"path": root + ".code", "min": 1, "max": "1"}}
        del code["binding"]
        core = definition(base.FHIR + "Observation", parent, "4.0.1")
        core["snapshot"]["element"] += [leaf, code]
        sliced = {**parent, "slicing": {"rules": "open", "discriminator": [{"type": "pattern", "path": "code"}]}}
        profile = definition(PROFILE, sliced)
        profile["snapshot"]["element"] += [leaf]
        for name, maximum in (("allowed", "1"), ("prohibited", "0")):
            identifier = root + ":" + name
            profile["snapshot"]["element"] += [
                {**parent, "id": identifier, "sliceName": name, "max": "1"},
                {**code, "id": identifier + ".code", "patternCodeableConcept": {"coding": [{"system": SYSTEM, "code": name}]}},
                {**leaf, "id": identifier + ".dataAbsentReason", "max": maximum},
            ]
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core)
        index.add(GUIDE, profile)
        allowed = root + ":allowed.dataAbsentReason"
        forbidden = root + ":prohibited.dataAbsentReason"
        row = {"identity": [GUIDE, PROFILE, "1"], "kind": "resource", "type": "Observation", "prohibitedElements": [forbidden]}
        fields = base.rows(profile)
        def prove(edited, snapshot=row):
            return bindings.sliced_component_absence_occurrence(index, snapshot, edited, edited[path])
        self.assertEqual(prove(fields), {"open": True, "patterns": [
            {"system": SYSTEM, "code": "allowed", "prohibited": False},
            {"system": SYSTEM, "code": "prohibited", "prohibited": True},
        ]})
        closed = copy.deepcopy(fields)
        closed[root]["slicing"]["rules"] = "closed"
        self.assertFalse(prove(closed)["open"])
        for target, update in (
            (root, {"slicing": {**sliced["slicing"], "ordered": True}}),
            (root + ":prohibited.code", {"patternCodeableConcept": fields[root + ":allowed.code"]["patternCodeableConcept"]}),
            (root + ":allowed", {"max": "0"}),
            (allowed, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
            (allowed, {"type": [{"code": "Coding"}]}),
            (allowed, {"base": {"path": path, "min": 0, "max": "*"}}),
            (allowed, {"contentReference": "#other"}),
            (forbidden, {"max": "1"}),
            (allowed, {"max": "0"}),
        ):
            edited = copy.deepcopy(fields)
            edited[target].update(update)
            with self.subTest(target=target, update=update), self.assertRaises(bindings.Unproved):
                prove(edited)
        missing = copy.deepcopy(fields)
        del missing[forbidden]
        with self.assertRaises(bindings.Unproved):
            prove(missing)
        with self.assertRaises(bindings.Unproved):
            prove(fields, {**row, "prohibitedElements": []})

    def test_motion_context_proves_complete_component_partition_and_choice(self):
        parent_id = "Observation.component"
        selected = parent_id + ":heartRateMotionContext"
        value_path = parent_id + ".value[x]"
        value_id = selected + ".value[x]"
        metadata = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key"
        motion = "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-heart-rate-motion-context"

        def member(identifier, path, types, *, minimum=0, maximum="1", wire="1", **extra):
            return {"id": identifier, "path": path, "type": [{"code": code} for code in types],
                    "min": minimum, "max": maximum, "base": {"path": path, "min": 0, "max": wire}, **extra}

        parent = member(parent_id, parent_id, ["BackboneElement"], maximum="*", wire="*")
        code = member(parent_id + ".code", parent_id + ".code", ["CodeableConcept"], minimum=1)
        value = member(value_path, value_path, ["Quantity", "CodeableConcept", "string"])
        core = definition(base.FHIR + "Observation", parent, "4.0.1")
        core["snapshot"]["element"] += [code, value]
        root = {**parent, "slicing": {"rules": "open", "discriminator": [{"type": "pattern", "path": "code"}]}}
        elements = [root]
        for role, system, literal in (("heartRateMotionContext", metadata, "HKMetadataKeyHeartRateMotionContext"),
                                      ("other", SYSTEM, "other")):
            slice_id = parent_id + ":" + role
            elements += [member(slice_id, parent_id, ["BackboneElement"], wire="*", sliceName=role),
                         member(slice_id + ".code", parent_id + ".code", ["CodeableConcept"], minimum=1,
                                patternCodeableConcept={"coding": [{"system": system, "code": literal}]})]
        elements.append(member(value_id, value_path, ["CodeableConcept"], minimum=1,
                               binding={"strength": "required", "valueSet": motion}))
        profile = definition(PROFILE, root)
        profile["snapshot"]["element"] = elements
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core)
        index.add(GUIDE, profile)
        row = {"identity": [GUIDE, PROFILE, "1"], "kind": "resource", "type": "Observation"}
        fields = base.rows(profile)
        name, kind, repeat, selector = bindings.motion_context_occurrence(index, row, fields, fields[value_id])
        self.assertEqual((name, kind, repeat), ("valueCodeableConcept", "concept", False))
        self.assertEqual(selector["knownChoiceNames"], ["_valueCodeableConcept", "_valueQuantity", "_valueString",
                                                         "valueCodeableConcept", "valueQuantity", "valueString"])
        self.assertEqual(selector["code"], "HKMetadataKeyHeartRateMotionContext")
        other_code = parent_id + ":other.code"
        mutations = (
            (parent_id, {"slicing": {"rules": "open", "discriminator": [{"type": "value", "path": "code"}]}}),
            (parent_id, {"slicing": {**root["slicing"], "ordered": True}}),
            (parent_id + ":other", {"slicing": {"rules": "open"}}),
            (other_code, {"patternCodeableConcept": {"coding": [{"system": metadata, "code": "HKMetadataKeyHeartRateMotionContext"}]}}),
            (other_code, {"patternCodeableConcept": {"coding": [{"system": SYSTEM, "code": "other", "version": "1"}]}}),
            (other_code, {"min": 0}),
            (value_id, {"type": [{"code": "CodeableConcept"}, {"code": "Quantity"}]}),
            (value_id, {"base": {"path": value_path, "max": "*"}}),
            (value_id, {"contentReference": "#somewhere"}),
        )
        for target, mutation in mutations:
            with self.subTest(target=target, mutation=mutation):
                edited = copy.deepcopy(fields)
                edited[target].update(mutation)
                with self.assertRaises(bindings.Unproved):
                    bindings.motion_context_occurrence(index, row, edited, edited[value_id])
        missing = copy.deepcopy(fields)
        del missing[other_code]
        with self.assertRaises(bindings.Unproved):
            bindings.motion_context_occurrence(index, row, missing, missing[value_id])

    def test_root_value_binds_only_proved_singleton_unsliced_choice(self):
        path = "Observation.value[x]"
        original = {"id": path, "path": path, "min": 0, "max": "1",
                    "type": [{"code": "CodeableConcept"}, {"code": "Quantity"}, {"code": "string"}],
                    "base": {"path": path, "min": 0, "max": "1"}}
        core = definition(base.FHIR + "Observation", original, "4.0.1")
        leaf = {**copy.deepcopy(original), "type": [{"code": "CodeableConcept"}],
                "binding": {"strength": "required", "valueSet": VALUE_SET}}
        profile = definition(PROFILE, leaf)
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core)
        index.add(GUIDE, profile)
        snapshot = {"identity": [GUIDE, PROFILE, "1"], "kind": "resource", "type": "Observation"}
        elements = base.rows(profile)
        expected = ["_valueCodeableConcept", "_valueQuantity", "_valueString", "valueCodeableConcept", "valueQuantity", "valueString"]
        self.assertEqual(bindings.root_value_choice_occurrence(index, snapshot, elements, leaf),
                         ("valueCodeableConcept", "concept", False, expected))
        for mutation in (
            {"slicing": {"rules": "open"}}, {"sliceName": "concept"}, {"contentReference": "#other"},
            {"modifierExtension": [{"url": "urn:other"}]}, {"type": original["type"]},
            {"type": [{"code": "Quantity"}]}, {"type": [{"code": "CodeableConcept", "profile": [PROFILE]}]},
            {"base": {"path": path, "max": "*"}}, {"max": "0"}, {"base": {"path": "Other.value[x]", "max": "1"}},
        ):
            with self.subTest(mutation=mutation):
                changed = {**leaf, **mutation}
                with self.assertRaises(bindings.Unproved):
                    bindings.root_value_choice_occurrence(index, snapshot, {path: changed}, changed)
        with self.assertRaises(bindings.Unproved):
            bindings.root_value_choice_occurrence(index, snapshot, {path: leaf, path + ":other": {"id": path + ":other"}}, leaf)

    def test_quantity_comparator_proves_exact_closed_or_unsliced_quantity_choice(self):
        path = "Observation.value[x]"
        choice = {"id": path, "path": path, "min": 0, "max": "1",
                  "type": [{"code": "Quantity"}, {"code": "CodeableConcept"}],
                  "base": {"path": path, "min": 0, "max": "1"}}
        binding = {"strength": "required", "valueSet": "http://hl7.org/fhir/ValueSet/quantity-comparator|4.0.1"}
        comparator = {"id": "Quantity.comparator", "path": "Quantity.comparator", "min": 0, "max": "1",
                      "type": [{"code": "code"}], "base": {"path": "Quantity.comparator", "min": 0, "max": "1"}, "binding": binding}
        core = definition(base.FHIR + "Observation", choice, "4.0.1")
        quantity = definition(base.FHIR + "Quantity", comparator, "4.0.1")
        quantity.update(type="Quantity", kind="complex-type")
        root = {**choice, "type": [{"code": "Quantity"}],
                "slicing": {"rules": "closed", "discriminator": [{"type": "type", "path": "$this"}]}}
        slice_id = path + ":valueQuantity"
        leaf_id = slice_id + ".comparator"
        sibling = {**choice, "id": slice_id, "type": [{"code": "Quantity"}], "sliceName": "valueQuantity"}
        leaf = {**comparator, "id": leaf_id, "path": path + ".comparator"}
        profile = definition(PROFILE, root)
        profile["snapshot"]["element"] += [sibling, leaf]
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        for resource in (core, quantity):
            index.add(bindings.CORE, resource)
        index.add(GUIDE, profile)
        row = {"identity": [GUIDE, PROFILE, "1"], "type": "Observation", "kind": "resource"}
        fields = base.rows(profile)
        result = bindings.quantity_comparator_occurrence(index, row, fields, leaf)
        self.assertEqual(result, ("comparator", "code", False, ["_valueCodeableConcept", "_valueQuantity", "valueCodeableConcept", "valueQuantity"]))
        unsliced = {path: {**choice, "type": [{"code": "Quantity"}]}, path + ".comparator": {**leaf, "id": path + ".comparator"}}
        self.assertEqual(bindings.quantity_comparator_occurrence(index, row, unsliced, unsliced[path + ".comparator"]), result)
        for target, mutation in (
            (path, {"slicing": {"rules": "open", "discriminator": [{"type": "type", "path": "$this"}]}}),
            (path, {"slicing": {**root["slicing"], "ordered": True}}),
            (slice_id, {"type": [{"code": "CodeableConcept"}]}),
            (leaf_id, {"base": {"path": "Quantity.comparator", "max": "*"}}),
            (leaf_id, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
        ):
            edited = copy.deepcopy(fields)
            edited[target].update(mutation)
            with self.subTest(target=target, mutation=mutation), self.assertRaises(bindings.Unproved):
                bindings.quantity_comparator_occurrence(index, row, edited, edited[leaf_id])
        edited = {**fields, path + ":other": {**sibling, "id": path + ":other"}}
        with self.assertRaises(bindings.Unproved):
            bindings.quantity_comparator_occurrence(index, row, edited, leaf)

    def test_provider_extension_reuses_exact_url_profile_and_binding(self):
        url = "https://grovealliance.org/fhir/providers/StructureDefinition/provider"
        binding = {"strength": "required", "valueSet": "https://grovealliance.org/fhir/providers/ValueSet/provider"}
        extension_url = {"id": "Extension.url", "path": "Extension.url", "min": 1, "max": "1",
                         "type": [{"code": "uri"}], "base": {"path": "Extension.url", "min": 1, "max": "1"}}
        extension_value = {"id": "Extension.value[x]", "path": "Extension.value[x]", "min": 0, "max": "1",
                           "type": [{"code": "code"}, {"code": "string"}], "base": {"path": "Extension.value[x]", "min": 0, "max": "1"}}
        core = definition(base.FHIR + "Extension", {"id": "Extension", "path": "Extension"}, "4.0.1")
        core.update(type="Extension", kind="complex-type")
        core["snapshot"]["element"] += [extension_url, extension_value]
        extension = definition(url, {"id": "Extension", "path": "Extension"}, base_definition=base.FHIR + "Extension|4.0.1")
        extension.update(type="Extension", kind="complex-type", derivation="constraint")
        extension["snapshot"]["element"] += [{**extension_url, "fixedUri": url},
                                               {**extension_value, "type": [{"code": "code"}], "binding": binding}]
        root = "Observation.extension"
        aggregate = {"id": root, "path": root, "max": "*", "type": [{"code": "Extension"}],
                     "base": {"path": "DomainResource.extension", "min": 0, "max": "*"},
                     "slicing": {"rules": "open", "discriminator": [{"type": "value", "path": "url"}]}}
        parent = root + ":provider"
        leaf_id = parent + ".value[x]"
        sibling = {**aggregate, "id": parent, "sliceName": "provider", "max": "1", "type": [{"code": "Extension", "profile": [url]}]}
        del sibling["slicing"]
        leaf = {**extension_value, "id": leaf_id, "path": root + ".value[x]", "type": [{"code": "code"}], "binding": binding}
        profile = definition(PROFILE, aggregate)
        profile["snapshot"]["element"] += [sibling, leaf]
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core)
        index.add(GUIDE, extension)
        index.add(GUIDE, profile)
        row = {"identity": [GUIDE, PROFILE, "1"], "type": "Observation", "kind": "resource"}
        fields = base.rows(profile)
        self.assertEqual(bindings.provider_extension_occurrence(index, row, fields, leaf),
                         ("valueCode", "code", False, {"url": url, "knownNames": ["_valueCode", "_valueString", "valueCode", "valueString"]}))
        for target, mutation in (
            (root, {"slicing": {"rules": "open", "discriminator": [{"type": "pattern", "path": "url"}]}}),
            (parent, {"type": [{"code": "Extension", "profile": ["https://example.org/unknown"]}]}),
            (leaf_id, {"type": [{"code": "string"}]}),
            (leaf_id, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
        ):
            edited = copy.deepcopy(fields)
            edited[target].update(mutation)
            with self.subTest(target=target, mutation=mutation), self.assertRaises(bindings.Unproved):
                bindings.provider_extension_occurrence(index, row, edited, edited[leaf_id])

    @unittest.skipUnless(os.getenv("GROVE_PROFILE_VALIDATOR_ASSETS"), "exact offline package evidence is not configured")
    def test_healthkit_documentation_exception_requires_exact_verified_body(self):
        archive = Path(os.environ["GROVE_PROFILE_VALIDATOR_ASSETS"]) / "packages" / "org.grovealliance.fhir.healthkit-0.10.0.tgz"
        with tarfile.open(archive) as package_file:
            system = json.load(package_file.extractfile("package/CodeSystem-healthkit-source-type.json"))
        canonical = bindings.HEALTHKIT_DOCUMENTATION_SYSTEM
        body = {key: value for key, value in system.items() if key != "date"}
        self.assertEqual(base.resource_fingerprints(body)[0], bindings.HEALTHKIT_DOCUMENTATION_FINGERPRINT)
        codes = bindings.closed_codes(system, canonical)
        self.assertEqual(len(codes), 221)
        self.assertIn("HKQuantityTypeIdentifierHeartRate", codes)
        self.assertEqual(bindings.closed_codes({**system, "date": "2026-12-20"}, canonical), codes)
        for changed in (
            {**system, "description": "Different definition"},
            {**system, "property": [{**system["property"][0], "uri": "urn:other"}]},
            {**system, "caseSensitive": False},
            {**system, "concept": [{**system["concept"][0], "code": "changed"}, *system["concept"][1:]]},
        ):
            with self.subTest(changed=changed.keys()), self.assertRaises(bindings.Unproved):
                bindings.closed_codes(changed, canonical)
        with self.assertRaises(bindings.Unproved):
            bindings.closed_codes(system, SYSTEM)

    def test_source_type_extension_requires_own_fixed_url_and_singleton_required_code(self):
        url = next(iter(bindings.SOURCE_TYPE_BINDINGS))
        binding = {"strength": "required", "valueSet": bindings.SOURCE_TYPE_BINDINGS[url]}
        root = {"id": "Extension", "path": "Extension"}
        uri = {"id": "Extension.url", "path": "Extension.url", "min": 1, "max": "1",
               "type": [{"code": "uri"}], "base": {"path": "Extension.url", "min": 1, "max": "1"}}
        path = "Extension.value[x]"
        value = {"id": path, "path": path, "min": 0, "max": "1",
                 "type": [{"code": "code"}, {"code": "string"}], "base": {"path": path, "min": 0, "max": "1"}}
        core = definition(base.FHIR + "Extension", root, "4.0.1")
        core.update(type="Extension", kind="complex-type")
        core["snapshot"]["element"] += [uri, value]
        extension = definition(url, root, base_definition=base.FHIR + "Extension|4.0.1")
        extension.update(type="Extension", kind="complex-type", derivation="constraint")
        extension["snapshot"]["element"] += [{**uri, "fixedUri": url}, {**value, "min": 1, "type": [{"code": "code"}], "binding": binding}]
        index = base.ResourceIndex({GUIDE: package(bindings.CORE), bindings.CORE: package()})
        index.add(bindings.CORE, core)
        index.add(GUIDE, extension)
        row = {"identity": [GUIDE, url, "1"], "type": "Extension", "kind": "complex-type"}
        fields = base.rows(extension)
        self.assertEqual(bindings.source_type_extension_occurrence(index, row, fields, fields[path]),
                         ("valueCode", "code", False, ["_valueCode", "_valueString", "valueCode", "valueString"]))
        for target, mutation in (
            ("Extension.url", {"fixedUri": "urn:wrong"}),
            (path, {"min": 0}), (path, {"max": "*"}), (path, {"type": [{"code": "string"}]}),
            (path, {"binding": {"strength": "required", "valueSet": VALUE_SET}}),
            (path, {"contentReference": "#other"}),
        ):
            changed = copy.deepcopy(fields)
            changed[target].update(mutation)
            with self.subTest(target=target, mutation=mutation), self.assertRaises(bindings.Unproved):
                bindings.source_type_extension_occurrence(index, row, changed, changed[path])

    def test_non_r4_profile_remains_unmapped(self):
        core, profile, value_set, system = resources()
        profile["fhirVersion"] = "5.0.0"
        row, _, _ = projection(core, profile, value_set, system)
        self.assertEqual(row["unmapped"][0]["reason"], "unsupportedProfileIdentity")
