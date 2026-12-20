# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

import copy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_identifier_root_bounds import identifier_root_bounds, identifier_root_bounds_swift
from generate_grove_fhir_inherited_invariants import CORE, EXPRESSIONS
from generate_grove_fhir_profile_validation import FHIR


class IdentifierRootBoundsTests(unittest.TestCase):
    def setUp(self):
        self.identity = ['example#1', 'https://example.org/Observation', '1']
        self.path = 'Observation.identifier'
        source, expression, _ = EXPRESSIONS['ele-1']
        constraint = {'key': 'ele-1', 'severity': 'error', 'source': FHIR + source, 'expression': expression}
        root = {'id': self.path, 'path': self.path, 'type': [{'code': 'Identifier'}],
                'base': {'path': self.path, 'min': 0, 'max': '*'}, 'min': 2, 'max': '*',
                'constraint': [constraint], 'slicing': {'rules': 'open'}}
        core = copy.deepcopy(root)
        core['min'] = 0
        core.pop('slicing')
        self.core_key = (CORE, FHIR + 'Observation', '4.0.1', 'StructureDefinition')
        self.profile_key = (*self.identity, 'StructureDefinition')
        self.index = type('Index', (), {'resolve': lambda _, source, url: [self.core_key], 'resources': {
            self.core_key: self.definition(self.core_key, core), self.profile_key: self.definition(self.profile_key, root),
        }})()
        self.root = root
        self.core = core
        self.field = {'parents': [], 'target': 0, 'checks': [{'ruleID': 0, 'predicate': 'element'}],
                      'identifierCollection': {'element': self.path}}
        self.member = {'logical': 'identifier', 'choice': False, 'repeating': True, 'knownNames': ['identifier', '_identifier'],
                       'arms': [{'name': 'identifier', 'representation': 'object', 'wireKind': 'object', 'typeCode': 'Identifier', 'shape': 0}]}
        self.profile = {'identity': self.identity, 'fieldIndexes': [0], 'unmappedRuleIDs': [1, 2]}
        self.report = {'rules': [{'element': self.path, 'path': self.path, 'kind': kind, 'value': value}
                                 for kind, value in [('constraint', constraint), ('min', 2), ('max', '*')]],
                       'snapshots': [{'identity': self.identity, 'type': 'Observation', 'snapshotRules': [0, 1, 2], 'prohibitedElements': []}],
                       'inheritedInvariantCoverage': {'profiles': [self.profile], 'fields': [self.field], 'members': [self.member], 'shapes': [{}]},
                       'nestedStructuralRuleCoverage': {'profiles': [{'identity': self.identity, 'fieldIndexes': [], 'unmappedRuleIDs': [1, 2]}], 'fields': []},
                       'structuralRuleCoverage': {'profiles': [], 'fields': []}, 'requiredBindingCoverage': {'profiles': [], 'fields': []},
                       'heartRateRuleCoverage': [], 'snapshotRuleDispositions': {'profiles': []}}

    @staticmethod
    def definition(key, element):
        return {'resourceType': key[3], 'url': key[1], 'version': key[2], 'type': 'Observation', 'snapshot': {'element': [element]}}

    def test_exact_aggregate_and_typed_bounds(self):
        expected = [{'identity': self.identity, 'field': 0, 'rules': [1, 2]}]
        self.assertEqual(identifier_root_bounds(self.index, self.report), expected)
        swift = identifier_root_bounds_swift(expected, self.report['rules'], 'sealed')
        self.assertIn('predicate: .minimum(2)', swift)
        self.assertIn('predicate: .unboundedMaximum', swift)
        self.root['max'] = self.report['rules'][2]['value'] = '3'
        roster = identifier_root_bounds(self.index, self.report)
        self.assertIn('predicate: .maximum(3)', identifier_root_bounds_swift(roster, self.report['rules'], 'sealed'))

    def test_zero_minimum_is_outside_increment(self):
        self.root['min'] = self.report['rules'][1]['value'] = 0
        self.assertEqual(identifier_root_bounds(self.index, self.report)[0]['rules'], [2])

    def test_owner_overlap_is_excluded(self):
        self.report['structuralRuleCoverage'] = {'profiles': [{'identity': self.identity, 'fieldIndexes': [0]}],
                                                'fields': [{'checks': [{'ruleID': 1}]}]}
        self.assertEqual(identifier_root_bounds(self.index, self.report)[0]['rules'], [2])

    def test_wrong_wire_descriptor_refuses(self):
        self.member['repeating'] = False
        with self.assertRaises(ValueError):
            identifier_root_bounds(self.index, self.report)

    def test_selected_slice_descriptor_refuses(self):
        self.field['identifierSliceBindingField'] = 1
        with self.assertRaises(ValueError):
            identifier_root_bounds(self.index, self.report)

    def test_wrong_bound_provenance_refuses(self):
        self.report['rules'][1]['value'] = 3
        with self.assertRaises(ValueError):
            identifier_root_bounds(self.index, self.report)

    def test_duplicate_source_root_refuses(self):
        self.index.resources[self.profile_key]['snapshot']['element'].append(copy.deepcopy(self.root))
        with self.assertRaises(ValueError):
            identifier_root_bounds(self.index, self.report)

    def test_changed_core_or_effective_modifier_refuses(self):
        self.root['isModifier'] = True
        with self.assertRaises(ValueError):
            identifier_root_bounds(self.index, self.report)
        self.root['isModifier'] = False
        self.core['max'] = '1'
        with self.assertRaises(ValueError):
            identifier_root_bounds(self.index, self.report)


if __name__ == '__main__':
    unittest.main()
