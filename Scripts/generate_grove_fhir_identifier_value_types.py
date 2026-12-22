# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Bind the exact present literal string type to inherited Identifier.value reads."""

from collections import defaultdict

from generate_grove_fhir_inherited_invariants import CORE, core_definition, prove_identifier_binding_selector
from generate_grove_fhir_nested_primitive_structural import PRIMITIVE_REGEX, existing_owners
from generate_grove_fhir_present_cardinality import exact_witness
from generate_grove_fhir_profile_validation import FHIR, canonical_json, element_rules, rows, structural_bounds


def unique_element(resource, element_id, path):
    candidates = [element for element in resource['snapshot']['element'] if element['id'] == element_id]
    if len(candidates) != 1 or candidates[0]['path'] != path:
        raise ValueError(f'Identifier witness element is not unique: {element_id}')
    return candidates[0]


def source_definition(index, key, code):
    resource = index.resources[key]
    if (resource.get('resourceType'), resource.get('url'), resource.get('version', ''), resource.get('type')) != (
            'StructureDefinition', key[1], key[2], code):
        raise ValueError(f'Identifier witness source identity differs: {key}')
    return resource


def core_source(index, source, code):
    resolved = core_definition(index, source, code)
    if resolved is None or resolved[0] != (CORE, FHIR + code, '4.0.1', 'StructureDefinition'):
        raise ValueError(f'Identifier witness core identity differs: {source} {code}')
    return source_definition(index, resolved[0], code)


def bare_member(element, code, base, repeating):
    bounds = structural_bounds(element, repeating)
    return (element.get('type') == [{'code': code}] and element.get('base') == base
            and element.get('isModifier', False) is False and 'contentReference' not in element
            and bounds is not None and bounds[1] != 0)


def wire_member(member, name, code, representation, repeating):
    return member == {'logical': name, 'choice': False, 'knownNames': [name, '_' + name], 'repeating': repeating,
                      'arms': [{'name': name, 'representation': representation, 'shape': None,
                                'typeCode': code, 'wireKind': 'object' if repeating else 'string'}]}


def lexical_authority(index, source, code='string'):
    expected_regex = r'\S*' if code == 'uri' else PRIMITIVE_REGEX[code]
    definition = core_source(index, source, code)
    path = code + '.value'
    value = unique_element(definition, path, path)
    candidates = [member for member in definition['snapshot']['element'] if member['path'] == path
                  or member['id'].split(':', 1)[0].split('/', 1)[0] == path]
    types = value.get('type', [])
    regex = [extension.get('valueString') for item in types for extension in item.get('extension', [])
             if extension.get('url') == 'http://hl7.org/fhir/StructureDefinition/regex']
    if (candidates != [value] or definition.get('kind') != 'primitive-type' or len(types) != 1
            or set(types[0]) != {'code', 'extension'} or types[0].get('code') != 'http://hl7.org/fhirpath/System.String'
            or regex != [expected_regex] or value.get('isModifier', False) is not False
            or any(key in value for key in ('slicing', 'sliceName', 'sliceIsConstraining', 'contentReference'))):
        raise ValueError(f'Identifier {code} lexical authority differs: {source}')
    if code == 'uri' and types[0]['extension'] != [
            {'url': FHIR + 'structuredefinition-fhir-type', 'valueUrl': 'uri'},
            {'url': FHIR + 'regex', 'valueString': expected_regex}]:
        raise ValueError(f'Identifier uri primitive extensions differ: {source}')


def identifier_source_member(index, resource, row, parent_id, member, code):
    identity = tuple(row['identity'])
    root_path = row['type'] + '.identifier'
    element_id = parent_id + '.' + member
    core_path = 'Identifier.' + member
    value = unique_element(resource, element_id, root_path + '.' + member)
    root = unique_element(resource, root_path, root_path)
    parent_element = unique_element(resource, parent_id, root_path)
    original = unique_element(core_source(index, identity[0], row['type']), root_path, root_path)
    original_value = unique_element(core_source(index, identity[0], 'Identifier'), core_path, core_path)
    root_base = {'path': root_path, 'min': 0, 'max': '*'}
    value_base = {'path': core_path, 'min': 0, 'max': '1'}
    if (not all(bare_member(e, 'Identifier', root_base, True) for e in (root, parent_element, original))
            or original.get('min') != 0 or original.get('max') != '*'
            or any(k in root or k in original for k in ('sliceName', 'sliceIsConstraining'))
            or 'slicing' in original
            or not all(bare_member(e, code, value_base, False) for e in (value, original_value))
            or original_value.get('min') != 0 or original_value.get('max') != '1'
            or any(k in value or k in original_value for k in ('slicing', 'sliceName', 'sliceIsConstraining'))
            or any(e['id'].startswith((element_id + ':', element_id + '/'))
                   for e in resource['snapshot']['element'])):
        raise ValueError(f'Identifier member source shape differs: {identity} {element_id}')
    return value


def identifier_value_types(index, report):
    inherited = report['inheritedInvariantCoverage']
    binding = report['requiredBindingCoverage']
    binding_profiles = {tuple(p['identity']): set(p['fieldIndexes']) for p in binding['profiles']}
    snapshots = {tuple(p['identity']): p for p in report['snapshots']}
    nested = {tuple(p['identity']): p for p in report['nestedStructuralRuleCoverage']['profiles']}
    owners = existing_owners(report)
    rules = report['rules']
    result, lexical_sources = [], set()
    for profile in inherited['profiles']:
        identity = tuple(profile['identity'])
        row = snapshots[identity]
        root_path = row['type'] + '.identifier'
        path = root_path + '.value'
        effective = set(row['snapshotRules'])
        if len(effective) != len(row['snapshotRules']):
            raise ValueError(f'duplicate effective obligations: {identity}')
        pending = (set(profile['unmappedRuleIDs']) & set(nested[identity]['unmappedRuleIDs'])) - owners[identity]
        by_element = defaultdict(list)
        for rule_id in effective:
            rule = rules[rule_id]
            if rule.get('path') == path and rule['kind'] == 'type':
                by_element[rule['element']].append(rule_id)
        if not by_element:
            continue
        resource = source_definition(index, (*identity, 'StructureDefinition'), row['type'])
        elements = rows(resource)
        selected = []
        seen = set()
        for field_index in profile['fieldIndexes']:
            field = inherited['fields'][field_index]
            if len(field['checks']) != 1:
                continue
            check, = field['checks']
            witness = rules[check['ruleID']]
            element_id = witness['element']
            if witness.get('path') != path or element_id not in by_element:
                continue
            ids = by_element[element_id]
            if len(ids) != 1:
                raise ValueError(f'Identifier value type obligation is not unique: {identity} {element_id}')
            rule_id, = ids
            if rule_id not in pending or rules[rule_id]['value'] != [{'code': 'string'}]:
                continue
            if rule_id in seen or len(field['parents']) != 1:
                raise ValueError(f'ambiguous Identifier value descriptor: {identity} {element_id}')
            parent = inherited['members'][field['parents'][0]]
            target = inherited['members'][field['target']]
            if not wire_member(parent, 'identifier', 'Identifier', 'object', True) or not wire_member(target, 'value', 'string', 'primitive', False):
                raise ValueError(f'Identifier value wire descriptor differs: {identity} {element_id}')
            keys = {'parents', 'target', 'checks'}
            parent_id = root_path
            if 'identifierSliceBindingField' in field:
                selector_index = field['identifierSliceBindingField']
                if set(field) != keys | {'identifierSliceBindingField'} or selector_index not in binding_profiles[identity]:
                    raise ValueError(f'Identifier value selector differs: {identity} {element_id}')
                parent_id = prove_identifier_binding_selector(index, row, elements, rules, binding['fields'][selector_index])
            elif set(field) != keys | {'identifierCollection'} or field['identifierCollection'] != {'element': path}:
                raise ValueError(f'Identifier value aggregate differs: {identity} {element_id}')
            if element_id != parent_id + '.value' or any(key in row['prohibitedElements'] for key in (root_path, parent_id, element_id)):
                raise ValueError(f'Identifier value effective path differs: {identity} {element_id}')
            value = identifier_source_member(index, resource, row, parent_id, 'value', 'string')
            source = list(element_rules(value))
            if (check['ruleID'] not in effective or not exact_witness('inherited', check, witness)
                    or (witness['kind'], witness['value']) not in source or ('type', rules[rule_id]['value']) not in source):
                raise ValueError(f'Identifier value rule provenance differs: {identity} {element_id}')
            if identity[0] not in lexical_sources:
                lexical_authority(index, identity[0])
                lexical_sources.add(identity[0])
            seen.add(rule_id)
            selected.append({'field': field_index, 'ruleID': rule_id, 'witness': check['ruleID']})
        if selected:
            result.append({'identity': list(identity), 'fields': sorted(selected, key=lambda f: f['field'])})
    return sorted(result, key=lambda p: p['identity'])


def identifier_value_types_swift(profiles, rules, coverage_sha):
    lines = ['', 'extension GeneratedProfileValidation {',
             f'    static let identifierValueTypesCoverageSHA256 = "{coverage_sha}"']
    if not profiles:
        return '\n'.join(lines + ['    static let identifierValueTypeRules: [Int: String] = [:]',
                                  '    static let identifierValueTypeProfiles: [[String]: [Int: Int]] = [:]', '}', ''])
    lines.append('    static let identifierValueTypeRules: [Int: String] = [')
    for rule_id in sorted({field['ruleID'] for profile in profiles for field in profile['fields']}):
        lines.append(f'        {rule_id}: {canonical_json(canonical_json(rules[rule_id]))},')
    lines.extend(['    ]', '    static let identifierValueTypeProfiles: [[String]: [Int: Int]] = ['])
    for profile in profiles:
        fields = ', '.join(f'{field["field"]}: {field["ruleID"]}' for field in profile['fields'])
        lines.append(f'        {canonical_json(profile["identity"])}: [{fields}],')
    return '\n'.join(lines + ['    ]', '}', ''])


def observation_identifier_system_types(index, report, facts, coverage_sha):
    """Project the single unsliced URI rule within the heart-rate profile family."""
    from generate_grove_fhir_profile_validation import digest

    path = 'Observation.identifier.system'
    scope = {facts['mobileProfile'], facts['healthKitProfile'], facts['withingsProfile'],
             *facts['imposedProfiles'], *facts['inheritedProfiles']}
    inherited = report['inheritedInvariantCoverage']
    rules = report['rules']
    snapshots = {tuple(row['identity']): row for row in report['snapshots']}
    owners = existing_owners(report)
    residual = {tuple(row['identity']): set(row['unmappedRuleIDs'])
                for row in report['nestedStructuralRuleCoverage']['profiles']}
    anchor, = [row for row in snapshots.values() if row['identity'][1] == facts['mobileProfile']]
    ids = [i for i in anchor['snapshotRules'] if rules[i]['element'] == path and rules[i]['kind'] == 'type']
    lines = []
    if len(ids) > 1:
        raise ValueError('Ambiguous unsliced Observation Identifier.system rule')
    if ids and rules[ids[0]].get('path') == path and rules[ids[0]]['value'] == [{'code': 'uri'}]:
        rule_id, = ids
        for profile in inherited['profiles']:
            identity = tuple(profile['identity'])
            snap = snapshots[identity]
            if (identity[1] not in scope or snap['type'] != 'Observation'
                    or snap['snapshotRules'].count(rule_id) != 1 or rule_id not in profile['unmappedRuleIDs']
                    or rule_id not in residual.get(identity, ()) or rule_id in owners[identity]
                    or {'Observation.identifier', path}.intersection(snap['prohibitedElements'])):
                continue
            effective_types = [i for i in snap['snapshotRules'] if rules[i]['element'] == path and rules[i]['kind'] == 'type']
            if effective_types != [rule_id]:
                raise ValueError(f'Ambiguous effective Identifier.system type rule: {identity}')
            fields = []
            for field_index in profile['fieldIndexes']:
                field = inherited['fields'][field_index]
                if (set(field) != {'parents', 'target', 'checks', 'identifierCollection'}
                        or field['identifierCollection'] != {'element': path}
                        or len(field['parents']) != 1 or len(field['checks']) != 1):
                    continue
                check, = field['checks']
                witness = rules[check['ruleID']]
                if (snap['snapshotRules'].count(check['ruleID']) == 1 and witness['element'] == witness.get('path') == path
                        and exact_witness('inherited', check, witness)
                        and wire_member(inherited['members'][field['parents'][0]], 'identifier', 'Identifier', 'object', True)
                        and wire_member(inherited['members'][field['target']], 'system', 'uri', 'primitive', False)):
                    fields.append(field_index)
            if len(fields) > 1:
                raise ValueError(f'Ambiguous unsliced Identifier.system occurrence witness: {identity}')
            if fields:
                resource = source_definition(index, (*identity, 'StructureDefinition'), 'Observation')
                value = identifier_source_member(index, resource, snap, 'Observation.identifier', 'system', 'uri')
                check, = inherited['fields'][fields[0]]['checks']
                witness = rules[check['ruleID']]
                source = list(element_rules(value))
                if (witness['kind'], witness['value']) not in source or ('type', rules[rule_id]['value']) not in source:
                    raise ValueError(f'Identifier system rule provenance differs: {identity}')
                lexical_authority(index, identity[0], 'uri')
                fingerprint = digest(canonical_json({'profile': identity, 'rule': rules[rule_id]}).encode())
                lines.append(f'        {canonical_json(identity)}: .init(field: {fields[0]}, '
                             f'rule: .init(id: {rule_id}, fingerprint: "{fingerprint}")),')
    rows = '[\n' + '\n'.join(sorted(lines)) + '\n    ]' if lines else '[:]'
    return ('\nextension GeneratedProfileValidation {\n'
            f'    static let observationIdentifierSystemCoverageSHA256 = "{coverage_sha}"\n'
            f'    static let observationIdentifierSystemTypes: [[String]: InheritedInvariantEvaluator.IdentifierSystemType] = {rows}\n'
            '}\n')
