# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import generate_grove_fhir_nested_primitive_structural as primitive


class DirectPrimitiveTests(unittest.TestCase):
    def setUp(self):
        self.identity = ('example#1', 'https://example.org/fhir/StructureDefinition/Test', '1')
        self.core = (primitive.CORE, 'http://hl7.org/fhir/StructureDefinition/Questionnaire', '4.0.1', 'StructureDefinition')
        self.lexical = (primitive.CORE, 'http://hl7.org/fhir/StructureDefinition/code', '4.0.1', 'StructureDefinition')
        self.element = {'id':'Questionnaire.subjectType','path':'Questionnaire.subjectType','min':0,'max':'*',
                        'base':{'path':'Questionnaire.subjectType','max':'*'},'type':[{'code':'code'}]}
        self.original = deepcopy(self.element)
        lexical = {'id':'code.value','path':'code.value','type':[{'extension':[
            {'url':'http://hl7.org/fhir/StructureDefinition/regex','valueString':primitive.PRIMITIVE_REGEX['code']}
        ]}]}
        def definition(key, type_, elements, kind='resource'):
            return {'resourceType':'StructureDefinition','url':key[1],'version':key[2],'type':type_,
                    'kind':kind,'snapshot':{'element':elements}}
        resources = {(*self.identity,'StructureDefinition'):definition(self.identity,'Questionnaire',[self.element]),
                     self.core:definition(self.core,'Questionnaire',[self.original]),
                     self.lexical:definition(self.lexical,'code',[lexical],'primitive-type')}
        class Index:
            def resolve(self, source, canonical):
                return [key for key in self.resources if key[0]==primitive.CORE and canonical==key[1]+'|'+key[2]]
        self.index = Index(); self.index.resources = resources
        self.snapshot = {'identity':list(self.identity),'type':'Questionnaire','snapshotRules':[0,1]}

    def path(self, *, direct=True):
        return primitive.ordinary_primitive_path(self.index,self.identity,self.snapshot,{self.element['id']:self.element},set(),self.element,{},direct=direct)

    def report(self):
        profile = {'identity':list(self.identity),'fieldIndexes':[],'unmappedRuleIDs':[0,1]}
        return {'snapshots':[self.snapshot], 'rules':[{'kind':'type','element':self.element['id'],'path':self.element['path'],'value':self.element['type']},
                                                    {'kind':'max','element':self.element['id'],'path':self.element['path'],'value':'*'}],
                'heartRateRuleCoverage':[], 'snapshotRuleDispositions':{'profiles':[]},
                'structuralRuleCoverage':{'fields':[],'profiles':[]},'requiredBindingCoverage':{'fields':[],'profiles':[]},
                'nestedStructuralRuleCoverage':{'scope':'prior','fields':[],'profiles':[deepcopy(profile)]},
                'inheritedInvariantCoverage':{'fields':[],'profiles':[deepcopy(profile)]}}

    def test_direct_only_exact_core_and_lexical_authority(self):
        self.assertEqual(self.path(), ([{'field':'subjectType','repeating':True,'wireKind':'string'}],'code'))
        self.assertIsNone(self.path(direct=False))
        self.index.resources[self.core]['version']='4.0.0'
        with self.assertRaises(ValueError): self.path()

    def test_wrong_core_path_and_unproved_lexical_types_defer(self):
        for mutation in (lambda: self.original.update(path='Questionnaire.other'),
                         lambda: self.element['base'].update(path='Other.subjectType'),
                         lambda: self.element.update(type=[{'code':'dateTime'}]),
                         lambda: self.element.update(type=[{'code':'code','profile':['https://example.org']}]),
                         lambda: self.element.update(max='0'),
                         lambda: self.element.update(slicing={'rules':'open'}),
                         lambda: self.index.resources[self.lexical]['snapshot']['element'][0]['type'][0]['extension'][0].update(valueString='unproved')):
            self.setUp(); mutation(); self.assertIsNone(self.path())

    def test_primitive_value_authority_requires_unique_exact_id_and_path(self):
        for mutation in (
            lambda members: members[0].update(path='code.other'),
            lambda members: members[0].update(id='code.other'),
            lambda members: members.append(deepcopy(members[0])),
            lambda members: members.append(dict(members[0], id='code.other')),
            lambda members: members.append(dict(members[0], path='code.other')),
            lambda members: members.append(dict(members[0], id='code.value:alias', path='code.other')),
            lambda members: members[0].update(sliceName='ambiguous'),
        ):
            self.setUp()
            members = self.index.resources[self.lexical]['snapshot']['element']
            mutation(members)
            self.assertIsNone(self.path())

    def test_effective_and_core_modifier_flags_must_be_boolean_and_agree(self):
        # Omitted isModifier has the FHIR default false. Genuine matching modifier fields remain eligible.
        self.assertIsNotNone(self.path())
        self.original['isModifier'] = False
        self.assertIsNotNone(self.path())
        self.element['isModifier'] = False
        self.assertIsNotNone(self.path())
        self.element['isModifier'] = True
        self.original['isModifier'] = True
        self.assertIsNotNone(self.path())
        for effective, core in ((True, False), (False, True), (None, False), (False, None),
                                ('false', False), (False, 'false'), (0, False), (False, 0),
                                ('true', 'true'), (1, 1)):
            with self.subTest(effective=effective, core=core):
                self.element['isModifier'] = effective
                self.original['isModifier'] = core
                self.assertIsNone(self.path())
        self.element.pop('isModifier')
        self.original['isModifier'] = True
        self.assertIsNone(self.path())
        self.original.pop('isModifier')
        self.element['isModifier'] = True
        self.assertIsNone(self.path())

    def test_append_maps_only_residual_exact_type(self):
        report=self.report(); old=deepcopy(report)
        self.assertEqual(primitive.append_direct_primitive_types(self.index,report),[(self.identity,0,0)])
        nested=report['nestedStructuralRuleCoverage']; field,=nested['fields']
        self.assertEqual(field['parents'],[])
        self.assertEqual(field['checks'],[{'ruleID':0,'predicate':'primitiveType','value':'code'}])
        self.assertEqual(nested['profiles'][0]['unmappedRuleIDs'],[1])
        self.assertEqual(report['inheritedInvariantCoverage']['profiles'][0]['unmappedRuleIDs'],[1])
        self.assertEqual(report['rules'],old['rules'])
        self.assertEqual(report['snapshots'],old['snapshots'])

    def test_profile_or_effective_source_disagreement_is_rejected(self):
        self.index.resources[(*self.identity,'StructureDefinition')]['version']='other'
        with self.assertRaises(ValueError): primitive.append_direct_primitive_types(self.index,self.report())
        self.setUp(); report=self.report(); report['rules'][0]['value']=[{'code':'string'}]
        with self.assertRaises(ValueError): primitive.append_direct_primitive_types(self.index,report)


if __name__ == '__main__': unittest.main()
