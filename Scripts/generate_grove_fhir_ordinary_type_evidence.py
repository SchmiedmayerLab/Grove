# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Bind populated literal datatype evidence to existing root inherited reads."""

from generate_grove_fhir_empty_occurrence import exact_elements, safe
from generate_grove_fhir_identifier_value_types import core_source
from generate_grove_fhir_inherited_invariants import effective_choice_slices, prove_identifier_binding_selector
from generate_grove_fhir_nested_primitive_structural import PRIMITIVE_REGEX, existing_owners
from generate_grove_fhir_present_cardinality import exact_witness
from generate_grove_fhir_profile_validation import FHIR, canonical_json, element_rules

KINDS = {'Identifier': 'identifier', 'Meta': 'meta', 'CodeableConcept': 'concept',
         'Quantity': 'quantity', 'dateTime': 'dateTime', 'instant': 'instant'}
# The runtime accepts exactly these direct literal children. Identifier.value has
# its own earlier owner; Meta.profile's qualified canonical is not an outcome.
CHILDREN = {
    'Identifier': {'type': 'CodeableConcept', 'system': 'uri', 'value': 'string'},
    'Meta': {'profile': 'canonical'},
    'Quantity': {'value': 'decimal', 'unit': 'string', 'system': 'uri', 'code': 'code'},
    'CodeableConcept': {'coding': 'Coding'},
}
CORE_CHILDREN = {
    'Identifier': {'id', 'extension', 'use', 'type', 'system', 'value', 'period', 'assigner'},
    'Meta': {'id', 'extension', 'versionId', 'lastUpdated', 'source', 'profile', 'security', 'tag'},
    'Quantity': {'id', 'extension', 'value', 'comparator', 'unit', 'system', 'code'},
    'CodeableConcept': {'id', 'extension', 'coding', 'text'},
    'Coding': {'id', 'extension', 'system', 'version', 'code', 'display', 'userSelected'},
}
YEAR = r'([0-9]([0-9]([0-9][1-9]|[1-9]0)|[1-9]00)|[1-9]000)'
TIME = r'T([01][0-9]|2[0-3]):[0-5][0-9]:([0-5][0-9]|60)(\.[0-9]+)?(Z|(\+|-)((0[0-9]|1[0-3]):[0-5][0-9]|14:00))'
LEXICAL = {**{code: PRIMITIVE_REGEX[code] for code in ('string', 'code', 'decimal', 'boolean')},
           'uri': r'\S*', 'canonical': r'\S*',
           'dateTime': YEAR + r'(-(0[1-9]|1[0-2])(-(0[1-9]|[1-2][0-9]|3[0-1])(' + TIME + r')?)?)?',
           'instant': YEAR + r'-(0[1-9]|1[0-2])-(0[1-9]|[1-2][0-9]|3[0-1])' + TIME}


def authority(index, source):
    result = {}
    for code in set(CORE_CHILDREN) | set(LEXICAL):
        resource = core_source(index, source, code)
        result[code] = exact_elements(resource, ('hl7.fhir.r4.core#4.0.1', FHIR + code, '4.0.1'), code)
    for code, regex in LEXICAL.items():
        backing = result[code][code + '.value']
        types = backing.get('type', [])
        system = {'boolean': 'Boolean', 'decimal': 'Decimal', 'dateTime': 'DateTime', 'instant': 'DateTime'}.get(code, 'String')
        fhir_type = 'string' if code in ('code', 'canonical') else code
        if (len(types) != 1 or set(types[0]) != {'code', 'extension'}
                or types[0]['code'] != 'http://hl7.org/fhirpath/System.' + system
                or len(types[0]['extension']) != 2
                or {e['url']: e.get('valueString', e.get('valueUrl')) for e in types[0]['extension']}
                != {FHIR + 'structuredefinition-fhir-type': fhir_type, FHIR + 'regex': regex}
                or backing.get('isModifier') is not False):
            raise ValueError(f'Ordinary literal primitive authority differs: {source} {code}')
    for code, names in CORE_CHILDREN.items():
        direct = {i.rsplit('.', 1)[-1]: e for i, e in result[code].items()
                  if i.startswith(code + '.') and i.count('.') == 1}
        if set(direct) != names or any(e['min'] != 0 for e in direct.values()):
            raise ValueError(f'Ordinary literal core children differ: {source} {code}')
        supported = CHILDREN.get(code, {'system': 'uri', 'code': 'code', 'display': 'string',
                                        'version': 'string', 'userSelected': 'boolean'})
        for name, child_code in supported.items():
            e = direct[name]
            expected = [{'code': child_code}]
            if code == 'Meta' and name == 'profile':
                expected = [{'code': 'canonical', 'targetProfile': [FHIR + 'StructureDefinition']}]
            if (e.get('type') != expected or e.get('max') != ('*' if name in ('profile', 'coding') else '1')
                    or e.get('isModifier') is not False or 'contentReference' in e):
                raise ValueError(f'Ordinary literal core child differs: {source} {e["id"]}')
    return result


def selected_field(index, snapshot, elements, inherited, field, witness, binding, rules):
    """Return one exact typed root occurrence, with no unsupported selector."""
    if field['parents'] or len(field['checks']) != 1 or not exact_witness('inherited', field['checks'][0], witness):
        return None
    identity = tuple(snapshot['identity'])
    resource = snapshot['type']
    member = inherited['members'][field['target']]
    el = elements.get(witness['element'])
    if not el or el['id'].count('.') != 1 or el.get('type') not in [[{'code': c}] for c in KINDS]:
        return None
    code = el['type'][0]['code']
    if witness.get('path') != el['path'] or ('constraint', witness['value']) not in list(element_rules(el)):
        return None
    base_path = el.get('base', {}).get('path', '')
    base_type = base_path.split('.')[0]
    if base_type not in (resource, 'Resource'):
        return None
    base = exact_elements(core_source(index, identity[0], base_type),
                          ('hl7.fhir.r4.core#4.0.1', FHIR + base_type, '4.0.1'), base_type).get(base_path)
    if not safe(el, base) or el['id'] in snapshot['prohibitedElements'] or el.get('max') == '0':
        return None
    keys = {'parents', 'target', 'checks'}
    if code == 'Identifier':
        if member['logical'] != 'identifier' or not member['repeating'] or member['choice']:
            return None
        if 'identifierCollection' in field:
            if set(field) != keys | {'identifierCollection'} or field['identifierCollection'] != {'element': el['id']} or el['id'] != el['path']:
                return None
        elif 'identifierSliceBindingField' in field:
            if set(field) != keys | {'identifierSliceBindingField'}:
                return None
            selected = prove_identifier_binding_selector(index, snapshot, elements, rules, binding['fields'][field['identifierSliceBindingField']])
            if selected != el['id']:
                return None
            aggregate = elements[el['path']]
            if not safe(aggregate, base) or aggregate.get('type') != [{'code': 'Identifier'}]:
                return None
        else:
            return None
    elif 'effectiveChoice' in field:
        if code != 'dateTime' or set(field) != keys | {'effectiveChoice'}:
            return None
        partition = effective_choice_slices(index, identity[0], elements)
        if not partition or partition[2].get(el['id']) != code or field['effectiveChoice'] != {'element': el['id'], 'type': code}:
            return None
    elif member['choice']:
        # A single effective Quantity type uses its existing singleton selected arm.
        # No claim about a multi-type choice or its slicing rule is produced.
        if code != 'Quantity' or set(field) != keys or el['id'] != el['path'] or el.get('slicing'):
            return None
    elif set(field) != keys or el['id'] != el['path'] or ':' in el['id']:
        return None
    arms = [a for a in member['arms'] if a['typeCode'] == code]
    representation = 'primitive' if code in ('instant', 'dateTime') else 'object'
    if (len(arms) != 1 or arms[0]['representation'] != representation
            or arms[0]['wireKind'] != ('string' if representation == 'primitive' else 'object')):
        return None
    if member['choice']:
        logical = el['path'].rsplit('.', 1)[-1].removesuffix('[x]')
        names = {logical + t['code'][0].upper() + t['code'][1:] for t in base['type']}
        if (not el['path'].endswith('[x]') or member['logical'] != logical
                or set(member['knownNames']) != names | {'_' + name for name in names}
                or arms[0]['name'] != logical + code[0].upper() + code[1:]):
            return None
    if member['choice'] and code == 'Quantity' and len(member['arms']) != 1:
        return None
    if not member['choice']:
        logical = el['path'].rsplit('.', 1)[-1]
        if (member['logical'] != logical or member['knownNames'] != [logical, '_' + logical]
                or len(member['arms']) != 1 or arms[0]['name'] != logical):
            return None
    if member['repeating'] != (base['max'] == '*'):
        return None
    # Bind the exact child reads that establish primitive pairing and lexical values.
    if code in CHILDREN:
        shape = arms[0]['shape']
        if shape is None:
            return None
        readers = {inherited['members'][i]['logical']: inherited['members'][i] for i in inherited['shapes'][shape]['children']}
        for name, child_code in CHILDREN[code].items():
            reader = readers.get(name)
            representation = 'object' if child_code in ('CodeableConcept', 'Coding') else 'primitive'
            if (not reader or reader['choice'] or reader['knownNames'] != [name, '_' + name]
                    or reader['repeating'] != (name in ('coding', 'profile')) or len(reader['arms']) != 1
                    or reader['arms'][0] != {'name': name, 'representation': representation, 'shape': None,
                                             'typeCode': child_code, 'wireKind': 'object' if representation == 'object'
                                             else 'number' if child_code == 'decimal' else 'string'}):
                return None
    return el, code


def ordinary_type_evidence(index, report):
    inherited = report['inheritedInvariantCoverage']
    snapshots = {tuple(p['identity']): p for p in report['snapshots']}
    nested = {tuple(p['identity']): p for p in report['nestedStructuralRuleCoverage']['profiles']}
    owners = existing_owners(report)
    binding = report['requiredBindingCoverage']
    rules = report['rules']
    cache = {}
    result = []
    for profile in inherited['profiles']:
        identity = tuple(profile['identity'])
        snapshot = snapshots[identity]
        elements = exact_elements(index.resources[(*identity, 'StructureDefinition')], identity, snapshot['type'])
        pending = (set(profile['unmappedRuleIDs']) & set(nested[identity]['unmappedRuleIDs'])) - owners[identity]
        effective = set(snapshot['snapshotRules'])
        if len(effective) != len(snapshot['snapshotRules']):
            raise ValueError(f'Duplicate ordinary type obligations: {identity}')
        by_element = {}
        for i in effective:
            by_element.setdefault(rules[i]['element'], []).append(i)
        fields = []
        seen = set()
        for field_index in profile['fieldIndexes']:
            field = inherited['fields'][field_index]
            if not field['checks']:
                continue
            witness_id = field['checks'][0]['ruleID']
            if witness_id not in effective:
                raise ValueError(f'Ordinary literal witness is not in snapshot: {identity} {witness_id}')
            witness = rules[witness_id]
            selected = selected_field(index, snapshot, elements, inherited, field, witness, binding, rules)
            if not selected:
                continue
            parent, code = selected
            if identity[0] not in cache:
                cache[identity[0]] = authority(index, identity[0])
            core = cache[identity[0]]
            children = CHILDREN.get(code, {})
            direct = [e for i, e in elements.items() if i.startswith(parent['id'] + '.') and i.count('.') == parent['id'].count('.') + 1]
            if any(e.get('min', 0) > 0 and e['id'].rsplit('.', 1)[-1] not in children for e in direct):
                continue
            # The literal shape must be compatible with each corresponding effective child.
            compatible = True
            for name, child_code in children.items():
                target = elements.get(parent['id'] + '.' + name)
                if target is None:
                    continue
                original = core[code][code + '.' + name]
                if not safe(target, original) or target.get('type') != original.get('type') or target.get('max') == '0':
                    compatible = False
                    break
            if not compatible:
                continue
            targets = [(parent, code, False)]
            if code in ('Identifier', 'Quantity'):
                for name, child_code in children.items():
                    if code == 'Identifier' and name == 'value':
                        continue  # Earlier inherited Identifier.value owner.
                    target = elements.get(parent['id'] + '.' + name)
                    if target and target.get('max') == '1' and not any(k in target for k in ('slicing', 'sliceName', 'sliceIsConstraining')):
                        targets.append((target, child_code, True))
            checks = []
            for target, target_code, child in targets:
                source_ids = by_element.get(target['id'], [])
                type_ids = [i for i in source_ids if rules[i]['kind'] == 'type']
                invariant_ids = [i for i in source_ids if rules[i]['kind'] == 'constraint' and rules[i]['value'].get('key') == 'ele-1']
                if len(type_ids) != 1 or len(invariant_ids) != 1:
                    continue
                for i in sorted(type_ids + invariant_ids):
                    rule = rules[i]
                    invariant = rule['kind'] == 'constraint' and rule['value'].get('key') == 'ele-1'
                    if i not in pending or not (invariant or rule['kind'] == 'type'):
                        continue
                    if (rule['path'] != target['path'] or (rule['kind'], rule['value']) not in list(element_rules(target))
                            or (invariant and not exact_witness('inherited', {'predicate': 'element'}, rule))
                            or (not invariant and rule['value'] != [{'code': target_code}])):
                        continue
                    if i in seen:
                        raise ValueError(f'Duplicate ordinary literal owner: {identity} {i}')
                    seen.add(i)
                    checks.append({'id': i, 'child': child, 'invariant': invariant, 'element': target['id']})
            if checks:
                fields.append({'field': field_index, 'kind': KINDS[code], 'element': parent['id'],
                               'witness': field['checks'][0]['ruleID'], 'checks': checks})
        if fields:
            result.append({'identity': list(identity), 'fields': sorted(fields, key=lambda f: f['field'])})
    return result


def ordinary_type_evidence_swift(roster, report, coverage_sha):
    rules = report['rules']
    prior = {}
    for family, table in (('structuralRuleCoverage', 'structuralFields'), ('nestedStructuralRuleCoverage', 'nestedStructuralFields'), ('inheritedInvariantCoverage', 'inheritedInvariantFields')):
        for field_index, field in enumerate(report[family]['fields']):
            for check_index, check in enumerate(field['checks']):
                prior.setdefault(check['ruleID'], f'{table}[{field_index}].checks[{check_index}].canonicalRule')
    lines = ['', 'extension GeneratedProfileValidation {',
             f'    static let ordinaryTypeCoverageSHA256 = "{coverage_sha}"']
    ids = sorted({c['id'] for p in roster for f in p['fields'] for c in f['checks']})
    if not ids:
        return '\n'.join(lines + ['    static let ordinaryTypeRules: [Int: String] = [:]',
                                   '    static let ordinaryTypePlans: [StructuralRuleEvaluator.OrdinaryTypePlan] = []',
                                   '    static let ordinaryTypeProfiles: [[String]: [Int: Int]] = [:]', '}', ''])
    lines.append('    static let ordinaryTypeRules: [Int: String] = [')
    lines.extend(f'        {i}: {prior.get(i) or canonical_json(canonical_json(rules[i]))},' for i in ids)
    def plan_key(field):
        return field['kind'], tuple((c['id'], c['child'], c['invariant']) for c in field['checks'])

    plans = sorted({plan_key(field) for p in roster for field in p['fields']})
    plan_ids = {plan: i for i, plan in enumerate(plans)}
    lines.extend(['    ]', '    static let ordinaryTypePlans: [StructuralRuleEvaluator.OrdinaryTypePlan] = ['])
    for kind, entries in plans:
        checks = ', '.join(f'.init(id: {i}, child: {str(child).lower()}, invariant: {str(invariant).lower()})'
                           for i, child, invariant in entries)
        lines.append(f'        .init(kind: .{kind}, checks: [{checks}]),')
    lines.extend(['    ]', '    static let ordinaryTypeProfiles: [[String]: [Int: Int]] = ['])
    for profile in roster:
        fields = ', '.join(f'{f["field"]}: {plan_ids[plan_key(f)]}' for f in profile['fields'])
        lines.append(f'        {canonical_json(profile["identity"])}: [{fields}],')
    return '\n'.join(lines + ['    ]', '}', ''])
