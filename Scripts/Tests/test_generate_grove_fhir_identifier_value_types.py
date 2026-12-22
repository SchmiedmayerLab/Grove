# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

import copy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from generate_grove_fhir_identifier_value_types import (
    identifier_value_types, identifier_value_types_swift, observation_identifier_system_types,
)
from generate_grove_fhir_inherited_invariants import CORE, EXPRESSIONS
from generate_grove_fhir_nested_primitive_structural import PRIMITIVE_REGEX
from generate_grove_fhir_profile_validation import FHIR


class IdentifierValueTypeTests(unittest.TestCase):
    def setUp(self, member='value', code='string', regex=PRIMITIVE_REGEX['string']):
        self.identity = ['example#1', 'https://example.org/Observation', '1']
        self.root_path = 'Observation.identifier'
        self.path = self.root_path + '.' + member
        source, expression, _ = EXPRESSIONS['ele-1']
        constraint = {'key':'ele-1','severity':'error','source':FHIR+source,'expression':expression}
        root = {'id':self.root_path,'path':self.root_path,'type':[{'code':'Identifier'}],
                'base':{'path':self.root_path,'min':0,'max':'*'},'min':0,'max':'*'}
        original = {'id':'Identifier.' + member,'path':'Identifier.' + member,'type':[{'code':code}],
                    'base':{'path':'Identifier.' + member,'min':0,'max':'1'},'min':0,'max':'1'}
        self.value = {**copy.deepcopy(original),'id':self.path,'path':self.path,'constraint':[constraint]}
        self.primitive = {'id':code + '.value','path':code + '.value','type':[{'code':'http://hl7.org/fhirpath/System.String',
                          'extension':[{'url':FHIR+'structuredefinition-fhir-type','valueUrl':code},
                                       {'url':FHIR+'regex','valueString':regex}]}]}
        self.profile_key=(*self.identity,'StructureDefinition')
        core_keys={code:(CORE,FHIR+code,'4.0.1','StructureDefinition') for code in ('Observation','Identifier',code)}
        resources={self.profile_key:self.definition(self.profile_key,'Observation',[copy.deepcopy(root),self.value]),
                   core_keys['Observation']:self.definition(core_keys['Observation'],'Observation',[root]),
                   core_keys['Identifier']:self.definition(core_keys['Identifier'],'Identifier',[original]),
                   core_keys[code]:self.definition(core_keys[code],code,[self.primitive],kind='primitive-type')}
        self.index=type('Index',(),{'resources':resources,'resolve':lambda _,source,url:[core_keys[url.split('|')[0].rsplit('/',1)[1]]]})()
        self.field={'parents':[0],'target':1,'checks':[{'ruleID':0,'predicate':'element'}],'identifierCollection':{'element':self.path}}
        self.members=[self.member('identifier','Identifier','object',True), self.member(member,code,'primitive',False)]
        self.report={'rules':[{'element':self.path,'path':self.path,'kind':'constraint','value':constraint},
                              {'element':self.path,'path':self.path,'kind':'type','value':[{'code':code}]}],
                     'snapshots':[{'identity':self.identity,'type':'Observation','snapshotRules':[0,1],'prohibitedElements':[]}],
                     'inheritedInvariantCoverage':{'profiles':[{'identity':self.identity,'fieldIndexes':[0],'unmappedRuleIDs':[1]}],
                                                   'fields':[self.field],'members':self.members},
                     'nestedStructuralRuleCoverage':{'profiles':[{'identity':self.identity,'fieldIndexes':[],'unmappedRuleIDs':[1]}],'fields':[]},
                     'structuralRuleCoverage':{'profiles':[],'fields':[]}, 'requiredBindingCoverage':{'profiles':[],'fields':[]},
                     'heartRateRuleCoverage':[], 'snapshotRuleDispositions':{'profiles':[]}}

    @staticmethod
    def definition(key,code,elements,kind='resource'):
        return {'resourceType':key[3],'url':key[1],'version':key[2],'type':code,'kind':kind,'snapshot':{'element':elements}}

    @staticmethod
    def member(name,code,representation,repeating):
        return {'logical':name,'choice':False,'knownNames':[name,'_'+name],'repeating':repeating,
                'arms':[{'name':name,'representation':representation,'shape':None,'typeCode':code,'wireKind':'object' if repeating else 'string'}]}

    def test_exact_aggregate(self):
        roster=identifier_value_types(self.index,self.report)
        self.assertEqual(roster,[{'identity':self.identity,'fields':[{'field':0,'ruleID':1,'witness':0}]}])
        self.assertIn('[0: 1]',identifier_value_types_swift(roster,self.report['rules'],'sealed'))

    def test_qualified_type_defers_and_existing_owner_defers(self):
        for value in ([{'code':'string','profile':['https://example.org/string']}],
                      [{'code':'string','targetProfile':['https://example.org/string']}],
                      [{'code':'Identifier'}], [{'code':'string'},{'code':'uri'}]):
            self.report['rules'][1]['value']=value
            self.assertEqual(identifier_value_types(self.index,self.report),[])
        self.report['rules'][1]['value']=[{'code':'string'}]
        self.report['structuralRuleCoverage']={'profiles':[{'identity':self.identity,'fieldIndexes':[0]}],'fields':[{'checks':[{'ruleID':1}]}]}
        self.assertEqual(identifier_value_types(self.index,self.report),[])

    def test_wrong_regex_refuses(self):
        self.primitive['type'][0]['extension'][-1]['valueString']='.*'
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)

    def test_duplicate_effective_element_refuses(self):
        self.index.resources[self.profile_key]['snapshot']['element'].append(copy.deepcopy(self.value))
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)

    def test_conflicting_modifier_or_content_reference_refuses(self):
        self.value['isModifier']=True
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)
        self.value['isModifier']=False
        self.value['contentReference']='#other'
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)

    def test_bad_descriptor_refuses(self):
        self.members[1]['arms'][0]['typeCode']='uri'
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)

    def test_witness_provenance_refuses(self):
        self.report['rules'][0]['value']=dict(self.report['rules'][0]['value'],expression='true')
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)

    def test_selector_must_belong_to_exact_profile(self):
        self.field.pop('identifierCollection')
        self.field['identifierSliceBindingField']=0
        self.report['requiredBindingCoverage']['profiles']=[{'identity':self.identity,'fieldIndexes':[]}]
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)

    def test_duplicate_type_rule_refuses(self):
        self.report['rules'].append(copy.deepcopy(self.report['rules'][1]))
        self.report['snapshots'][0]['snapshotRules'].append(2)
        with self.assertRaises(ValueError): identifier_value_types(self.index,self.report)


    def system_projection(self):
        facts = dict(mobileProfile=self.identity[1], healthKitProfile='healthkit', withingsProfile='withings',
                     imposedProfiles=[], inheritedProfiles=[])
        return observation_identifier_system_types(self.index, self.report, facts, 'sealed')

    def test_system_source_and_descriptor_drift(self):
        self.setUp('system', 'uri', r'\S*')
        self.assertIn('.init(field: 0, rule: .init(id: 1,', self.system_projection())
        for drift in ('base', 'modifier', 'slice', 'duplicate', 'uri-regex', 'uri-identity', 'witness'):
            with self.subTest(drift=drift):
                self.setUp('system', 'uri', r'\S*')
                if drift == 'base':
                    self.value['base']['path'] = 'Identifier.value'
                elif drift == 'modifier':
                    self.value['isModifier'] = True
                elif drift == 'slice':
                    self.value['sliceName'] = 'source'
                elif drift == 'duplicate':
                    self.index.resources[self.profile_key]['snapshot']['element'].append(copy.deepcopy(self.value))
                elif drift == 'uri-regex':
                    self.primitive['type'][0]['extension'][-1]['valueString'] = '.*'
                elif drift == 'uri-identity':
                    self.index.resources[(CORE, FHIR + 'uri', '4.0.1', 'StructureDefinition')]['version'] = 'other'
                else:
                    self.value['constraint'] = []
                with self.assertRaises(ValueError):
                    self.system_projection()

    def test_system_slice_selector_and_wire_drift_defer(self):
        self.setUp('system', 'uri', r'\S*')
        self.field.pop('identifierCollection')
        self.field['identifierSliceBindingField'] = 0
        self.assertNotIn('.init(field:', self.system_projection())
        self.setUp('system', 'uri', r'\S*')
        self.members[1]['arms'][0]['typeCode'] = 'string'
        self.assertNotIn('.init(field:', self.system_projection())


if __name__=='__main__': unittest.main()
