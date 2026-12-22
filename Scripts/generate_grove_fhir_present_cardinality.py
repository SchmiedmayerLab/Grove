# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Project remaining ordinary cardinalities onto established present occurrence readers."""

from collections import defaultdict

from generate_grove_fhir_nested_primitive_structural import existing_owners
from generate_grove_fhir_inherited_invariants import EXPRESSIONS
from generate_grove_fhir_profile_validation import (
    FHIR, canonical_json, element_rules, rows, structural_bounds, structural_wire_shape,
    unambiguous_structural_member,
)


def present_bound(rule):
    return (rule['kind'] == 'min' and type(rule['value']) is int and rule['value'] == 0
            or rule['kind'] == 'max' and rule['value'] == '*')


def ordinary_member(snapshot, elements, core_elements, sliced, field):
    path = f'{snapshot["type"]}.{field}'
    element = elements.get(path)
    original = core_elements.get(path)
    if (element is None or original is None or element['id'] != path or element['path'] != path
            or original['id'] != path or original['path'] != path
            or not unambiguous_structural_member(element, field, sliced)
            or not unambiguous_structural_member(original, field, ())
            or any(key in value for value in (element, original)
                   for key in ('slicing', 'sliceName', 'sliceIsConstraining', 'contentReference'))):
        return None
    shape = structural_wire_shape(element, original, field)
    bounds = structural_bounds(element, shape['repeating']) if shape else None
    if bounds is None or bounds[1] == 0:
        return None
    return element, shape


def exact_witness(kind, check, rule):
    predicate, category, value = check['predicate'], rule['kind'], rule['value']
    if kind == 'inherited':
        source, expression, _ = EXPRESSIONS['ele-1']
        return (predicate == 'element' and category == 'constraint' and value.get('key') == 'ele-1'
                and value.get('severity') == 'error' and value.get('expression') == expression
                and value.get('source') in {FHIR + source, FHIR + source + '|4.0.1'})
    if predicate == 'minimum':
        return category == 'min' and type(value) is int and value > 0 and check.get('bound') == value
    if predicate == 'maximum':
        return category == 'max' and isinstance(value, str) and value.isascii() and value.isdecimal() and check.get('bound') == int(value)
    if predicate == 'booleanType':
        return category == 'type' and value == [{'code': 'boolean'}]
    if predicate == 'literalCode':
        return category in {'fixedCode', 'patternCode'} and value == check.get('value')
    return False


def present_cardinality_projection(index, report):
    """Select only snapshot-bound residual min=0 or max=* for complete direct reads."""
    direct = report['structuralRuleCoverage']
    inherited = report['inheritedInvariantCoverage']
    snapshots = {tuple(row['identity']): row for row in report['snapshots']}
    direct_profiles = {tuple(row['identity']): row for row in direct['profiles']}
    owners = existing_owners(report)
    rules = report['rules']
    profiles = []
    for profile in inherited['profiles']:
        identity = tuple(profile['identity'])
        if identity not in direct_profiles:
            continue
        snapshot = snapshots[identity]
        effective = set(snapshot['snapshotRules'])
        if len(effective) != len(snapshot['snapshotRules']):
            raise ValueError(f'duplicate snapshot obligation: {identity}')
        pending = set(profile['unmappedRuleIDs']) - owners[identity]
        if not pending <= effective:
            raise ValueError(f'residual outside snapshot: {identity}')
        resource = index.resources[(*identity, 'StructureDefinition')]
        if (resource.get('resourceType') != 'StructureDefinition' or resource.get('url') != identity[1]
                or resource.get('version', '') != identity[2] or resource.get('type') != snapshot['type']):
            raise ValueError(f'ordinary profile identity differs from source: {identity}')
        elements = rows(resource)
        candidates = index.resolve(identity[0], FHIR + snapshot['type'] + '|4.0.1')
        if len(candidates) != 1 or candidates[0][0] != 'hl7.fhir.r4.core#4.0.1':
            continue
        core = index.resources[candidates[0]]
        if (core.get('resourceType') != 'StructureDefinition' or core.get('url') != FHIR + snapshot['type']
                or core.get('version') != '4.0.1' or core.get('type') != snapshot['type']):
            raise ValueError(f'ordinary core identity differs from source: {identity}')
        core_elements = rows(core)
        sliced = {key.split(':', 1)[0].split('/', 1)[0] for key in elements if ':' in key or '/' in key}
        by_path = defaultdict(list)
        for rule_id in sorted(pending):
            rule = rules[rule_id]
            if present_bound(rule):
                by_path[rule['element']].append(rule_id)
        selected = {'direct': {}, 'inherited': {}}
        seen = set()

        def select(kind, field_index, name, expected_shape, checks):
            path = f'{snapshot["type"]}.{name}'
            ids = [rule_id for rule_id in by_path[path] if rule_id not in seen]
            if not ids:
                return
            authority = ordinary_member(snapshot, elements, core_elements, sliced, name)
            if authority is None:
                return
            element, shape = authority
            if shape != expected_shape:
                raise ValueError(f'ordinary descriptor differs from source: {identity} {path}')
            source_rules = list(element_rules(element))
            check_ids = [check['ruleID'] for check in checks]
            if (not set(check_ids) <= effective or any(rules[i].get('path') != path
                    or (rules[i]['kind'], rules[i]['value']) not in source_rules for i in check_ids)):
                raise ValueError(f'ordinary descriptor witness differs from source: {identity} {path}')
            for check in checks:
                rule = rules[check['ruleID']]
                if not exact_witness(kind, check, rule):
                    raise ValueError(f'ordinary descriptor predicate differs from source: {identity} {path}')
            for rule_id in ids:
                rule = rules[rule_id]
                if rule.get('path') != path or (rule['kind'], rule['value']) not in source_rules:
                    raise ValueError(f'ordinary bound differs from source: {identity} {rule_id}')
            selected[kind][field_index] = ids
            seen.update(ids)

        for field_index in sorted(direct_profiles[identity]['fieldIndexes']):
            field = direct['fields'][field_index]
            if field['checks']:
                select('direct', field_index, field['field'],
                       {key: field[key] for key in ('field', 'repeating', 'wireKind')}, field['checks'])
        for field_index in sorted(profile['fieldIndexes']):
            field = inherited['fields'][field_index]
            if set(field) != {'parents', 'target', 'checks'} or field['parents'] or not field['checks']:
                continue
            member = inherited['members'][field['target']]
            if member['choice'] or not member['repeating'] or len(member['arms']) != 1:
                continue
            arm = member['arms'][0]
            name = member['logical']
            if (arm.get('representation') != 'object' or arm.get('wireKind') != 'object'
                    or arm.get('name') != name or set(member['knownNames']) != {name, '_' + name}):
                continue
            element = elements.get(f'{snapshot["type"]}.{name}', {})
            if element.get('type') != [{'code': arm.get('typeCode')}]:
                continue
            select('inherited', field_index, name, {'field': name, 'repeating': True, 'wireKind': 'object'}, field['checks'])
        if seen:
            profiles.append({'identity': list(identity), **selected})
    return sorted(profiles, key=lambda profile: profile['identity'])


def present_cardinality_swift(profiles, rules, coverage_sha):
    # A canonical rule string is stored once, while profile-specific applications retain exact field indexes.
    ids = sorted({rule_id for profile in profiles for kind in ('direct', 'inherited')
                  for values in profile[kind].values() for rule_id in values})
    lines = ['', 'extension GeneratedProfileValidation {',
             f'    static let presentCardinalityCoverageSHA256 = "{coverage_sha}"',
             '    static let presentCardinalityRules: [Int: String] = [']
    lines.extend(f'        {rule_id}: {canonical_json(canonical_json(rules[rule_id]))},' for rule_id in ids)
    lines.extend(['    ]', '    static let presentCardinalityProfiles: [[String]: StructuralRuleEvaluator.PresentCardinality] = ['])
    def dictionary(fields):
        return '[:]' if not fields else '[' + ', '.join(f'{index}: {ids}' for index, ids in sorted(fields.items())) + ']'
    for profile in profiles:
        lines.append(f'        {canonical_json(profile["identity"])}: .init(direct: {dictionary(profile["direct"])}, '
                     f'inherited: {dictionary(profile["inherited"])}),')
    return '\n'.join(lines + ['    ]', '}', ''])
