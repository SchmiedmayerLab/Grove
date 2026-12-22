# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

from copy import deepcopy
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import generate_grove_fhir_required_bindings as bindings


class RequiredBindingApplicabilityTests(unittest.TestCase):
    def setUp(self):
        self.identity=('example#1','https://example.org/StructureDefinition/device','1')
        root='Device.udiCarrier';leaf=root+'.entryType'
        self.parent={'id':root,'path':root,'min':0,'max':'*','base':{'path':root,'min':0,'max':'*'},'type':[{'code':'BackboneElement'}]}
        self.leaf={'id':leaf,'path':leaf,'min':0,'max':'1','base':{'path':leaf,'min':0,'max':'1'},'type':[{'code':'code'}],
                   'binding':{'strength':'required','valueSet':'http://hl7.org/fhir/ValueSet/udi-entry-type|4.0.1'}}
        self.originals=deepcopy([self.parent,self.leaf]);self.core=(bindings.CORE,bindings.F+'Device','4.0.1','StructureDefinition')
        def resource(identity,rows):return {'resourceType':'StructureDefinition','url':identity[1],'version':identity[2],'type':'Device','fhirVersion':'4.0.1','snapshot':{'element':rows}}
        class Index:
            def resolve(self,source,canonical):return [self.core]
        self.index=Index();self.index.core=self.core;self.index.resources={self.core:resource(self.core,self.originals),(*self.identity,'StructureDefinition'):resource(self.identity,[self.parent,self.leaf])}
        self.snapshot={'identity':list(self.identity),'kind':'resource','type':'Device'}

    def occurrence(self):
        with patch.object(bindings.base,'core_structural_chain',return_value=self.originals):
            return bindings.nested_primitive_occurrence(self.index,self.snapshot,{e['id']:e for e in (self.parent,self.leaf)},self.leaf)

    def test_core_repeating_parent_and_exact_source(self):
        self.assertEqual(self.occurrence(),('entryType','code',False,'deviceUDI'))
        self.parent['max']='1' # Effective singleton remains a core array.
        self.assertEqual(self.occurrence(),('entryType','code',False,'deviceUDI'))

    def test_optional_motion_parent_excludes_mandatory_sibling(self):
        identity=('example#1','https://example.org/Observation','1')
        root={'id':'Observation.component','path':'Observation.component','min':0,'isModifier':False}
        slice_={'id':'Observation.component:heartRateMotionContext','path':'Observation.component','min':0,'isModifier':False}
        leaf={'id':slice_['id']+'.value[x]','path':'Observation.component.value[x]','min':1,'isModifier':False,'binding':{'strength':'required','valueSet':'fixture'}}
        sibling={'id':'Observation.component:other','path':'Observation.component','min':0}
        resource={'url':identity[1],'version':identity[2],'type':'Observation','snapshot':{'element':[root,slice_,leaf,sibling]}}
        index=type('Index',(),{'resources':{(*identity,'StructureDefinition'):resource}})()
        rule={'element':leaf['id'],'path':leaf['path'],'value':leaf['binding']}
        report={'snapshots':[{'identity':list(identity),'type':'Observation','snapshotRules':[2731]}], 'rules':{2731:rule}}
        profile={'identity':list(identity),'fieldIndexes':[0]};fields=[{'ruleID':2731}]
        with patch.object(bindings,'motion_context_occurrence'),patch.object(bindings.base,'core_structural_chain',return_value=[root,leaf]):
            self.assertEqual(bindings.optional_binding_absence(index,report,[profile],fields),[{'identity':list(identity),'fieldIndexes':[0]}])
            sibling['min']=1
            self.assertEqual(bindings.optional_binding_absence(index,report,[profile],fields),[])
            sibling['min']=0;root['min']=1
            self.assertEqual(bindings.optional_binding_absence(index,report,[profile],fields),[])

    def test_wrong_modifier_binding_path_and_duplicate_fail(self):
        for mutate in (lambda: self.leaf.update(isModifier='false'),lambda:self.leaf.update(isModifier=True),
                       lambda: self.originals[0].update(isModifier=None),lambda:self.leaf.update(path='Device.other.entryType'),
                       lambda: self.leaf['binding'].update(valueSet='https://example.org/foreign'),
                       lambda: self.index.resources[(*self.identity,'StructureDefinition')]['snapshot']['element'].append(deepcopy(self.leaf))):
            self.setUp();mutate()
            with self.assertRaises(bindings.Unproved):self.occurrence()


if __name__=='__main__':unittest.main()
