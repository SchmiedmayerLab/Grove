# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Bind exact Device literal shapes to existing populated aggregate and slice nodes."""

from generate_grove_fhir_empty_occurrence import exact_elements, safe, bounds, roster_digest, rows_digest
from generate_grove_fhir_inherited_invariants import CORE, core_definition
from generate_grove_fhir_nested_primitive_structural import PRIMITIVE_REGEX, existing_owners
from generate_grove_fhir_present_cardinality import exact_witness
from generate_grove_fhir_profile_validation import FHIR, RESOURCE_COPY_REVISION, canonical_json, element_rules
from generate_grove_fhir_active_provenance import core_reference, reference_initializer, require
from generate_grove_fhir_retraction_admission import fingerprint

DEVICE_CHILDREN = {'version': {'value': 'string', 'type': 'CodeableConcept'},
                   'deviceName': {'name': 'string', 'type': 'code'}}


def core_rows(index, source, code):
    resolved = core_definition(index, source, code)
    key = (CORE, FHIR + code, '4.0.1', 'StructureDefinition')
    if resolved is None or resolved[0] != key:
        raise ValueError(f'Device literal core authority differs: {source} {code}')
    resource = index.resources[key]
    kind = 'resource' if code == 'Device' else 'primitive-type' if code in ('string','code','boolean','uri') else 'complex-type'
    if resource.get('kind') != kind:
        raise ValueError(f'Device literal core kind differs: {source} {code}')
    return exact_elements(resource, key, code)


def exact_type(element, code, minimum, maximum):
    if (element.get('type') != [{'code': code}] or type(element.get('min')) is not int
            or element['min'] != minimum or element.get('max') != maximum
            or element.get('isModifier') is not False or 'contentReference' in element):
        raise ValueError(f'Device literal core shape differs: {element["id"]}')


def lexical_authority(index, source):
    for code, regex in {'string': PRIMITIVE_REGEX['string'], 'code': PRIMITIVE_REGEX['code'],
                        'boolean': PRIMITIVE_REGEX['boolean'], 'uri': r'\S*'}.items():
        elements = core_rows(index, source, code)
        value = elements[code + '.value']
        types = value.get('type', [])
        if len(types) != 1 or set(types[0]) != {'code', 'extension'}:
            raise ValueError(f'Device lexical backing type differs: {code}')
        expected = 'Boolean' if code == 'boolean' else 'String'
        extensions = types[0]['extension']
        if (types[0]['code'] != 'http://hl7.org/fhirpath/System.' + expected
                or {item['url']: item.get('valueString', item.get('valueUrl')) for item in extensions}
                != {FHIR + 'structuredefinition-fhir-type': ('string' if code == 'code' else code), FHIR + 'regex': regex}
                or len(extensions) != 2 or value.get('isModifier') is not False):
            raise ValueError(f'Device lexical regex differs: {code}')
    device = core_rows(index, source, 'Device')
    for field, children in DEVICE_CHILDREN.items():
        root = 'Device.' + field
        exact_type(device[root], 'BackboneElement', 0, '*')
        for name, code in children.items():
            exact_type(device[root + '.' + name], code, 0 if field == 'version' and name == 'type' else 1, '1')
    concept = core_rows(index, source, 'CodeableConcept')
    coding = core_rows(index, source, 'Coding')
    exact_type(concept['CodeableConcept.coding'], 'Coding', 0, '*')
    exact_type(concept['CodeableConcept.text'], 'string', 0, '1')
    for name, code in {'system':'uri', 'code':'code', 'display':'string', 'version':'string', 'userSelected':'boolean'}.items():
        exact_type(coding['Coding.' + name], code, 0, '1')
    # Refuse a changed or additional required core child even though the supported literal subset omits it.
    expected = {'Device.version': {'id','extension','modifierExtension','type','component','value'},
                'Device.deviceName': {'id','extension','modifierExtension','name','type'},
                'CodeableConcept': {'id','extension','coding','text'},
                'Coding': {'id','extension','system','version','code','display','userSelected'}}
    for prefix, fields in expected.items():
        elements = device if prefix.startswith('Device.') else concept if prefix == 'CodeableConcept' else coding
        direct = {key.rsplit('.',1)[-1]: element for key, element in elements.items()
                  if key.startswith(prefix+'.') and key.count('.') == prefix.count('.')+1}
        if set(direct) != fields or any(e['min'] != (1 if prefix == 'Device.deviceName' and field in ('name','type')
                  or prefix == 'Device.version' and field == 'value' else 0) for field,e in direct.items()):
            raise ValueError(f'Device literal core children differ: {prefix}')


def device_literal_evidence(index, report, projection):
    owners = existing_owners(report)
    snapshots = {tuple(p['identity']):p for p in report['snapshots']}
    inherited = {tuple(p['identity']):p for p in report['inheritedInvariantCoverage']['profiles']}
    nested = {tuple(p['identity']):p for p in report['nestedStructuralRuleCoverage']['profiles']}
    rules = report['rules']; result = []; sources = set()
    for profile in projection.profiles:
        identity = tuple(profile['identity']); snapshot = snapshots[identity]
        if snapshot['type'] != 'Device' or identity[0] == CORE:
            continue
        if identity[0] not in sources:
            lexical_authority(index, identity[0]); sources.add(identity[0])
        elements = exact_elements(index.resources[(*identity,'StructureDefinition')],identity,'Device')
        effective = set(snapshot['snapshotRules'])
        if len(effective) != len(snapshot['snapshotRules']):
            raise ValueError(f'Device literal duplicate obligations: {identity}')
        pending = (set(inherited[identity]['unmappedRuleIDs']) & set(nested[identity]['unmappedRuleIDs'])) - owners[identity]
        selected = []; seen = set()
        for element_id,node_index in projection.path_indexes[identity].items():
            parent = elements[element_id]; path = parent['path']
            if path not in ('Device.version','Device.deviceName'):
                continue
            kind = path.rsplit('.',1)[-1]; aggregate = elements[path]
            node = profile['nodes'][node_index]; step = projection.steps[node[1]]
            if (node[0] != 0 or step['member'] is None or step['backingValue'] or step['slice'] == -1
                    or not safe(parent,projection.original(identity[0],parent)) or not safe(aggregate,projection.original(identity[0],aggregate))
                    or tuple(step['selected']) != bounds(parent) or tuple(step['aggregate']) != bounds(aggregate)):
                continue
            member=projection.members[step['member']]
            if (member['logical']!=kind or member['choice'] or not member['repeating']
                    or member['arms']!=[{'name':kind,'wireKind':'object','representation':'object','typeCode':'BackboneElement'}]):
                raise ValueError(f'Device literal aggregate descriptor differs: {identity} {element_id}')
            # The restricted literal shape does not supply any additional required profile children.
            direct = [e for i,e in elements.items() if i.startswith(element_id+'.') and i.count('.') == element_id.count('.')+1]
            if any(e.get('min',0)>0 and e['id'].rsplit('.',1)[-1] not in DEVICE_CHILDREN[kind] for e in direct):
                continue
            candidates=[(element_id,'BackboneElement',False)] + [(element_id+'.'+name,code,True) for name,code in DEVICE_CHILDREN[kind].items()]
            checks=[]
            for target_id,code,child in candidates:
                target=elements.get(target_id)
                if (not target or target.get('type')!=[{'code':code}] or not safe(target,projection.original(identity[0],target))
                        or (child and (target.get('max')!='1' or any(k in target for k in ('slicing','sliceName','sliceIsConstraining'))))):
                    checks=[];break
                target_rules=[i for i in effective if rules[i]['element']==target_id and
                              (rules[i]['kind']=='type' or rules[i]['kind']=='constraint' and rules[i]['value'].get('key')=='ele-1')]
                if len(target_rules)!=2 or {rules[i]['kind'] for i in target_rules}!={'type','constraint'}:
                    raise ValueError(f'Device literal rules not unique: {identity} {target_id}')
                for rule_id in sorted(target_rules):
                    rule=rules[rule_id]; invariant=rule['kind']=='constraint'
                    if (rule['path']!=target['path'] or (rule['kind'],rule['value']) not in list(element_rules(target))
                            or (invariant and not exact_witness('inherited',{'predicate':'element'},rule))
                            or (not invariant and rule['value']!=[{'code':code}])):
                        raise ValueError(f'Device literal rule provenance differs: {identity} {target_id}')
                    if rule_id in pending:
                        checks.append({'id':rule_id,'child':child,'invariant':invariant,'element':target_id})
            if checks:
                if seen.intersection(c['id'] for c in checks):raise ValueError(f'Device literal duplicate owner: {identity}')
                seen.update(c['id'] for c in checks)
                selected.append({'node':node_index,'kind':kind,'element':element_id,'checks':checks})
        if selected:result.append({'identity':list(identity),'nodes':sorted(selected,key=lambda n:n['node'])})
    return result


def device_literal_evidence_swift(roster, report, projection, coverage_sha):
    prior={}
    for family,table in (('structuralRuleCoverage','structuralFields'),('nestedStructuralRuleCoverage','nestedStructuralFields'),('inheritedInvariantCoverage','inheritedInvariantFields')):
        for field_index,field in enumerate(report[family]['fields']):
            for check_index,check in enumerate(field['checks']):
                prior.setdefault(check['ruleID'],f'{table}[{field_index}].checks[{check_index}].canonicalRule')
    rules=sorted({c['id'] for p in roster for n in p['nodes'] for c in n['checks']})
    lines=['','extension GeneratedProfileValidation {',f'    static let deviceLiteralCoverageSHA256 = "{coverage_sha}"',
           f'    static let deviceLiteralEmptyRosterSHA256 = "{roster_digest(projection)}"',
           f'    static let deviceLiteralGuardedRosterSHA256 = "{rows_digest(projection.guarded_roster)}"']
    if not roster:return '\n'.join(lines+['    static let deviceLiteralRules: [Int: String] = [:]','    static let deviceLiteralProfiles: [[String]: [Int: StructuralRuleEvaluator.DeviceLiteralPlan]] = [:]','}',''])
    lines.append('    static let deviceLiteralRules: [Int: String] = [')
    for i in rules:lines.append(f'        {i}: {prior.get(i) or canonical_json(canonical_json(report["rules"][i]))},')
    lines.extend(['    ]','    static let deviceLiteralProfiles: [[String]: [Int: StructuralRuleEvaluator.DeviceLiteralPlan]] = ['])
    for p in roster:
        lines.append(f'        {canonical_json(p["identity"])}: [')
        for n in p['nodes']:
            checks=', '.join(f'.init(id: {c["id"]}, child: {str(c["child"]).lower()}, invariant: {str(c["invariant"]).lower()})' for c in n['checks'])
            lines.append(f'            {n["node"]}: .init(kind: .{n["kind"]}, checks: [{checks}]),')
        lines.append('        ],')
    return '\n'.join(lines+['    ]','}',''])


def device_identifier_copy_swift(coverage, protocol):
    """Project only the Identifier.type bindings owned by each exact Device claim."""
    prefix = ["", "extension GeneratedProfileValidation {"]
    declaration = "    static let deviceIdentifierCopies: [String: BundleWrittenEntryChecks.DeviceEvidencePlan]"
    policy = protocol.get("entryIdentity", {}).get("identifierTypeBinding", {})
    if "resourceCopies" not in policy:
        require(coverage["guideRevision"] != RESOURCE_COPY_REVISION, "missing Device copy policy")
        return "\n".join(prefix + [declaration + " = [:]", "}", ""])

    copies = policy["resourceCopies"]
    system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
    value_set = "http://hl7.org/fhir/ValueSet/identifier-type|4.0.1"
    require(coverage["guideRevision"] == RESOURCE_COPY_REVISION
            and copies["lifecycle"] == "active" and copies["entryKeyMatch"] == "exact-unextended-single-coding-identifier"
            and copies["locationsByRole"]["device-snapshot"] == [{"r4Element": "Device.identifier.type"}]
            and policy["r4Element"] == "Extension.value[x].type" and policy["strength"] == "extensible"
            and policy["valueSet"] == value_set and policy["codingSystem"] == protocol["codeSystems"]["identifierRole"] == system
            and policy["corePackageSHA256"] == coverage["packages"][CORE]["sha256"]
            and policy["noApplicableMember"]["device-snapshot"].strip(), "unexpected Device copy policy")

    path = "Device.identifier"
    sibling_patterns = {
        "appleBundleId": ("https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-identifier-type", "apple-bundle-id"),
        "physicalUnit": (system, "recording-device"),
        "localIdentifier": ("https://grovealliance.org/fhir/mobile/CodeSystem/grove-device-identifier-type", "device-local-identifier"),
    }
    owners = (
        ("healthkit", "healthkit-application-device", "applicationSnapshot", False, ("appleBundleId",)),
        ("mobile", "grove-application-device", "applicationSnapshot", True, ()),
        ("mobile", "grove-host-device", "snapshot", True, ()),
        ("mobile", "grove-recording-device", "snapshot", True, ("physicalUnit", "localIdentifier")),
    )
    lines = prefix + [declaration + " = ["]
    for package, profile, slice_name, include_unsliced, siblings in owners:
        canonical = f"https://grovealliance.org/fhir/{package}/StructureDefinition/{profile}"
        identity = [f"org.grovealliance.fhir.{package}#0.10.0", canonical, "0.10.0"]
        snapshot, = [row for row in coverage["snapshots"] if row["identity"] == identity]
        require(identity in coverage["guideProfiles"] and snapshot["type"] == "Device" and snapshot["snapshotPresent"],
                f"unexpected Device snapshot: {identity}")

        def rule(element, expected_path, kind):
            number, = [i for i in snapshot["snapshotRules"] if coverage["rules"][i]["element"] == element
                       and coverage["rules"][i]["kind"] == kind]
            row = coverage["rules"][number]
            require(row["path"] == expected_path and row["executionStatus"] == "unresolved"
                    and element not in snapshot["prohibitedElements"], f"unexpected Device rule: {identity} {element}")
            return number, row

        _, slicing = rule(path, path, "slicing")
        require(slicing["value"] == {"discriminator": [{"path": "type", "type": "pattern"}], "rules": "open"},
                f"unexpected Device Identifier slicing: {identity}")
        slice_types = {path + ":" + name + ".type" for name in (slice_name, *siblings)}
        actual_slice_types = {coverage["rules"][i]["element"] for i in snapshot["snapshotRules"]
                              if coverage["rules"][i]["element"].startswith(path + ":")
                              and coverage["rules"][i]["path"] == path + ".type"}
        require(actual_slice_types == slice_types, f"unexpected Device Identifier slices: {identity}")
        for name in (slice_name, *siblings):
            _, pattern = rule(path + ":" + name + ".type", path + ".type", "patternCodeableConcept")
            coding_system, code = (system, "device-snapshot") if name == slice_name else sibling_patterns[name]
            require(pattern["value"] == {"coding": [{"system": coding_system, "code": code}]},
                    f"unexpected Device Identifier discriminator: {identity} {name}")

        selected = path + ":" + slice_name + ".type"
        elements = (path + ".type", selected) if include_unsliced else (selected,)
        rules, references = [], []
        for element in elements:
            number, binding = rule(element, path + ".type", "binding")
            ref_id, ref = core_reference(coverage, snapshot, element, "binding", value_set, "ValueSet")
            require(binding["value"]["strength"] == "extensible" and binding["value"]["valueSet"] == value_set
                    and ref["executionStatus"] == "unresolved" and ref["availableCandidates"] == ref["candidates"],
                    f"unexpected Device Identifier binding: {identity} {element}")
            rules.append(f'.init(id: {number}, fingerprint: "{fingerprint(identity, "rule", binding)}")')
            references.append(reference_initializer(identity, ref_id, ref))
        lines.extend([
            f"        {canonical_json(canonical)}: .init(",
            f"            identity: {canonical_json(identity)},",
            f'            effectiveRuleCount: {len(snapshot["snapshotRules"])}, effectiveReferenceCount: {len(snapshot["references"])},',
            "            rules: [",
            *("                " + row + "," for row in rules),
            "            ], references: [",
            *("                " + row + "," for row in references),
            "            ]",
            "        ),",
        ])
    return "\n".join(lines + ["    ]", "}", ""])


def device_status_swift(coverage, coverage_sha):
    """Bind the populated status checks to the original assembler and host profile owners."""
    from generate_grove_fhir_profile_validation import RESOURCE_COPY_COVERAGE_SHA256
    lines = ["", "extension GeneratedProfileValidation {"]
    declaration = "    static let deviceStatusPlans: [String: BundleWrittenEntryChecks.DeviceEvidencePlan]"
    if coverage_sha != RESOURCE_COPY_COVERAGE_SHA256:
        return "\n".join(lines + [declaration + " = [:]", "}", ""])
    lines.append(declaration + " = [")
    owners = [[CORE, FHIR + "Device", "4.0.1"]]
    for package, name in (("healthkit", "healthkit-application-device"), ("mobile", "grove-application-device"),
                          ("mobile", "grove-host-device")):
        owners.append([f"org.grovealliance.fhir.{package}#0.10.0",
                       f"https://grovealliance.org/fhir/{package}/StructureDefinition/{name}", "0.10.0"])
    path = "Device.status"
    value_set = "http://hl7.org/fhir/ValueSet/device-status|4.0.1"
    for identity in owners:
        snapshot, = [s for s in coverage["snapshots"] if s["identity"] == identity]
        rules = {i: coverage["rules"][i] for i in snapshot["snapshotRules"] if coverage["rules"][i]["element"] == path}
        require(snapshot["type"] == "Device" and path not in snapshot["prohibitedElements"]
                and rules[2984]["value"]["strength"] == "required" and rules[2984]["value"]["valueSet"] == value_set
                and rules[2985]["value"]["key"] == "ele-1" and rules[2986]["value"] is True
                and rules[2988]["value"] == "1" and rules[2989]["value"] == 0
                and rules[2990]["value"] == [{"code": "code"}], f"unexpected Device status: {identity}")
        lines.extend([f"        {canonical_json(identity[1])}: .init(",
                      f"            identity: {canonical_json(identity)},",
                      f'            effectiveRuleCount: {len(snapshot["snapshotRules"])}, effectiveReferenceCount: {len(snapshot["references"])},',
                      "            rules: ["])
        for number in (2984, 2985, 2988, 2989, 2990):
            lines.append(f'                .init(id: {number}, fingerprint: "{fingerprint(identity, "rule", rules[number])}"),')
        lines.append("            ], references: [")
        for expected, relation, canonical, kind in ((816, "binding", value_set, "ValueSet"),
                                                     (817, "datatype", FHIR + "code", "StructureDefinition")):
            number, ref = core_reference(coverage, snapshot, path, relation, canonical, kind)
            require(number == expected and ref["executionStatus"] == "unresolved"
                    and ref["availableCandidates"] == ref["candidates"], f"unexpected Device status reference: {identity}")
            lines.append(f"                {reference_initializer(identity, number, ref)},")
        lines.extend(["            ]", "        ),"])
    return "\n".join(lines + ["    ]", "}", ""])
