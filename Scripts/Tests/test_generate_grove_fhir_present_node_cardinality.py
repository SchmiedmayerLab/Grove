# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

import base64
import copy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_present_node_cardinality import encode_present_nodes, present_node_cardinality, present_node_cardinality_swift


class PresentNodeCardinalityTests(unittest.TestCase):
    def setUp(self):
        self.identity=('example#1','https://example.org/Device','1')
        self.path='Device.version'
        self.original={'id':self.path,'path':self.path,'type':[{'code':'BackboneElement'}], 'min':0,'max':'*','isModifier':False}
        self.element={**copy.deepcopy(self.original),'min':1,'max':'1','base':{'path':self.path,'min':0,'max':'*'}}
        self.resource={'resourceType':'StructureDefinition','url':self.identity[1],'version':'1','type':'Device',
                       'snapshot':{'element':[{'id':'Device','path':'Device'},self.element]}}
        self.index=type('Index',(),{'resources':{(*self.identity,'StructureDefinition'):self.resource}})()
        self.projection=type('Projection',(),{'original':lambda _,source,element:self.original,
            'profiles':[{'identity':list(self.identity),'nodes':[[0,0,[],[]]]}],
            'path_indexes':{self.identity:{self.path:0}},'steps':[{'member':0,'aggregate':(1,1),'selected':(1,1),'slice':None,'backingValue':False}],
            'bound_rules':{},'roster':[],'guarded_roster':[]})()
        self.report={'rules':[{'kind':'min','element':self.path,'path':self.path,'value':1},
                              {'kind':'max','element':self.path,'path':self.path,'value':'1'}],
                     'snapshots':[{'identity':list(self.identity),'type':'Device','snapshotRules':[0,1]}],
                     'inheritedInvariantCoverage':{'profiles':[{'identity':list(self.identity),'fieldIndexes':[],'unmappedRuleIDs':[0,1]}],'fields':[]},
                     'nestedStructuralRuleCoverage':{'profiles':[{'identity':list(self.identity),'fieldIndexes':[],'unmappedRuleIDs':[0,1]}],'fields':[]},
                     'structuralRuleCoverage':{'profiles':[],'fields':[]},'requiredBindingCoverage':{'profiles':[],'fields':[]},
                     'heartRateRuleCoverage':[],'snapshotRuleDispositions':{'profiles':[]}}

    def roster(self,present=(),identifiers=()):
        return present_node_cardinality(self.index,self.report,self.projection,present,identifiers)

    def test_positive_and_finite_bounds_bind_to_existing_node(self):
        roster=self.roster()
        self.assertEqual(roster,[{'identity':list(self.identity),'nodes':[{'node':0,'element':self.path,'rules':[0,1],'existing':[]}]}])
        self.assertEqual(base64.b64decode(encode_present_nodes(1,roster[0]['nodes'])),bytes([1,1,0,2,0,1]))

    def test_existing_bucket_is_not_encoded_twice(self):
        self.element['min']=0; self.report['rules'][0]['value']=0
        self.projection.steps[0]['aggregate']=self.projection.steps[0]['selected']=(0,1)
        self.projection.profiles[0]['nodes'][0][2]=[0,1]
        self.projection.bound_rules={i:r for i,r in enumerate(self.report['rules'])}
        roster=self.roster()
        self.assertEqual(base64.b64decode(encode_present_nodes(1,roster[0]['nodes'])),bytes([1,1,0,0]))
        swift=present_node_cardinality_swift(roster,self.report,self.projection,[],[],'sealed')
        self.assertIn('presentNodeAdditionalBoundRules: [Int: String] = [:]',swift)

    def test_existing_present_owner_excluded(self):
        present=[{'identity':list(self.identity),'direct':{0:[0]},'inherited':{}}]
        self.assertEqual(self.roster(present)[0]['nodes'][0]['rules'],[1])
        self.assertEqual(self.roster(identifiers=[{'identity':list(self.identity),'rules':[0,1]}]),[])

    def test_guarded_modifier_and_backing_value_excluded(self):
        self.element['isModifier']=True; self.original['isModifier']=True
        self.assertEqual(self.roster(),[])
        self.element['isModifier']=False; self.original['isModifier']=False
        self.projection.steps[0]['backingValue']=True
        self.assertEqual(self.roster(),[])

    def test_identifier_value_family_excluded(self):
        self.element['base']['path']='Identifier.value'
        self.assertEqual(self.roster(),[])

    def test_rule_must_match_exact_snapshot_bound(self):
        self.report['rules'][1]['value']='*'
        with self.assertRaises(ValueError):self.roster()

    def test_stale_step_bounds_refused(self):
        self.projection.steps[0]['selected']=(0,1)
        with self.assertRaises(ValueError):self.roster()

    def test_no_new_traversal_nodes(self):
        self.projection.path_indexes[self.identity]={}
        self.assertEqual(self.roster(),[])


if __name__=='__main__':unittest.main()
