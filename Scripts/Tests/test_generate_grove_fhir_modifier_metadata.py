# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_snapshot_disposition import dispositions, modifier_metadata_dispositions, modifier_metadata_swift

IDENTITY = ('example#1', 'https://example.org/Observation', '1')
CORE = ('hl7.fhir.r4.core#4.0.1', 'http://hl7.org/fhir/StructureDefinition/Observation', '4.0.1', 'StructureDefinition')
PATH = 'Observation.code'


class ModifierMetadataTests(unittest.TestCase):
    def setUp(self):
        self.original = {'id': PATH, 'path': PATH, 'type': [{'code': 'CodeableConcept'}],
                         'min': 1, 'max': '1', 'isModifier': False}
        self.element = {**deepcopy(self.original), 'base': {'path': PATH, 'min': 1, 'max': '1'}}
        self.resource = self.definition(IDENTITY, self.element)
        self.core = self.definition(CORE, self.original)
        self.index = type('Index', (), {})()
        self.index.resources = {(*IDENTITY, 'StructureDefinition'): self.resource, CORE: self.core}
        self.index.resolve = lambda source, canonical: [CORE]
        profile = {'identity': list(IDENTITY), 'fieldIndexes': [], 'unmappedRuleIDs': [0]}
        self.report = {
            'rules': [{'element': PATH, 'path': PATH, 'kind': 'isModifier', 'value': False}],
            'snapshots': [{'identity': list(IDENTITY), 'snapshotRules': [0], 'type': 'Observation'}],
            'inheritedInvariantCoverage': {'profiles': [profile], 'fields': []},
            'nestedStructuralRuleCoverage': {'profiles': [deepcopy(profile)], 'fields': []},
            'structuralRuleCoverage': {'profiles': [], 'fields': []},
            'requiredBindingCoverage': {'profiles': [], 'fields': []},
            'heartRateRuleCoverage': [], 'snapshotRuleDispositions': {'profiles': []},
        }
        self.empty = type('Empty', (), {'profiles': []})()

    @staticmethod
    def definition(identity, element):
        return {'resourceType': 'StructureDefinition', 'url': identity[1], 'version': identity[2], 'type': 'Observation',
                'snapshot': {'element': [{'id': 'Observation', 'path': 'Observation'}, element]}}

    def classify(self, ordinary=None):
        with patch('generate_grove_fhir_snapshot_disposition.require_authority') as authority:
            result = modifier_metadata_dispositions(self.index, self.report, self.empty, ordinary or [])
            authority.assert_called_once_with(self.index)
            return result

    def test_exact_false_is_separate_from_unconditional_disposition(self):
        before = deepcopy(self.report)
        expected = [{'identity': list(IDENTITY), 'ruleIDs': [0]}]
        self.assertEqual(self.classify(), expected)
        self.assertEqual(self.report, before)
        self.assertEqual(dispositions(self.report)['profiles'][0]['annotations'], [])
        self.assertIn('modifierMetadataCoverageSHA256', modifier_metadata_swift(expected, 'sealed'))

    def test_effective_true_and_inherited_true_defer(self):
        self.element['isModifier'] = True
        self.report['rules'][0]['value'] = True
        self.assertEqual(self.classify(), [])
        self.element['isModifier'] = False
        self.report['rules'][0]['value'] = False
        self.original['isModifier'] = True
        self.assertEqual(self.classify(), [])

    def test_ambiguous_core_defers(self):
        self.index.resolve = lambda source, canonical: [CORE, ('another#1', CORE[1], CORE[2], CORE[3])]
        self.assertEqual(self.classify(), [])

    def test_slicing_declaration_and_named_slice_defer(self):
        self.element['slicing'] = {'rules': 'open'}
        self.assertEqual(self.classify(), [])
        del self.element['slicing']
        self.element['sliceName'] = 'named'
        self.assertEqual(self.classify(), [])

    def test_existing_empty_and_ordinary_owners_win(self):
        self.empty.profiles = [{'identity': list(IDENTITY), 'nodes': [[0, 0, [], [0]]]}]
        self.assertEqual(self.classify(), [])
        self.empty.profiles = []
        ordinary = [{'identity': list(IDENTITY), 'fields': [{'ruleIDs': [0]}]}]
        self.assertEqual(self.classify(ordinary), [])

    def test_existing_static_owner_wins(self):
        self.report['structuralRuleCoverage'] = {
            'profiles': [{'identity': list(IDENTITY), 'fieldIndexes': [0]}], 'fields': [{'checks': [{'ruleID': 0}]}]}
        self.assertEqual(self.classify(), [])

    def test_changed_wire_and_base_defer(self):
        self.element['type'] = [{'code': 'uri'}]
        self.assertEqual(self.classify(), [])
        self.element['type'] = deepcopy(self.original['type'])
        self.element['base']['max'] = '*'
        self.assertEqual(self.classify(), [])

    def test_duplicate_inventory_fails_closed(self):
        self.report['snapshots'][0]['snapshotRules'].append(0)
        with self.assertRaises(ValueError):
            self.classify()


if __name__ == '__main__':
    unittest.main()
