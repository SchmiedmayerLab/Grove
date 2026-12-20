# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

import copy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_ordinary_type_evidence import ordinary_type_evidence, ordinary_type_evidence_swift
from generate_grove_fhir_inherited_invariants import EXPRESSIONS
from generate_grove_fhir_profile_validation import FHIR


class OrdinaryTypeEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.identity = ('example#1', 'https://example.org/Observation', '1')
        self.path = 'Observation.identifier'
        self.core = {}
        self.elements = []
        self.rules = []
        source, expression, _ = EXPRESSIONS['ele-1']
        constraint = {'key': 'ele-1', 'severity': 'error', 'source': FHIR + source, 'expression': expression}
        for name, code, maximum in (('', 'Identifier', '*'), ('.type', 'CodeableConcept', '1'),
                                    ('.system', 'uri', '1'), ('.value', 'string', '1')):
            path = self.path + name
            core_path = 'Identifier' + name if name else self.path
            original = {'id': core_path, 'path': core_path, 'type': [{'code': code}],
                        'min': 0, 'max': maximum, 'isModifier': False}
            self.core[core_path] = original
            self.elements.append({**copy.deepcopy(original), 'id': path, 'path': path,
                                  'base': {'path': core_path, 'min': 0, 'max': maximum}, 'constraint': [copy.deepcopy(constraint)]})
            self.rules.extend([{'element': path, 'path': path, 'kind': 'type', 'value': [{'code': code}]},
                               {'element': path, 'path': path, 'kind': 'constraint', 'value': copy.deepcopy(constraint)}])
        self.resource = {'resourceType': 'StructureDefinition', 'url': self.identity[1], 'version': '1', 'type': 'Observation',
                         'snapshot': {'element': [{'id': 'Observation', 'path': 'Observation'}, *self.elements]}}
        self.core_resource = {'resourceType': 'StructureDefinition', 'url': FHIR + 'Observation', 'version': '4.0.1',
                              'type': 'Observation', 'snapshot': {'element': [{'id': 'Observation', 'path': 'Observation'}, self.core[self.path]]}}
        self.index = type('Index', (), {'resources': {(*self.identity, 'StructureDefinition'): self.resource}})()
        field = {'parents': [], 'target': 0, 'identifierCollection': {'element': self.path},
                 'checks': [{'predicate': 'element', 'ruleID': 1}]}
        member = lambda name, code, representation, repeating, shape: {
            'logical': name, 'choice': False, 'repeating': repeating, 'knownNames': [name, '_' + name],
            'arms': [{'name': name, 'representation': representation, 'shape': shape,
                      'typeCode': code, 'wireKind': 'object' if representation == 'object' else 'string'}]
        }
        roster = list(range(len(self.rules)))
        profile = {'identity': list(self.identity), 'fieldIndexes': [0], 'unmappedRuleIDs': [i for i in roster if i != 1]}
        self.report = {
            'rules': self.rules, 'snapshots': [{'identity': list(self.identity), 'type': 'Observation',
                                               'snapshotRules': roster, 'prohibitedElements': []}],
            'inheritedInvariantCoverage': {'profiles': [profile], 'fields': [field],
                'members': [member('identifier', 'Identifier', 'object', True, 0),
                            member('type', 'CodeableConcept', 'object', False, None),
                            member('system', 'uri', 'primitive', False, None),
                            member('value', 'string', 'primitive', False, None)],
                'shapes': [{'children': [1, 2, 3]}]},
            'nestedStructuralRuleCoverage': {'profiles': [{'identity': list(self.identity), 'fieldIndexes': [], 'unmappedRuleIDs': roster}], 'fields': []},
            'structuralRuleCoverage': {'profiles': [], 'fields': []},
            'requiredBindingCoverage': {'profiles': [], 'fields': []},
            'heartRateRuleCoverage': [], 'snapshotRuleDispositions': {'profiles': []},
        }

    def roster(self):
        with patch('generate_grove_fhir_ordinary_type_evidence.core_source', return_value=self.core_resource), \
                patch('generate_grove_fhir_ordinary_type_evidence.authority', return_value={'Identifier': self.core}):
            return ordinary_type_evidence(self.index, self.report)

    def test_existing_aggregate_owner_and_literal_child_invariants(self):
        roster = self.roster()
        plan = roster[0]['fields'][0]
        self.assertEqual({c['id'] for c in plan['checks']}, {0, 2, 3, 4, 5})
        self.assertEqual({c['id'] for c in plan['checks'] if c['invariant']}, {3, 5})
        self.assertNotIn(6, {c['id'] for c in plan['checks']})
        generated = ordinary_type_evidence_swift(roster, self.report, 'sealed')
        self.assertIn('ordinaryTypePlans', generated)
        self.assertIn('ordinaryTypeProfiles', generated)

    def test_prior_static_owner_excluded(self):
        self.report['structuralRuleCoverage'] = {
            'profiles': [{'identity': list(self.identity), 'fieldIndexes': [0]}],
            'fields': [{'checks': [{'ruleID': 2}]}],
        }
        self.assertEqual({c['id'] for c in self.roster()[0]['fields'][0]['checks']}, {0, 3, 4, 5})

    def test_qualified_child_defers_whole_shape(self):
        self.elements[1]['type'] = [{'code': 'CodeableConcept', 'profile': ['https://example.org/qualified']}]
        self.assertEqual(self.roster(), [])

    def test_missing_child_reader_defers(self):
        self.report['inheritedInvariantCoverage']['shapes'][0]['children'].remove(2)
        self.assertEqual(self.roster(), [])

    def test_altered_parent_witness_defers(self):
        self.rules[1]['value'] = dict(self.rules[1]['value'], expression='true')
        self.assertEqual(self.roster(), [])

    def test_duplicate_snapshot_element_refused(self):
        self.resource['snapshot']['element'].append(copy.deepcopy(self.elements[0]))
        with self.assertRaises(ValueError):
            self.roster()

    def test_added_required_unknown_child_defers(self):
        self.elements.append({'id': self.path + '.assigner', 'path': self.path + '.assigner', 'min': 1})
        self.resource['snapshot']['element'].append(self.elements[-1])
        self.assertEqual(self.roster(), [])

    def test_root_modifier_refused(self):
        self.elements[0]['isModifier'] = True
        self.assertEqual(self.roster(), [])


if __name__ == '__main__':
    unittest.main()
