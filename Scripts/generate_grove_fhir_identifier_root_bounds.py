# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Bind physical Identifier aggregate counts to the residual effective root bounds."""

from generate_grove_fhir_inherited_invariants import CORE, core_definition
from generate_grove_fhir_nested_primitive_structural import existing_owners
from generate_grove_fhir_present_cardinality import exact_witness
from generate_grove_fhir_profile_validation import FHIR, canonical_json, element_rules, structural_bounds


def exact_root(resource, path):
    candidates = [element for element in resource['snapshot']['element'] if element['id'] == path]
    if len(candidates) != 1 or candidates[0]['path'] != path:
        raise ValueError(f'identifier aggregate is not unique: {path}')
    return candidates[0]


def identifier_root_bounds(index, report):
    inherited = report['inheritedInvariantCoverage']
    snapshots = {tuple(row['identity']): row for row in report['snapshots']}
    nested = {tuple(row['identity']): row for row in report['nestedStructuralRuleCoverage']['profiles']}
    owners = existing_owners(report)
    rules = report['rules']
    result = []
    for profile in inherited['profiles']:
        identity = tuple(profile['identity'])
        row = snapshots[identity]
        path = row['type'] + '.identifier'
        fields = [(i, inherited['fields'][i]) for i in profile['fieldIndexes']
                  if inherited['fields'][i].get('identifierCollection', {}).get('element') == path]
        if not fields:
            continue
        if len(fields) != 1:
            raise ValueError(f'duplicate identifier aggregate witness: {identity}')
        field_index, field = fields[0]
        if (set(field) != {'parents', 'target', 'checks', 'identifierCollection'} or field['parents']
                or field['identifierCollection'] != {'element': path} or len(field['checks']) != 1):
            raise ValueError(f'selected identifier aggregate witness: {identity}')
        member = inherited['members'][field['target']]
        arm, = member['arms']
        if (member['logical'] != 'identifier' or member['choice'] or not member['repeating']
                or set(member['knownNames']) != {'identifier', '_identifier'}
                or arm != {'name': 'identifier', 'representation': 'object', 'wireKind': 'object',
                           'typeCode': 'Identifier', 'shape': arm.get('shape')}
                or type(arm.get('shape')) is not int or not 0 <= arm['shape'] < len(inherited['shapes'])):
            raise ValueError(f'identifier aggregate wire descriptor disagreement: {identity}')
        resource = index.resources[(*identity, 'StructureDefinition')]
        core = core_definition(index, identity[0], row['type'])
        if core is None or core[0] != (CORE, FHIR + row['type'], '4.0.1', 'StructureDefinition'):
            raise ValueError(f'identifier aggregate core identity disagreement: {identity}')
        original_resource = index.resources[core[0]]
        for definition, expected in ((resource, (*identity, 'StructureDefinition')), (original_resource, core[0])):
            if (definition['resourceType'] != expected[3] or definition['url'] != expected[1]
                    or definition.get('version', '') != expected[2] or definition['type'] != row['type']):
                raise ValueError(f'identifier aggregate source identity disagreement: {identity}')
        element, original = exact_root(resource, path), exact_root(original_resource, path)
        if (element.get('base') != original.get('base') or original.get('max') != '*'
                or original.get('base') != {'path': path, 'min': 0, 'max': '*'}
                or type(original.get('min')) is not int or original['min'] != 0 or path in row['prohibitedElements']
                or any(e.get('type') != [{'code': 'Identifier'}] or e.get('isModifier', False) is not False
                       or any(k in e for k in ('contentReference', 'sliceName', 'sliceIsConstraining'))
                       for e in (element, original))):
            raise ValueError(f'identifier aggregate source shape disagreement: {identity}')
        bounds = structural_bounds(element, True)
        if bounds is None or bounds[1] == 0:
            raise ValueError(f'identifier aggregate bounds disagreement: {identity}')
        effective = row['snapshotRules']
        if len(set(effective)) != len(effective):
            raise ValueError(f'duplicate effective obligations: {identity}')
        source = list(element_rules(element))
        check, = field['checks']
        witness = rules[check['ruleID']]
        if (check['ruleID'] not in effective or witness['element'] != path or witness['path'] != path
                or (witness['kind'], witness['value']) not in source or not exact_witness('inherited', check, witness)):
            raise ValueError(f'identifier aggregate invariant provenance disagreement: {identity}')
        ids = []
        for kind in ('min', 'max'):
            matching = [i for i in effective if rules[i]['element'] == path and rules[i]['kind'] == kind]
            if len(matching) != 1:
                raise ValueError(f'identifier aggregate {kind} is not unique: {identity}')
            rule_id, = matching
            rule = rules[rule_id]
            if (rule['path'] != path or (kind, rule['value']) not in source or rule['value'] != element[kind]):
                raise ValueError(f'identifier aggregate bound provenance disagreement: {identity}')
            if kind == 'min' and bounds[0] == 0:
                continue
            if (rule_id in profile['unmappedRuleIDs'] and rule_id in nested[identity]['unmappedRuleIDs']
                    and rule_id not in owners[identity]):
                ids.append(rule_id)
        if ids:
            result.append({'identity': list(identity), 'field': field_index, 'rules': ids})
    return sorted(result, key=lambda row: row['identity'])


def identifier_root_bounds_swift(profiles, rules, coverage_sha):
    lines = ['', 'extension GeneratedProfileValidation {',
             f'    static let identifierRootBoundsCoverageSHA256 = "{coverage_sha}"',
             '    static let identifierRootBoundRules: [Int: StructuralRuleEvaluator.Rule] = [']
    for rule_id in sorted({i for profile in profiles for i in profile['rules']}):
        rule = rules[rule_id]
        predicate = (f'.minimum({rule["value"]})' if rule['kind'] == 'min' else
                     '.unboundedMaximum' if rule['value'] == '*' else f'.maximum({int(rule["value"])})')
        lines.append(f'        {rule_id}: .init(id: {rule_id}, canonicalRule: {canonical_json(canonical_json(rule))}, predicate: {predicate}),')
    lines.extend(['    ]', '    static let identifierRootBoundsProfiles: [[String]: [Int: [Int]]] = ['])
    for profile in profiles:
        lines.append(f'        {canonical_json(profile["identity"])}: [{profile["field"]}: {profile["rules"]}],')
    return '\n'.join(lines + ['    ]', '}', ''])
