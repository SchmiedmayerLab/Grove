# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

import copy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_device_literal_evidence import device_literal_evidence, device_literal_evidence_swift, lexical_authority
from generate_grove_fhir_inherited_invariants import EXPRESSIONS
from generate_grove_fhir_profile_validation import FHIR


class DeviceLiteralEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.identity=('example#1','https://example.org/Device','1')
        self.path='Device.version'
        self.core={}; self.elements=[]; self.rules=[]
        source,expression,_=EXPRESSIONS['ele-1'];constraint={'key':'ele-1','severity':'error','source':FHIR+source,'expression':expression}
        for path,code,minimum,maximum in ((self.path,'BackboneElement',0,'*'),(self.path+'.type','CodeableConcept',0,'1'),(self.path+'.value','string',1,'1')):
            original={'id':path,'path':path,'type':[{'code':code}],'min':minimum,'max':maximum,'isModifier':False}
            self.core[path]=original
            self.elements.append({**copy.deepcopy(original),'base':{'path':path,'min':minimum,'max':maximum},'constraint':[copy.deepcopy(constraint)]})
            self.rules.extend([{'element':path,'path':path,'kind':'type','value':[{'code':code}]},
                               {'element':path,'path':path,'kind':'constraint','value':copy.deepcopy(constraint)}])
        self.resource={'resourceType':'StructureDefinition','url':self.identity[1],'version':'1','type':'Device',
                       'snapshot':{'element':[{'id':'Device','path':'Device'},*self.elements]}}
        self.index=type('Index',(),{'resources':{(*self.identity,'StructureDefinition'):self.resource}})()
        self.projection=type('Projection',(),{'original':lambda _,source,element:self.core.get(element['base']['path']),
             'profiles':[{'identity':list(self.identity),'nodes':[[0,0,[],[]]]}], 'path_indexes':{self.identity:{self.path:0}},
             'steps':[{'member':0,'aggregate':(0,None),'selected':(0,None),'slice':None,'backingValue':False}],
             'members':[{'logical':'version','choice':False,'repeating':True,'knownNames':['version','_version'],
                         'arms':[{'name':'version','wireKind':'object','representation':'object','typeCode':'BackboneElement'}]}],
             'roster':[],'guarded_roster':[]})()
        fields=list(range(6)); profile={'identity':list(self.identity),'fieldIndexes':[],'unmappedRuleIDs':fields}
        self.report={'rules':self.rules,'snapshots':[{'identity':list(self.identity),'type':'Device','snapshotRules':fields}],
                     'inheritedInvariantCoverage':{'profiles':[profile],'fields':[]},'nestedStructuralRuleCoverage':{'profiles':[profile],'fields':[]},
                     'structuralRuleCoverage':{'profiles':[],'fields':[]},'requiredBindingCoverage':{'profiles':[],'fields':[]},
                     'heartRateRuleCoverage':[],'snapshotRuleDispositions':{'profiles':[]}}

    def roster(self):
        with patch('generate_grove_fhir_device_literal_evidence.lexical_authority') as authority:
            result=device_literal_evidence(self.index,self.report,self.projection)
            authority.assert_called_once_with(self.index,self.identity[0]);return result

    def test_all_six_exact_rules_on_one_existing_node(self):
        roster=self.roster(); node=roster[0]['nodes'][0]
        self.assertEqual(node['node'],0)
        self.assertEqual({c['id'] for c in node['checks']},set(range(6)))
        self.assertEqual({c['id'] for c in node['checks'] if c['invariant']},{1,3,5})
        self.assertIn('deviceLiteralProfiles',device_literal_evidence_swift(roster,self.report,self.projection,'sealed'))

    def test_prior_static_owner_excluded(self):
        self.report['structuralRuleCoverage']={'profiles':[{'identity':list(self.identity),'fieldIndexes':[0]}],'fields':[{'checks':[{'ruleID':2}]}]}
        self.assertEqual({c['id'] for c in self.roster()[0]['nodes'][0]['checks']},{0,1,3,4,5})

    def test_qualified_child_defers_whole_literal_plan(self):
        self.elements[1]['type']=[{'code':'CodeableConcept','profile':['https://example.org/qualified']}]
        self.assertEqual(self.roster(),[])

    def test_conflicting_modifier_defers(self):
        self.elements[0]['isModifier']=True
        self.assertEqual(self.roster(),[])

    def test_stale_aggregate_bounds_defer(self):
        self.projection.steps[0]['selected']=(0,1)
        self.assertEqual(self.roster(),[])

    def test_duplicate_snapshot_element_refused(self):
        self.resource['snapshot']['element'].append(copy.deepcopy(self.elements[0]))
        with self.assertRaises(ValueError): self.roster()

    def test_altered_invariant_expression_refused(self):
        self.rules[1]['value']=dict(self.rules[1]['value'],expression='true')
        with self.assertRaises(ValueError): self.roster()

    def test_regex_drift_refused(self):
        primitive={'string.value':{'type':[{'code':'http://hl7.org/fhirpath/System.String','extension':[
            {'url':FHIR+'structuredefinition-fhir-type','valueUrl':'string'},{'url':FHIR+'regex','valueString':'.*'}]}],'isModifier':False}}
        with patch('generate_grove_fhir_device_literal_evidence.core_rows',return_value=primitive):
            with self.assertRaises(ValueError): lexical_authority(self.index,self.identity[0])


if __name__=='__main__':unittest.main()
