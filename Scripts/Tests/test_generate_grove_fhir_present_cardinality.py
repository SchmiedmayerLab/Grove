# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
import unittest
from unittest.mock import patch

from test_generate_grove_fhir_profile_validation import CORE, GUIDE, PROFILE, definition, generator, package
from test_generate_grove_fhir_ordinary_absence import member
from generate_grove_fhir_present_cardinality import present_cardinality_projection, present_cardinality_swift


class PresentCardinalityTests(unittest.TestCase):
    def setUp(self):
        packages = {CORE: package(), GUIDE: package(CORE)}
        self.index = generator.ResourceIndex(packages)
        elements = [member('Observation.meta', 'Meta'), member('Observation.category', 'CodeableConcept', maximum='*')]
        elements[1]['constraint'] = [{'key': 'ele-1', 'severity': 'error', 'source': generator.FHIR+'Element', 'expression': 'hasValue() or (children().count() > id.count())'}]
        core = definition(generator.FHIR + 'Observation', deepcopy(elements))
        self.index.add(CORE, core)
        self.core = core
        self.profile = definition(PROFILE, deepcopy(elements), version='1')
        self.index.add(GUIDE, self.profile)
        self.identity = [GUIDE, PROFILE, '1']
        report = generator.inventory(self.index, [GUIDE], packages, set(packages), {})
        direct = generator.structural_rule_coverage(self.index, report)
        snapshots = {tuple(row['identity']): row for row in report['snapshots']}
        self.snapshot = snapshots[tuple(self.identity)]
        constraint = next(i for i in self.snapshot['snapshotRules'] if report['rules'][i]['kind']=='constraint')
        # A complete ordinary inherited category collection witness from its existing invariant descriptor.
        field = {'parents': [], 'target': 0, 'checks': [{'predicate': 'element', 'ruleID': constraint}]}
        occurrence = {'logical': 'category', 'choice': False, 'knownNames': ['category','_category'], 'repeating': True,
                      'arms': [{'name': 'category', 'typeCode': 'CodeableConcept', 'representation': 'object', 'wireKind': 'object'}]}
        report.update({'structuralRuleCoverage': direct,
                       'nestedStructuralRuleCoverage': {'profiles': [], 'fields': []},
                       'requiredBindingCoverage': {'profiles': [], 'fields': []},
                       'inheritedInvariantCoverage': {'members': [occurrence], 'fields': [field], 'profiles': [
                           {'identity': self.identity, 'fieldIndexes': [0], 'unmappedRuleIDs': self.snapshot['snapshotRules']}]},
                       'heartRateRuleCoverage': [], 'snapshotRuleDispositions': {'profiles': []}})
        self.report = report

    def ids(self, path, kind):
        return {i for i in self.snapshot['snapshotRules'] if self.report['rules'][i]['path']==path and self.report['rules'][i]['kind']==kind}

    def projection(self):
        return present_cardinality_projection(self.index, self.report)

    def selected(self, kind):
        return {i for profile in self.projection() for ids in profile[kind].values() for i in ids}

    def test_exact_present_bound_projection_and_no_inventory_mutation(self):
        before=deepcopy(self.report)
        projection=self.projection()
        self.assertEqual(self.selected('direct'), self.ids('Observation.meta','min'))
        self.assertEqual(self.selected('inherited'), self.ids('Observation.category','min') | self.ids('Observation.category','max'))
        self.assertEqual(before, self.report)
        self.assertIn('presentCardinalityCoverageSHA256',present_cardinality_swift(projection,self.report['rules'],'a'*64))

    def test_existing_rule_ownership_is_preserved(self):
        owned = self.ids('Observation.category','max')
        self.report['snapshotRuleDispositions']['profiles'].append({'identity': self.identity,'annotations': list(owned),'actorPolicy': []})
        self.assertTrue(owned.isdisjoint(self.selected('inherited')))

    def test_inherited_selection_or_qualified_type_defers(self):
        field = self.report['inheritedInvariantCoverage']['fields'][0]
        for mutation in ({'sliceURL':'example'},{'choiceType':'CodeableConcept'},{'parents':[0]}):
            with patch.dict(field,mutation):
                self.assertFalse(self.selected('inherited'))
        element = self.profile['snapshot']['element'][1]
        with patch.dict(element,{'type':[{'code':'CodeableConcept','profile':['https://example.org/other']}]}):
            self.assertFalse(self.selected('inherited'))

    def test_mutated_profile_core_paths_and_witness_predicates_rejected(self):
        for resource in (self.profile, self.core):
            category = resource['snapshot']['element'][1]
            with patch.dict(category, {'path': 'Observation.category[x]'}):
                self.assertFalse(self.selected('inherited'))
        with patch.dict(self.profile, {'version': '2'}):
            with self.assertRaisesRegex(ValueError, 'profile identity differs'):
                self.projection()
        witness = self.report['inheritedInvariantCoverage']['fields'][0]['checks'][0]
        with patch.dict(witness, {'predicate': 'extensionXOR'}):
            with self.assertRaisesRegex(ValueError, 'descriptor predicate differs'):
                self.projection()

    def test_stale_snapshot_and_rule_identity_rejected(self):
        i, = self.ids('Observation.meta','min')
        with patch.dict(self.report['rules'][i], {'path':'Observation.other'}):
            with self.assertRaisesRegex(ValueError,'bound differs'):
                self.projection()
        self.snapshot['snapshotRules'].append(i)
        with self.assertRaisesRegex(ValueError,'duplicate snapshot'):
            self.projection()

    def test_descriptor_shape_or_witness_mismatch_rejected(self):
        direct = self.report['structuralRuleCoverage']
        profile = next(p for p in direct['profiles'] if p['identity']==self.identity)
        field = direct['fields'][profile['fieldIndexes'][0]]
        with patch.dict(field,{'wireKind':'string'}):
            with self.assertRaisesRegex(ValueError,'descriptor differs'):
                self.projection()
        unrelated, = self.ids('Observation.category','min')
        with patch.dict(field,{'checks':[{'ruleID':unrelated,'predicate':'minimum','bound':0}]}):
            with self.assertRaisesRegex(ValueError,'descriptor witness differs'):
                self.projection()


if __name__ == '__main__':
    unittest.main()
