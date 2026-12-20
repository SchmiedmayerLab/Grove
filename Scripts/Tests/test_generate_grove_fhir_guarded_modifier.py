# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_empty_occurrence import (
    CORE, FHIR, empty_occurrence_projection, empty_occurrence_swift, guarded_modifier, safe,
)


PROFILE = ("example#1", "https://example.test/StructureDefinition/device", "1")


def key(root):
    return (CORE, FHIR + root, "4.0.1", "StructureDefinition")


def member(name, code, maximum="1", modifier=False):
    return {"id": name, "path": name, "type": [{"code": code}], "min": 0, "max": maximum,
            "base": {"path": name, "min": 0, "max": maximum}, "isModifier": modifier}


def effective(original, name):
    result = deepcopy(original)
    result.update(id=name, path=name)
    return result


def definition(identity, kind, children):
    return {"resourceType": "StructureDefinition", "url": identity[1], "version": identity[2], "type": kind,
            "snapshot": {"element": [{"id": kind, "path": kind}, *children]}}


class Index:
    def __init__(self):
        self.implicit = member("Resource.implicitRules", "uri", modifier=True)
        self.domain_modifier = member("DomainResource.modifierExtension", "Extension", "*", True)
        self.backbone_modifier = member("BackboneElement.modifierExtension", "Extension", "*", True)
        self.carrier = member("Device.udiCarrier", "BackboneElement", "*")
        self.status = member("Device.status", "code", modifier=True)
        self.rules = effective(self.implicit, "Device.implicitRules")
        self.modifier = effective(self.domain_modifier, "Device.modifierExtension")
        self.nested = effective(self.backbone_modifier, "Device.udiCarrier.modifierExtension")
        self.effective_carrier = deepcopy(self.carrier)
        self.effective_status = deepcopy(self.status)
        children = [self.rules, self.modifier, self.effective_carrier, self.nested, self.effective_status]
        self.resources = {
            key("Resource"): definition(key("Resource"), "Resource", [self.implicit]),
            key("DomainResource"): definition(key("DomainResource"), "DomainResource", [self.domain_modifier]),
            key("BackboneElement"): definition(key("BackboneElement"), "BackboneElement", [self.backbone_modifier]),
            key("Device"): definition(key("Device"), "Device", [self.carrier, self.status]),
            (*PROFILE, "StructureDefinition"): definition(PROFILE, "Device", children),
        }

    def resolve(self, source, canonical):
        return [k for k in self.resources if k[0] == CORE and canonical == k[1]+"|"+k[2]]


def inventory(index):
    properties = [(index.effective_carrier, "min"), (index.effective_carrier, "type")]
    for element in (index.rules, index.modifier, index.nested, index.effective_status):
        properties += [(element, kind) for kind in ("min", "max", "type", "isModifier")]
    constraint = {"key": "ele-1", "expression": "hasValue() or (children().count() > id.count())",
                  "severity": "error", "source": FHIR + "Element"}
    index.nested["constraint"] = [constraint]
    rules = [{"element": element["id"], "path": element["path"], "kind": kind, "value": deepcopy(element[kind])}
             for element, kind in properties]
    rules.append({"element": index.nested["id"], "path": index.nested["path"], "kind": "constraint", "value": deepcopy(constraint)})
    profile = {"identity": list(PROFILE), "unmappedRuleIDs": list(range(len(rules))), "fieldIndexes": []}
    section = {"profiles": [profile], "fields": []}
    return {"snapshots": [{"identity": list(PROFILE), "kind": "resource", "type": "Device",
                            "snapshotRules": list(range(len(rules)))}],
            "rules": rules, "structuralRuleCoverage": deepcopy(section), "nestedStructuralRuleCoverage": deepcopy(section),
            "inheritedInvariantCoverage": deepcopy(section), "requiredBindingCoverage": deepcopy(section),
            "heartRateRuleCoverage": [], "snapshotRuleDispositions": {"profiles": [
                {"identity": list(PROFILE), "annotations": [], "actorPolicy": []}]}}


class GuardedModifierProjectionTests(unittest.TestCase):
    def setUp(self):
        self.index = Index()
        self.report = inventory(self.index)

    def project(self, guarded=True):
        return empty_occurrence_projection(self.index, self.report, guarded_modifiers=guarded)

    def added_ids(self):
        return dict(self.project().guarded_roster[0][1])

    def test_exact_additive_roster_and_old_prefixes(self):
        old, new = self.project(False), self.project()
        self.assertEqual(old.roster, new.roster)
        self.assertEqual(set(dict(old.roster[0][1])), {0, 1})
        added = self.added_ids()
        self.assertEqual(set(added), set(range(2, 14)) | {18})
        self.assertEqual(added[13], ["Device.udiCarrier", "Device.udiCarrier.modifierExtension"])
        self.assertEqual(added[18], ["Device.udiCarrier", "Device.udiCarrier.modifierExtension"])
        self.assertEqual(new.members[:len(old.members)], old.members)
        self.assertEqual(new.steps[:len(old.steps)], old.steps)
        self.assertEqual(new.profiles[0]["nodes"][0][:2], old.profiles[0]["nodes"][0][:2])
        for bucket in (2, 3):
            self.assertEqual(new.profiles[0]["nodes"][0][bucket][:len(old.profiles[0]["nodes"][0][bucket])],
                             old.profiles[0]["nodes"][0][bucket])
        self.assertIn("guardedModifierAbsenceRosterSHA256", empty_occurrence_swift(new, "a"*64))

    def test_modifier_authority_rejects_other_true_members_and_mutations(self):
        self.assertTrue(guarded_modifier(self.index.rules, self.index.implicit))
        self.assertTrue(safe(self.index.nested, self.index.backbone_modifier, allow_guarded=True))
        self.assertFalse(safe(self.index.nested, self.index.backbone_modifier))
        self.assertFalse(guarded_modifier(self.index.effective_status, self.index.status))
        for mutation in (
            lambda: self.index.rules.update(isModifier=False),
            lambda: self.index.rules.update(isModifier="true"),
            lambda: self.index.implicit.update(isModifier=False),
            lambda: self.index.rules.update(min=1),
            lambda: self.index.rules.update(min=False),
            lambda: self.index.rules["base"].update(min=False),
            lambda: self.index.rules.update(type=[{"code": "string"}]),
            lambda: self.index.rules.update(type=[{"code": "uri", "profile": ["foreign"]}]),
            lambda: self.index.rules.update(path="Device.other"),
            lambda: self.index.rules.update(contentReference="#foreign"),
            lambda: self.index.rules.update(sliceName="foreign"),
            lambda: self.index.rules.update(sliceName=""),
            lambda: self.index.rules.update(sliceIsConstraining="false"),
            lambda: self.index.rules.update(slicing={"rules": "open"}),
            lambda: self.index.rules.update(slicing={}),
            lambda: self.index.implicit.update(max="*"),
            lambda: self.index.rules["base"].update(max="*"),
        ):
            self.setUp()
            mutation()
            self.assertTrue({2, 3, 4, 5}.isdisjoint(self.added_ids()))

    def test_wrong_core_identity_and_duplicate_source_rule_fail_closed(self):
        self.index.resources[key("Resource")]["version"] = "4.0.2"
        with self.assertRaises(ValueError):
            self.project()
        self.setUp()
        self.index.nested["constraint"].append(deepcopy(self.index.nested["constraint"][0]))
        with self.assertRaises(ValueError):
            self.project()

    def test_prohibited_modifier_is_only_a_zero_bound_and_owner_excluded(self):
        self.index.modifier["max"] = "0"
        self.report["rules"][7]["value"] = "0"
        self.report["requiredBindingCoverage"]["fields"] = [{"ruleID": 6}]
        self.report["requiredBindingCoverage"]["profiles"][0]["fieldIndexes"] = [0]
        result = self.project()
        ids = dict(result.guarded_roster[0][1])
        self.assertNotIn(6, ids)
        self.assertIn(7, ids)
        node = result.profiles[0]["nodes"][result.path_indexes[PROFILE]["Device.modifierExtension"]]
        self.assertEqual(node[2], [7])
        self.assertEqual(node[3], [8, 9])
        self.assertEqual(result.steps[node[1]]["selected"], (0, 0))


if __name__ == "__main__":
    unittest.main()
