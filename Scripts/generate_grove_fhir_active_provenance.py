# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Six effective conversion snapshots. Snapshot target alternatives and catalog direct claims are distinct."""
from generate_grove_fhir_profile_validation import (
    RESOURCE_COPY_COVERAGE_SHA256, RESOURCE_COPY_REVISION, REVISION, canonical_json, digest, required_imposed_profiles,
)
from generate_grove_fhir_heart_rate_admission import application_rows, profile_applications
from generate_grove_fhir_retraction_admission import fingerprint
from generate_grove_fhir_provenance_validation import AGENT_TYPES, ENTITY_ROLES, HEALTHKIT, PROVIDERS, RECORD_VERSION

BASE = {"mobile": "core", "sensor": "mobile", "providers": "sensor", "sensorkit": "sensor",
        "health-connect": "mobile", "healthkit": "mobile"}
HOSTED_CONVERSION_OWNERS = {
    ("org.grovealliance.fhir.healthkit#0.10.0", HEALTHKIT, "0.10.0"),
    ("org.grovealliance.fhir.providers#0.10.0", PROVIDERS, "0.10.0"),
}


def require(value, message):
    if not value:
        raise ValueError(message)


def mode_rows(coverage, catalog):
    snapshots = {tuple(s["identity"]): s for s in coverage["snapshots"]}
    active = [tuple(k) for k in coverage["guideProfiles"] if snapshots[tuple(k)]["type"] == "Provenance"
              and k[1].endswith("-conversion-provenance")]
    require(len(active) == 6 and all(k[2] == "0.10.0" for k in active), "active release identities")
    modes = {key[0].split("#")[0].split(".")[-1]: key for key in active}
    require(len(modes) == len(BASE) and modes.keys() == BASE.keys(), "active snapshot roster")
    core = ("hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/Provenance", "4.0.1")
    require(digest(canonical_json(catalog["adapterConversionProvenanceClaims"]).encode()) ==
            "b00aaf317228a75208063c8b4645fdb31033cde4dda05bbc8cd7f87b04d76dc9", "signed adapter claims")
    direct = {r["adapter"]: r for r in catalog["adapterConversionProvenanceClaims"]}
    require(len(direct) == len(catalog["adapterConversionProvenanceClaims"]) == 4
            and direct.keys() == BASE.keys() - {"mobile", "sensor"}, "machine adapter roster")
    rows = []
    for adapter, identity in sorted(modes.items()):
        snapshot = snapshots[identity]
        refs = [coverage["references"][i] for i in snapshot["references"]]
        base, = [r for r in refs if r["relation"] == "base" and r["element"] == "$profile"]
        parent = modes.get(BASE[adapter], core)
        require(base["resolution"] == "resolved" and base["candidates"] == [list(parent)]
                and required_imposed_profiles(identity, snapshots, coverage["references"]) == ([], []), "conversion base or imposed closure")
        rid, = [i for i in snapshot["snapshotRules"] if coverage["rules"][i]["element"] == "Provenance.target"
                and coverage["rules"][i]["kind"] == "type"]
        arm, = coverage["rules"][rid]["value"]
        targets = []
        for r in refs:
            if r["relation"] == "referenceTarget" and r["element"] == "Provenance.target":
                require(r["resolution"] == "resolved" and len(r["candidates"]) == 1, "unresolved target")
                key = tuple(r["candidates"][0])
                require(key[1] == r["canonical"] and snapshots[key]["snapshotPresent"], "target snapshot")
                targets.append((key, snapshots[key]["type"]))
        require(arm["code"] == "Reference" and sorted(arm["targetProfile"]) == sorted(k[1] for k, _ in targets), "target alternatives")
        direct_keys = []
        if adapter in direct:
            require(direct[adapter]["profile"] == identity[1], "conversion claim")
            for canonical in direct[adapter]["targetAdapterProfiles"]:
                key, = [k for k in snapshots if k[1] == canonical and list(k) in coverage["guideProfiles"]]
                require(snapshots[key]["type"] in {kind for _, kind in targets}, "direct target resource type")
                reachable, pending = set(), [key]
                while pending:
                    current = pending.pop()
                    if current in reachable:
                        continue
                    reachable.add(current)
                    for edge_id in snapshots[current]["references"]:
                        edge = coverage["references"][edge_id]
                        if edge["relation"] in {"base", "imposed"} and edge["applicability"] == "profile":
                            require(edge["resolution"] == "resolved" and len(edge["candidates"]) == 1, "target prerequisite")
                            pending.append(tuple(edge["candidates"][0]))
                require(reachable.intersection(k for k, _ in targets), "catalog target outside effective alternatives")
                direct_keys.append(key)
        rows.append(dict(identity=list(identity), base=list(parent), targetRule=rid, targets=targets, directTargets=direct_keys))
    return rows


def reference_roster_rows(coverage, identities):
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    lines = ["    static let activeConversionReferenceIDs: [[String]: [Int]] = ["]
    for identity in identities:
        references = snapshots[tuple(identity)]["references"]
        require(len(references) == len(set(references))
                and all(0 <= index < len(coverage["references"]) for index in references),
                "invalid active conversion reference roster")
        lines.append(f"        {canonical_json(identity)}: {canonical_json(sorted(references))},")
    return lines + ["    ]"]


def reference_initializer(identity, number, ref):
    canonical = canonical_json(ref["canonical"])
    digest = canonical_json(fingerprint(identity, "reference", ref))
    return f'.init(id: {number}, canonical: {canonical}, fingerprint: {digest}, resolution: "resolved")'


def non_modifier_rows(coverage, identities):
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    lines = ["    static let activeConversionNonModifierRuleIDs: [[String]: [Int]] = ["]
    for identity in identities:
        rules = snapshots[tuple(identity)]["snapshotRules"]
        ids = [number for number in sorted(rules) if coverage["rules"][number]["kind"] == "isModifier"
               and coverage["rules"][number]["value"] is False]
        lines.append(f"        {canonical_json(identity)}: {canonical_json(ids)},")
    return lines + ["    ]"]


def core_reference(coverage, snapshot, path, relation, canonical, kind):
    (number, reference), = [(number, coverage["references"][number]) for number in snapshot["references"]
                            if coverage["references"][number]["element"] == path
                            and coverage["references"][number]["relation"] == relation
                            and coverage["references"][number]["canonical"] == canonical]
    require(reference["applicability"] == "conditional" and reference["resolution"] == "resolved"
            and reference["resourceType"] == kind
            and reference["candidates"] == [["hl7.fhir.r4.core#4.0.1", canonical.split("|")[0], "4.0.1"]]
            and not reference["definitionConflicts"], f"unbound conversion reference: {path}")
    return number, reference


def time_reference_rows(coverage, applications, coverage_sha):
    """Project the literal offset-bearing primitive arms and their unused Period alternative."""
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    expected = {
        "Provenance.recorded": ("instant",),
        "Provenance.occurred[x]": ("Period", "dateTime"),
    }
    core = "http://hl7.org/fhir/StructureDefinition/"
    lines = ["    static let activeConversionTimeReferences: [[String]: BundleRuleEvidence.ConversionTimeReferences] = ["]
    owners = HOSTED_CONVERSION_OWNERS if coverage_sha == RESOURCE_COPY_COVERAGE_SHA256 else set()
    selected = set()
    for identity, _, rule_owners, *_ in applications:
        snapshot = snapshots[tuple(identity)]
        references = {}
        scoped = tuple(identity) in owners
        for path, types in expected.items():
            rule, = [coverage["rules"][number] for number in snapshot["snapshotRules"]
                     if coverage["rules"][number]["element"] == path and coverage["rules"][number]["kind"] == "type"]
            require(rule["path"] == path and sorted(rule["value"], key=lambda item: item["code"]) ==
                    [{"code": name} for name in types], "unexpected conversion timestamp types")
            for name in types:
                number, reference = core_reference(coverage, snapshot, path, "datatype", core + name, "StructureDefinition")
                if scoped:
                    require(number == {"Period": 463, "dateTime": 464, "instant": 468}[name]
                            and reference["executionStatus"] == "unresolved"
                            and reference["availableCandidates"] == reference["candidates"],
                            f"unexpected conversion time reference: {identity} {name}")
                references[name] = reference_initializer(identity, number, reference)
        lines.append(f"        {canonical_json(identity)}: .init(")
        lines.append(f"            recorded: {references['instant']},")
        lines.append(f"            occurredDateTime: {references['dateTime']},")
        lines.append(f"            occurredPeriod: {references['Period']}" + ("," if scoped else ""))
        if scoped:
            selected.add(tuple(identity))
            findings = []
            for field, number, path in (("occurred", 1546, "Provenance.occurred[x]"), ("recorded", 1552, "Provenance.recorded")):
                finding = occurrence_finding(coverage, snapshot, identity, number, path, "type",
                                             [{"code": code} for code in expected[path]], [], 1, rule_owners["unresolved"])
                findings.append(f"                {field}: " + finding.removesuffix(","))
            lines.extend(["            types: (", ",\n".join(findings), "            )"])
        lines.append("        ),")
    require(selected == owners, "unexpected conversion time type owners")
    return lines + ["    ]"]


def entity_role_reference_rows(coverage, identities):
    """Use the generated required membership check for the literal entity role references."""
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    binding = coverage["requiredBindingCoverage"]
    profiles = {tuple(profile["identity"]): profile for profile in binding["profiles"]}
    path = "Provenance.entity.role"
    lines = ["    static let activeConversionRoleReferences: [[String]: BundleRuleEvidence.ConversionRoleReferences] = ["]
    for identity in identities:
        snapshot = snapshots[tuple(identity)]
        rules = [(number, coverage["rules"][number]) for number in snapshot["snapshotRules"] if coverage["rules"][number]["element"] == path]
        (number, rule), = [(key, item) for key, item in rules if item["kind"] == "binding"]
        datatype, = [item for _, item in rules if item["kind"] == "type"]
        require(rule["path"] == datatype["path"] == path and datatype["value"] == [{"code": "code"}]
                and rule["value"]["strength"] == "required" and rule["value"]["valueSet"] == ENTITY_ROLES,
                "unexpected conversion role binding")
        field, = [binding["fields"][offset] for offset in profiles[tuple(identity)]["fieldIndexes"]
                  if binding["fields"][offset]["ruleID"] == number]
        require(field["nestedPrimitive"] == "provenanceRole" and field["name"] == "role"
                and field["kind"] == "code" and field["repeating"] is False, "unexpected conversion role membership plan")
        terminology = core_reference(coverage, snapshot, path, "binding", ENTITY_ROLES, "ValueSet")
        require(binding["tables"][field["table"]]["valueSet"]["identity"] == terminology[1]["candidates"][0],
                "conversion role binding table differs")
        code = core_reference(coverage, snapshot, path, "datatype", "http://hl7.org/fhir/StructureDefinition/code", "StructureDefinition")
        lines.append(f"        {canonical_json(identity)}: .init(")
        lines.append(f'            rule: .init(id: {number}, fingerprint: "{fingerprint(identity, "rule", rule)}"),')
        lines.append(f"            tableIndex: {field['table']},")
        lines.append(f"            binding: {reference_initializer(identity, *terminology)},")
        lines.append(f"            datatype: {reference_initializer(identity, *code)}")
        lines.append("        ),")
    return lines + ["    ]"]


def reference_absence_rows(coverage, identities):
    """Project direct R4 fields with a reviewed original owner shape."""
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    root = {"contained", "implicitRules", "language", "location", "modifierExtension", "policy", "reason", "signature", "text"}
    agent = {"extension", "modifierExtension", "onBehalfOf", "role"}
    paths = {f"Provenance.{member}": ("root", member, f"Provenance.{member}") for member in root}
    for member in agent:
        path = f"Provenance.agent.{member}"
        for owner in ("agent", "agent:assembler"):
            paths[f"Provenance.{owner}.{member}"] = ("agent", member, path)
    for owner, scope, members in (
        ("entity", "entity", ("extension", "modifierExtension")),
        ("entity.what", "entityWhat", ("display", "extension", "type")),
        ("entity.what.identifier", "entityIdentifier", ("assigner", "extension", "period", "use")),
    ):
        for member in members:
            path = f"Provenance.{owner}.{member}"
            paths[path] = (scope, member, path)

    lines = ["    static let activeConversionReferenceAbsenceGroups: [[String]: [BundleRuleEvidence.ReferenceAbsenceGroup]] = ["]
    for identity in identities:
        snapshot = snapshots[tuple(identity)]
        type_paths = {rule["element"]: rule["path"] for number in snapshot["snapshotRules"]
                      if (rule := coverage["rules"][number])["kind"] == "type"}
        groups = {}
        for number in sorted(snapshot["references"]):
            ref = coverage["references"][number]
            if (ref["element"] not in paths or ref["applicability"] != "conditional" or ref["resolution"] != "resolved"
                    or ref["relation"] not in {"datatype", "binding", "referenceTarget"}):
                continue
            scope, member, path = paths[ref["element"]]
            require(type_paths.get(ref["element"]) == path, "unexpected active Provenance reference field shape")
            groups.setdefault((scope, member), []).append((number, ref))
        lines.append(f"        {canonical_json(identity)}: [")
        for (scope, member), refs in sorted(groups.items()):
            lines.append(f"            .init(scope: .{scope}, member: {canonical_json(member)}, references: [")
            for number, ref in refs:
                lines.append(f"                {reference_initializer(identity, number, ref)},")
            lines.append("            ]),")
        lines.append("        ],")
    return lines + ["    ]"]


def populated_bound_rows(coverage, identities):
    """Bind the reviewed wire readers to each effective conversion snapshot."""
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    fields = {
        "extensions": ("extension", "extension", ("Extension",), "*"),
        "recordVersion": ("extension:recordVersion", "extension", ("Extension",), "1"),
        "occurred": ("occurred[x]", "occurred[x]", ("Period", "dateTime"), "1"),
        "agentWho": ("agent.who", "agent.who", ("Reference",), "1"),
        "assemblerType": ("agent:assembler.type", "agent.type", ("CodeableConcept",), "1"),
        "assemblerWho": ("agent:assembler.who", "agent.who", ("Reference",), "1"),
    }
    version_url = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-record-version"
    assembler_system = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
    lines = ["    static let activeConversionPopulatedBounds: [[String]: "
             "[ConversionProvenanceValidation.PopulatedField: [StructuralRuleEvaluator.Rule]]] = ["]
    for identity in identities:
        indexed = {}
        for number in snapshots[tuple(identity)]["snapshotRules"]:
            rule = coverage["rules"][number]
            indexed.setdefault((rule["element"], rule["kind"]), []).append((number, rule))

        def row(element, kind):
            (number, rule), = indexed[("Provenance." + element, kind)]
            return number, rule

        def exact_bound(rule, expected):
            value = rule["value"]
            return type(value) is type(expected) and value == expected

        def slices(parent):
            prefix = f"Provenance.{parent}:"
            return {element.removeprefix(prefix) for element, kind in indexed
                    if element.startswith(prefix) and kind in {"min", "max"} and "." not in element.removeprefix(prefix)}

        require(slices("extension") == {"recordVersion"} and slices("agent") == {"assembler"},
                "unexpected Provenance slice roster")
        require(row("extension", "slicing")[1]["value"] == {
                    "discriminator": [{"path": "url", "type": "value"}], "ordered": False, "rules": "open"}
                and row("extension:recordVersion", "type")[1]["value"] == [
                    {"code": "Extension", "profile": [version_url]}]
                and row("agent", "slicing")[1]["value"] == {
                    "discriminator": [{"path": "type", "type": "pattern"}], "rules": "open"}
                and row("agent:assembler.type", "patternCodeableConcept")[1]["value"] == {
                    "coding": [{"code": "assembler", "system": assembler_system}]},
                "unexpected Provenance discriminator")
        require(exact_bound(row("agent", "min")[1], 1) and exact_bound(row("agent", "max")[1], "*")
                and exact_bound(row("agent:assembler", "min")[1], 1)
                and exact_bound(row("agent:assembler", "max")[1], "1"), "unexpected Provenance agent bounds")

        lines.append(f"        {canonical_json(identity)}: [")
        for field, (element, path, codes, maximum) in fields.items():
            type_rule = row(element, "type")[1]
            path = "Provenance." + path
            require(type_rule["path"] == path and sorted(arm["code"] for arm in type_rule["value"]) == list(codes),
                    f"unexpected Provenance wire type: {element}")
            lines.append(f"            .{field}: [")
            for kind, expected in (("max", maximum), ("min", 1)):
                number, rule = row(element, kind)
                require(rule["path"] == path and exact_bound(rule, expected)
                        and rule["executionStatus"] == "unresolved", f"unexpected Provenance bound: {element}.{kind}")
                predicate = ".unboundedMaximum" if expected == "*" else f".{kind}imum({expected})"
                lines.append(f"                .init(id: {number}, canonicalRule: {canonical_json(canonical_json(rule))}, "
                             f"predicate: {predicate}),")
            lines.append("            ],")
        lines.append("        ],")
    return lines + ["    ]"]


def agent_shape_rows(coverage, applications):
    """Bind original agent occurrences to exact rules and core datatype edges."""
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    core = "http://hl7.org/fhir/StructureDefinition/"
    fields = (
        ("agent", "agent", "", "BackboneElement", 1577, 1583, 360),
        ("type", "agent.type", ".type", "CodeableConcept", 1602, 1606, 373),
        ("who", "agent.who", ".who", "Reference", 1613, 1617, 374),
        ("assembler", "agent:assembler", "", "BackboneElement", 1623, 1628, 381),
        ("assemblerType", "agent:assembler.type", ".type", "CodeableConcept", 1647, 1653, 394),
        ("assemblerWho", "agent:assembler.who", ".who", "Reference", 1660, 1665, 395),
    )
    targets = {
        "who": [core + name + "|4.0.1" for name in
                ("Practitioner", "PractitionerRole", "RelatedPerson", "Patient", "Device", "Organization")],
        "assemblerWho": ["https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device"],
    }
    invariant_plan = coverage["inheritedInvariantCoverage"]
    root = snapshots[("hl7.fhir.r4.core#4.0.1", core + "Provenance", "4.0.1")]
    element = snapshots[("hl7.fhir.r4.core#4.0.1", core + "Element", "4.0.1")]
    ele, = [coverage["rules"][i]["value"] for i in element["snapshotRules"]
            if coverage["rules"][i]["element"] == "Element" and coverage["rules"][i]["kind"] == "constraint"
            and coverage["rules"][i]["value"]["key"] == "ele-1"]
    require(ele["expression"] == "hasValue() or (children().count() > id.count())"
            and ele["severity"] == "error", "R4 Element invariant changed")
    ele = {**ele, "source": core + "Element"}

    def core_snapshot(name):
        snapshot = snapshots[("hl7.fhir.r4.core#4.0.1", core + name, "4.0.1")]
        require(snapshot["snapshotPresent"] and snapshot["type"] == name, f"missing R4 definition: {name}")
        return snapshot

    reference_constraints = [coverage["rules"][i]["value"] for i in core_snapshot("Reference")["snapshotRules"]
                             if coverage["rules"][i]["element"] == "Reference"
                             and coverage["rules"][i]["kind"] == "constraint"]
    local, = [item for item in reference_constraints if item["key"] == "ref-1"]
    require(local["expression"] == "reference.startsWith('#').not() or "
            "(reference.substring(1).trace('url') in %rootResource.contained.id.trace('ids'))"
            and local["severity"] == "error", "R4 Reference fragment invariant changed")

    for path, maximum, arm in (
        ("Provenance.agent", "*", {"code": "BackboneElement"}),
        ("Provenance.agent.type", "1", {"code": "CodeableConcept"}),
        ("Provenance.agent.who", "1", {"code": "Reference", "targetProfile": [v.split("|")[0] for v in targets["who"]]}),
        ("CodeableConcept.coding", "*", {"code": "Coding"}),
        ("Coding.system", "1", {"code": "uri"}),
        ("Coding.code", "1", {"code": "code"}),
        ("Coding.display", "1", {"code": "string"}),
        ("Reference.reference", "1", {"code": "string"}),
        ("Reference.type", "1", {"code": "uri"}),
    ):
        relevant = [coverage["rules"][i] for i in core_snapshot(path.split(".")[0])["snapshotRules"]
                    if coverage["rules"][i]["element"] == path and coverage["rules"][i]["kind"] in {"max", "type"}]
        require(len(relevant) == 2 and all(item["path"] == path for item in relevant)
                and {item["kind"]: item["value"] for item in relevant} == {"max": maximum, "type": [arm]},
                f"unexpected R4 agent wire field: {path}")

    shapes = {}
    for segment, datatype, children in (
        ("agent", "BackboneElement", ["id", "extension", "modifierExtension", "type", "role", "who", "onBehalfOf"]),
        ("type", "CodeableConcept", ["id", "extension", "coding", "text"]),
        ("who", "Reference", ["id", "extension", "reference", "type", "identifier", "display"]),
    ):
        def matches_shape(index):
            members = [invariant_plan["members"][i] for i in invariant_plan["shapes"][index]["children"]]
            return [member["logical"] for member in members] == children and (segment == "agent" or not members[1]["arms"])

        candidates = {
            arm["shape"] for member in invariant_plan["members"] if member["logical"] == segment
            and member["repeating"] == (segment == "agent")
            for arm in member["arms"] if arm["typeCode"] == datatype and arm["representation"] == "object"
            and arm["shape"] is not None and matches_shape(arm["shape"])
        }
        shape, = candidates
        shapes[datatype] = shape
        owner = root if segment == "agent" else core_snapshot(datatype)
        prefix = "Provenance.agent" if segment == "agent" else datatype
        require(owner["snapshotPresent"] and {prefix + "." + child for child in children} <=
                {coverage["rules"][i]["element"] for i in owner["snapshotRules"]}, "missing R4 shape")

    lines = ["    static let activeConversionAgentShapes: [[String]: ConversionProvenanceValidation.AgentShape] = ["]
    for identity, _, owners, *_ in applications:
        snapshot = snapshots[tuple(identity)]

        def rule(number, kind, owner, path, value):
            item = coverage["rules"][number]
            require(number in snapshot["snapshotRules"] and number in owners["unresolved"]
                    and item == {"element": owner, "path": path, "kind": kind, "value": value, "executionStatus": "unresolved"},
                    f"unexpected Provenance agent rule: {number}")
            return item

        def rule_identity(number, item):
            return f'.init(id: {number}, fingerprint: "{fingerprint(identity, "rule", item)}")'

        slicing = rule(1582, "slicing", "Provenance.agent", "Provenance.agent",
                       {"discriminator": [{"path": "type", "type": "pattern"}], "rules": "open"})
        lines.append(f"        {canonical_json(identity)}: .init(")
        lines.append(f"            slicing: {rule_identity(1582, slicing)},")
        for field, owner, suffix, datatype, inv_id, type_id, ref_id in fields:
            owner, path = "Provenance." + owner, "Provenance.agent" + suffix
            invariant = rule(inv_id, "constraint", owner, path, ele)
            arm = {"code": datatype}
            if field in targets:
                arm["targetProfile"] = targets[field]
            type_rule = rule(type_id, "type", owner, path, [arm])
            datatype_id, datatype_ref = core_reference(coverage, snapshot, owner, "datatype", core + datatype, "StructureDefinition")
            require(datatype_id == ref_id and datatype_ref["executionStatus"] == "unresolved", "wrong agent datatype edge")
            type_identity = "nil" if field in targets else rule_identity(type_id, type_rule)
            lines.extend([
                f"            {field}: .init(shape: {shapes[datatype]},",
                f"                invariant: .init(id: {inv_id}, canonicalRule: {canonical_json(canonical_json(invariant))}, predicate: .element),",
                f'                fingerprint: "{fingerprint(identity, "rule", invariant)}",',
                f"                type: {type_identity},",
                f"                datatype: {reference_initializer(identity, ref_id, datatype_ref)}",
                "            ),",
            ])
        lines.append("        ),")
    return lines + ["    ]"]


def occurrence_finding(coverage, snapshot, identity, number, path, kind, value, parents, count, owner_ids, *,
                       element=None, selected=False):
    item = coverage["rules"][number]
    require(number in snapshot["snapshotRules"] and number in owner_ids
            and item == {"element": element or path, "path": path, "kind": kind, "value": value, "executionStatus": "unresolved"},
            f"unexpected Provenance occurrence rule: {number}")
    rule = f'.init(id: {number}, fingerprint: "{fingerprint(identity, "rule", item)}")'
    selection = ", selectedOccurrenceIndices: [0]" if selected else ""
    return (f".init(rule: {rule}, passed: true, occurrenceCount: {count}, "
            f"parentIndices: {parents}, failedOccurrenceIndices: []{selection}),")


def logical_source_rows(coverage, applications):
    """Bind the supported literal Reference and Identifier proof to its snapshot."""
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    core = "http://hl7.org/fhir/StructureDefinition/"
    what = "Provenance.entity.what"
    identifier = what + ".identifier"
    role = {"coding": [{"system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role",
                        "code": "source-record"}]}
    kinds = [
        (1736, identifier, "type", [{"code": "Identifier"}], [0, 0]),
        (1761, identifier + ".type", "patternCodeableConcept", role, [0, 0, 0]),
        (1762, identifier + ".type", "type", [{"code": "CodeableConcept"}], [0, 0, 0]),
        (1768, identifier + ".system", "type", [{"code": "uri"}], [0, 0, 0]),
    ]
    prerequisites = [
        ("Provenance.entity", 1673, 1674, []),
        (what, 1704, 1705, [0]),
        (identifier, 1733, 1734, [0, 0]),
        (identifier + ".type", 1758, 1759, [0, 0, 0]),
        (identifier + ".system", 1765, 1766, [0, 0, 0]),
        (identifier + ".value", 1773, 1774, [0, 0, 0]),
    ]
    bounds = [(1722, what + ".reference", "max", "0", [0, 0], 0)]
    for path, maximum, minimum, parents in prerequisites:
        bounds += [(maximum, path, "max", "1", parents, 1), (minimum, path, "min", 1, parents, 1)]
    edges = [(435, what, "Reference"), (439, identifier, "Identifier"), (444, identifier + ".system", "uri"),
             (446, identifier + ".type", "CodeableConcept"), (449, identifier + ".value", "string")]
    lines = ["    static let activeConversionLogicalSources: [[String]: ConversionProvenanceValidation.OccurrencePlan] = ["]
    for identity, _, owners, *_ in applications:
        snapshot = snapshots[tuple(identity)]

        refs = []
        for expected, path, datatype in edges:
            number, ref = core_reference(coverage, snapshot, path, "datatype", core + datatype, "StructureDefinition")
            require(number == expected and ref["executionStatus"] == "unresolved", "unexpected logical source reference")
            refs.append(reference_initializer(identity, number, ref) + ",")
        lines.append(f"        {canonical_json(identity)}: .init(")
        lines.append("            prerequisites: [")
        lines.extend("                " + occurrence_finding(coverage, snapshot, identity, *row, owners["structural"] | owners["nested"]) for row in bounds)
        lines.extend(["            ], invariantPrerequisites: [], findings: ["])
        lines.extend("                " + occurrence_finding(coverage, snapshot, identity, *row, 1, owners["unresolved"]) for row in kinds)
        lines.append("            ], references: [")
        lines.extend("                " + ref for ref in refs)
        lines.extend(["            ]", "        ),"])
    return lines + ["    ]"]


def record_version_copy_policy(coverage, protocol):
    policy = protocol.get("entryIdentity", {}).get("identifierTypeBinding", {})
    if "resourceCopies" not in policy:
        require(coverage["guideRevision"] != RESOURCE_COPY_REVISION, "missing record-version copy policy")
        return None
    copies = policy["resourceCopies"]
    element = "Extension.value[x].type"
    core = "hl7.fhir.r4.core#4.0.1"
    system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
    value_set = "http://hl7.org/fhir/ValueSet/identifier-type|4.0.1"
    require(
        coverage["guideRevision"] == RESOURCE_COPY_REVISION
        and copies["lifecycle"] == "active"
        and copies["entryKeyMatch"] == "exact-unextended-single-coding-identifier"
        and copies["locationsByRole"]["record-version"] == [
            {"r4Element": "Provenance.extension.value[x].type", "extension": RECORD_VERSION}
        ]
        and policy["r4Element"] == element and policy["strength"] == "extensible"
        and policy["valueSet"] == value_set and policy["codingSystem"] == system
        and protocol["codeSystems"]["identifierRole"] == system
        and policy["corePackageSHA256"] == coverage["packages"][core]["sha256"]
        and policy["noApplicableMember"]["record-version"].strip(),
        "unexpected Provenance record-version copy policy",
    )
    return system, value_set


def record_version_copy_rows(coverage, snapshot, version, policy):
    system, value_set = policy
    element = "Extension.value[x].type"
    slice_element = "Provenance.extension:recordVersion"

    def rule(owner, element, path, kind):
        number, = [i for i in owner["snapshotRules"] if coverage["rules"][i]["element"] == element
                   and coverage["rules"][i]["kind"] == kind]
        item = coverage["rules"][number]
        require(item["path"] == path and item["executionStatus"] == "unresolved", f"unexpected copy rule: {element}")
        return number, item

    def edge(owner, element, relation, target, kind, canonical):
        number, = [i for i in owner["references"] if coverage["references"][i]["element"] == element
                   and coverage["references"][i]["relation"] == relation]
        item = coverage["references"][number]
        require(item["canonical"] == canonical and item["resourceType"] == kind
                and item["applicability"] == "conditional" and item["resolution"] == "resolved"
                and item["availableCandidates"] == item["candidates"] == [target]
                and not item["definitionConflicts"] and item["executionStatus"] == "unresolved",
                f"unexpected copy edge: {element}")
        return reference_initializer(owner["identity"], number, item)

    _, pattern = rule(version, element, element, "patternCodeableConcept")
    _, choice = rule(version, "Extension.value[x]", "Extension.value[x]", "type")
    binding_id, binding = rule(version, element, element, "binding")
    type_id, containing_type = rule(snapshot, slice_element, "Provenance.extension", "type")
    require(version["snapshotPresent"] and version["type"] == "Extension"
            and not {element, "Extension.value[x]"}.intersection(version["prohibitedElements"])
            and slice_element not in snapshot["prohibitedElements"]
            and pattern["value"] == {"coding": [{"system": system, "code": "record-version"}]}
            and choice["value"] == [{"code": "Identifier"}]
            and binding["value"]["strength"] == "extensible" and binding["value"]["valueSet"] == value_set
            and containing_type["value"] == [{"code": "Extension", "profile": [RECORD_VERSION]}],
            "unexpected record-version copy occurrence")
    binding_edge = edge(version, element, "binding",
                        ["hl7.fhir.r4.core#4.0.1", value_set.split("|")[0], "4.0.1"], "ValueSet", value_set)
    profile_edge = edge(snapshot, slice_element, "typeProfile", version["identity"], "StructureDefinition", RECORD_VERSION)

    def stamp(owner, number, item):
        return f'.init(id: {number}, fingerprint: "{fingerprint(owner["identity"], "rule", item)}")'

    return [
        "            ], identifierCopy: .init(",
        f'                extensionIdentity: {canonical_json(version["identity"])},',
        f"                bindingRule: {stamp(version, binding_id, binding)},",
        f"                bindingReference: {binding_edge},",
        f"                containingTypeRule: {stamp(snapshot, type_id, containing_type)},",
        f"                containingProfileReference: {profile_edge}",
        "            )",
    ]


def record_version_rows(coverage, applications, protocol):
    """Project the R4 Extension shape and URL discriminator, leaving the imposed profile open."""
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    core = "http://hl7.org/fhir/StructureDefinition/"
    path = "Provenance.extension"
    slice_element = path + ":recordVersion"

    def core_rules(owner, element):
        snapshot = snapshots[("hl7.fhir.r4.core#4.0.1", core + owner, "4.0.1")]
        return [coverage["rules"][i] for i in snapshot["snapshotRules"]
                if coverage["rules"][i]["element"] == element]

    def constraint(owner, key, expression):
        value, = [item["value"] for item in core_rules(owner, owner)
                  if item["kind"] == "constraint" and item["value"]["key"] == key]
        require(value["expression"] == expression and value["severity"] == "error", f"unexpected {key}")
        return {**value, "source": core + owner}

    url_rules = core_rules("Extension", "Extension.url")
    require({row["kind"]: row["value"] for row in url_rules if row["kind"] in {"min", "max", "type"}}
            == {"min": 1, "max": "1", "type": [{"code": "http://hl7.org/fhirpath/System.String",
                "extension": [{"url": core + "structuredefinition-fhir-type", "valueUrl": "uri"}]}]},
            "unexpected R4 Extension URL")
    require({"code": "Identifier"} in next(row["value"] for row in core_rules("Extension", "Extension.value[x]")
                                          if row["kind"] == "type"), "missing R4 Identifier choice")
    version_url = RECORD_VERSION
    copy_policy = record_version_copy_policy(coverage, protocol)
    version = snapshots[("org.grovealliance.fhir.mobile#0.10.0", version_url, "0.10.0")]
    require(any(coverage["rules"][i] == {
        "element": "Extension.url", "path": "Extension.url", "kind": "fixedUri",
        "value": version_url, "executionStatus": "unresolved",
    } for i in version["snapshotRules"]), "unexpected record-version discriminator")
    ele = constraint("Element", "ele-1", "hasValue() or (children().count() > id.count())")
    ext = constraint("Extension", "ext-1", "extension.exists() != value.exists()")
    lines = ["    static let activeConversionRecordVersions: [[String]: ConversionProvenanceValidation.OccurrencePlan] = ["]
    for identity, _, owners, *_ in applications:
        snapshot = snapshots[tuple(identity)]
        lines.extend([f"        {canonical_json(identity)}: .init(", "            prerequisites: ["])
        for number, element, kind, expected in (
            (1516, path, "max", "*"), (1517, path, "min", 1),
            (1524, slice_element, "max", "1"), (1525, slice_element, "min", 1),
        ):
            lines.append("                " + occurrence_finding(
                coverage, snapshot, identity, number, path, kind, expected, [], 1, owners["unresolved"], element=element
            ))
        lines.append("            ], invariantPrerequisites: [")
        for number, expected in ((1521, ele), (1522, ext)):
            item = coverage["rules"][number]
            require(number in snapshot["snapshotRules"] and number in owners["inherited"]
                    and item == {"element": slice_element, "path": path, "kind": "constraint", "value": expected,
                                 "executionStatus": "unresolved"}, f"unexpected record-version invariant: {number}")
            lines.append(f'                .init(rule: .init(id: {number}, fingerprint: "{fingerprint(identity, "rule", item)}"), '
                         "occurrenceIndices: [0], passed: true),")
        lines.append("            ], findings: [")
        for number, element, kind, expected in (
            (1518, path, "slicing", {"discriminator": [{"path": "url", "type": "value"}], "ordered": False, "rules": "open"}),
            (1519, path, "type", [{"code": "Extension"}]),
        ):
            lines.append("                " + occurrence_finding(
                coverage, snapshot, identity, number, path, kind, expected, [], 1, owners["unresolved"], element=element, selected=True
            ))
        lines.append("            ], references: [")
        for expected, element in ((453, path), (454, slice_element)):
            number, ref = core_reference(coverage, snapshot, element, "datatype", core + "Extension", "StructureDefinition")
            require(number == expected and ref["executionStatus"] == "unresolved", "unexpected record-version datatype edge")
            lines.append("                " + reference_initializer(identity, number, ref) + ",")
        if copy_policy is None:
            lines.append("            ]")
        else:
            lines.extend(record_version_copy_rows(coverage, snapshot, version, copy_policy))
        lines.append("        ),")
    return lines + ["    ]"]


def activity_rows(coverage, applications, coverage_sha):
    declaration = "    static let activeConversionActivities: [[String]: ConversionProvenanceValidation.OccurrencePlan] = "
    if coverage_sha != RESOURCE_COPY_COVERAGE_SHA256:
        return [declaration + "[:]"]
    root = "https://grovealliance.org/fhir/"
    owners = {
        ("org.grovealliance.fhir." + name + "#0.10.0", root + name + "/StructureDefinition/" + name + "-conversion-provenance", "0.10.0")
        for name in ("healthkit", "providers")
    }
    snapshots = {tuple(snapshot["identity"]): snapshot for snapshot in coverage["snapshots"]}
    path = "Provenance.activity"
    pattern = {"coding": [{"system": "http://terminology.hl7.org/CodeSystem/iso-21089-lifecycle", "code": "transform"}]}
    lines = [declaration + "["]
    selected = set()
    for identity, _, rule_owners, *_ in applications:
        owner = tuple(identity)
        if owner not in owners:
            continue
        snapshot = snapshots[owner]
        number, ref = core_reference(coverage, snapshot, path, "datatype",
                                     "http://hl7.org/fhir/StructureDefinition/CodeableConcept", "StructureDefinition")
        require(number == 359 and ref["executionStatus"] == "unresolved"
                and ref["availableCandidates"] == ref["candidates"]
                and 1569 in rule_owners["unresolved"] and 358 in snapshot["references"],
                f"unexpected Provenance activity obligations: {identity}")
        lines.extend([f"        {canonical_json(identity)}: .init(",
                      "            prerequisites: [], invariantPrerequisites: [], findings: ["])
        for rule_id, kind, value in ((1575, "patternCodeableConcept", pattern), (1576, "type", [{"code": "CodeableConcept"}])):
            lines.append("                " + occurrence_finding(
                coverage, snapshot, identity, rule_id, path, kind, value, [], 1, rule_owners["unresolved"]
            ))
        lines.extend(["            ], references: [", "                " + reference_initializer(identity, number, ref),
                      "            ]", "        ),"])
        selected.add(owner)
    require(selected == owners, "unexpected Provenance activity owners")
    return lines + ["    ]"]


def root_agent_binding_rows(coverage, applications, coverage_sha):
    declaration = "    static let activeConversionRootAgentBindings: [[String]: ConversionProvenanceValidation.RootAgentBindings] = "
    if coverage_sha != RESOURCE_COPY_COVERAGE_SHA256:
        return [declaration + "[:]"]
    owners = HOSTED_CONVERSION_OWNERS
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    lines = [declaration + "["]
    selected = set()
    for identity, _, rule_owners, *_ in applications:
        owner = tuple(identity)
        if owner not in owners:
            continue
        snapshot = snapshots[owner]
        lines.append(f"        {canonical_json(identity)}: .init(")
        for field, rule_id, ref_id, element in (
            ("aggregate", 1601, 372, "Provenance.agent.type"),
            ("slice", 1646, 393, "Provenance.agent:assembler.type"),
        ):
            rule = coverage["rules"][rule_id]
            number, ref = core_reference(coverage, snapshot, element, "binding", AGENT_TYPES, "ValueSet")
            require(rule_id in snapshot["snapshotRules"] and rule_id in rule_owners["unresolved"]
                    and rule["element"] == element and rule["path"] == "Provenance.agent.type"
                    and rule["kind"] == "binding" and rule["executionStatus"] == "unresolved"
                    and rule["value"]["strength"] == "extensible" and rule["value"]["valueSet"] == AGENT_TYPES
                    and number == ref_id and ref["executionStatus"] == "unresolved"
                    and ref["availableCandidates"] == ref["candidates"], f"unexpected root agent binding: {identity} {element}")
            lines.extend([
                f"            {field}: .init(",
                f'                rule: .init(id: {rule_id}, fingerprint: "{fingerprint(identity, "rule", rule)}"),',
                f"                reference: {reference_initializer(identity, number, ref)}",
                "            ),",
            ])
        # The aggregate Reference has six alternative targets. The Device edge stays open.
        who = "Provenance.agent.who"
        targets = [i for i in snapshot["references"] if coverage["references"][i]["element"] == who
                   and coverage["references"][i]["relation"] == "referenceTarget"]
        require(sorted(targets) == list(range(375, 381)) and 1617 in rule_owners["unresolved"], "agent target roster")
        lines.append("            nonDeviceTargets: [")
        for number, name in enumerate(("Device", "Organization", "Patient", "PractitionerRole", "Practitioner", "RelatedPerson"), 375):
            canonical = f"http://hl7.org/fhir/StructureDefinition/{name}|4.0.1"
            actual, ref = core_reference(coverage, snapshot, who, "referenceTarget", canonical, "StructureDefinition")
            require(actual == number and ref["availableCandidates"] == ref["candidates"]
                    and ref["executionStatus"] == ref["targetInstanceResolution"] == "unresolved", "agent target identity")
            if name != "Device":
                lines.append(f"                {reference_initializer(identity, number, ref)},")
        lines.append("            ]")
        lines.append("        ),")
        selected.add(owner)
    require(selected == owners, "unexpected root agent binding owners")
    return lines + ["    ]"]


def active_provenance_swift(coverage, catalog, opaque, presence, coverage_sha, protocol):
    require(coverage["guideRevision"] == REVISION and coverage["nativeAdmissionQualified"] is False
            and digest((canonical_json(coverage)+"\n").encode()) == coverage_sha, "active Provenance coverage pin")
    modes = mode_rows(coverage, catalog)
    apps = list(profile_applications(coverage, [m["identity"] for m in modes], "Provenance", opaque, presence))
    lines = ["", "extension GeneratedProfileValidation {", f'    static let activeConversionCoverage = "{coverage_sha}"',
             "    static let activeConversionApplications: [ProfileAdmissionEvaluator.Application] = [", *application_rows(apps),
             "    ]", "    static let activeConversionTargets: [[String]: ActiveConversionInspection.Targets] = ["]
    for mode, app in zip(modes, apps, strict=True):
        require(mode["identity"] == app[0] and mode["targetRule"] in app[2]["unresolved"], "target ownership")
        kinds = {tuple(s["identity"]): s["type"] for s in coverage["snapshots"]}
        claims = {}
        for k in [k for k, _ in mode["targets"]] + mode["directTargets"]:
            claims.setdefault(kinds[tuple(k)], set()).add(k[1])
        policies = ", ".join(canonical_json(t) + ": " + canonical_json(sorted(cs)) for t, cs in sorted(claims.items()))
        lines.append(f'        {canonical_json(mode["identity"])}: .init(rule: {mode["targetRule"]}, profiles: [{policies}]),')
    identities = [mode["identity"] for mode in modes]
    return "\n".join(lines + ["    ]", *reference_roster_rows(coverage, identities),
                              *non_modifier_rows(coverage, identities),
                              *reference_absence_rows(coverage, identities),
                              *populated_bound_rows(coverage, identities),
                              *agent_shape_rows(coverage, apps),
                              *logical_source_rows(coverage, apps),
                              *record_version_rows(coverage, apps, protocol),
                              *activity_rows(coverage, apps, coverage_sha),
                              *root_agent_binding_rows(coverage, apps, coverage_sha),
                              *time_reference_rows(coverage, apps, coverage_sha),
                              *entity_role_reference_rows(coverage, identities), "}", ""])
