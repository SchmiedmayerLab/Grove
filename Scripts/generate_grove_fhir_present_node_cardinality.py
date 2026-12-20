# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Project cardinalities from already checked, populated empty-witness nodes."""

from collections import defaultdict

from generate_grove_fhir_empty_occurrence import bounds, chain, exact_elements, safe
from generate_grove_fhir_nested_primitive_structural import existing_owners
from generate_grove_fhir_profile_validation import canonical_json, element_rules


def present_node_cardinality(index, report, projection, present, identifier_bounds):
    inherited = {tuple(p['identity']): p for p in report['inheritedInvariantCoverage']['profiles']}
    nested = {tuple(p['identity']): p for p in report['nestedStructuralRuleCoverage']['profiles']}
    snapshots = {tuple(p['identity']): p for p in report['snapshots']}
    rules, owners = report['rules'], existing_owners(report)
    for p in present:
        owners[tuple(p['identity'])].update(i for kind in ('direct', 'inherited') for ids in p[kind].values() for i in ids)
    for p in identifier_bounds:
        owners[tuple(p['identity'])].update(p['rules'])
    result = []
    for profile in projection.profiles:
        identity = tuple(profile['identity'])
        snapshot = snapshots[identity]
        pending = set(inherited[identity]['unmappedRuleIDs']) & set(nested[identity]['unmappedRuleIDs']) - owners[identity]
        effective = set(snapshot['snapshotRules'])
        if len(effective) != len(snapshot['snapshotRules']) or not pending <= effective:
            raise ValueError(f'present node residual differs: {identity}')
        elements = exact_elements(index.resources[(*identity, 'StructureDefinition')], identity, snapshot['type'])
        by_element = defaultdict(list)
        for i in effective:
            rule = rules[i]
            if rule['kind'] in ('min', 'max'):
                by_element[rule['element']].append(i)
        selected = []
        for element_id, node_index in projection.path_indexes[identity].items():
            if not by_element[element_id]:
                continue
            route = chain(element_id)
            if any(elements[name].get('base', {}).get('path') == 'Identifier.value' for name in route):
                continue
            if not all(safe(elements[name], projection.original(identity[0], elements[name])) for name in route):
                continue
            node = profile['nodes'][node_index]
            step = projection.steps[node[1]]
            if step['backingValue'] or step['slice'] == -1 or step['member'] is None:
                continue
            element = elements[element_id]
            if tuple(step['selected']) != bounds(element):
                raise ValueError(f'present node bound descriptor differs: {identity} {element_id}')
            aggregate = elements[element_id.rsplit(':', 1)[0]] if element.get('sliceName') else element
            if tuple(step['aggregate']) != bounds(aggregate):
                raise ValueError(f'present node aggregate descriptor differs: {identity} {element_id}')
            if len(by_element[element_id]) != 2 or {rules[i]['kind'] for i in by_element[element_id]} != {'min', 'max'}:
                raise ValueError(f'present node bound rules are not unique: {identity} {element_id}')
            ids = []
            for i in sorted(by_element[element_id]):
                rule = rules[i]
                if (rule['path'] != element['path'] or rule['value'] != element[rule['kind']]
                        or (rule['kind'], rule['value']) not in list(element_rules(element))):
                    raise ValueError(f'present node rule provenance differs: {identity} {element_id}')
                if i in pending:
                    ids.append(i)
            if ids:
                selected.append({'node': node_index, 'element': element_id, 'rules': ids,
                                 'existing': [i for i in node[2] if i in ids]})
        if selected:
            result.append({'identity': list(identity), 'nodes': sorted(selected, key=lambda row: row['node'])})
    return result


def encode_present_nodes(node_count, selected):
    import base64

    values = [node_count, len(selected)]
    for node in selected:
        extras = [i for i in node['rules'] if i not in node['existing']]
        values += [node['node'], len(extras), *extras]
    payload = bytearray()
    for value in values:
        if not 0 <= value <= 2147483647:
            raise ValueError('present node plan integer')
        while value >= 128:
            payload.append((value & 127) | 128)
            value >>= 7
        payload.append(value)
    return base64.b64encode(payload).decode()


def present_node_cardinality_swift(roster, report, projection, present, identifier_bounds, coverage_sha):
    from generate_grove_fhir_empty_occurrence import roster_digest, rows_digest

    profiles = {tuple(p['identity']): p for p in projection.profiles}
    extras = set()
    for profile in roster:
        for row in profile['nodes']:
            # An existing local bound bucket is reused verbatim; it is never generated again.
            existing = profiles[tuple(profile['identity'])]['nodes'][row['node']][2]
            if row['existing'] != existing:
                raise ValueError(f'partially owned present node bucket: {profile["identity"]} {row["node"]}')
            extras.update(set(row['rules']) - set(existing))
    present_ids = {i for p in present for kind in ('direct', 'inherited') for ids in p[kind].values() for i in ids}
    identifier_ids = {i for p in identifier_bounds for i in p['rules']}
    # Reuse canonical data already available through another exact typed descriptor.
    prior = {}
    for family, table in (('structuralRuleCoverage', 'structuralFields'), ('nestedStructuralRuleCoverage', 'nestedStructuralFields')):
        for field_index, field in enumerate(report[family]['fields']):
            for check_index, check in enumerate(field['checks']):
                prior.setdefault(check['ruleID'], f'{table}[{field_index}].checks[{check_index}].canonicalRule')
    additions = sorted(extras - projection.bound_rules.keys() - present_ids - identifier_ids)
    lines = ['', 'extension GeneratedProfileValidation {',
             f'    static let presentNodeCardinalityCoverageSHA256 = "{coverage_sha}"',
             f'    static let presentNodeCardinalityEmptyRosterSHA256 = "{roster_digest(projection)}"',
             f'    static let presentNodeCardinalityGuardedRosterSHA256 = "{rows_digest(projection.guarded_roster)}"']
    if additions:
        lines.append('    static let presentNodeAdditionalBoundRules: [Int: String] = [')
        for i in additions:
            value = prior.get(i) or canonical_json(canonical_json(report['rules'][i]))
            lines.append(f'        {i}: {value},')
        lines.append('    ]')
    else:
        lines.append('    static let presentNodeAdditionalBoundRules: [Int: String] = [:]')
    if roster:
        lines.append('    static let presentNodeCardinalityProfiles: [[String]: String] = [')
        for profile in roster:
            count = len(profiles[tuple(profile['identity'])]['nodes'])
            lines.append(f'        {canonical_json(profile["identity"])}: "{encode_present_nodes(count, profile["nodes"])}",')
        lines.append('    ]')
    else:
        lines.append('    static let presentNodeCardinalityProfiles: [[String]: String] = [:]')
    return '\n'.join(lines + ['}', ''])
