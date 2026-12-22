# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Compose the reviewed profile source projections over one verified inventory."""

import json

from generate_grove_fhir_profile_validation import REVISION, canonical_json, digest

CORE = "hl7.fhir.r4.core#4.0.1"
MOBILE = "org.grovealliance.fhir.mobile#0.10.0"
PRIOR_COVERAGE = "4332229810baafeda3359aeb05653a21d6d9ce41d5b836321a18b1e4f655a05a"
PRIOR_BUNDLE_CATALOG = "ddb659cc29201b364923d3a55f1c56c26713477b34ac27a335b1c83b82881f0d"
# Exact reviewed (profile, rule, appended field index) applications from the nested Extension proof.
NESTED_EXTENSION_APPLICATIONS = "5e9598540a557f85bbe099422f45084ebf4fe7b5d86407107a17ac77ea18d6dd"
# Exact direct Extension identities, reused root shape, checks, and residual obligations.
EXTENSION_ROOT_PLANS = "0830a893fe31ef48d4719a611ddfacb1937ed4c462e66d596c0b919fb2202df3"

# Exact generated full-guide predecessor, before the nested primitive type append.
FULL_COVERAGE = "9f316b01ef2f607aa245a5a6d76873fc30c63bd9003ab4e1a47bd4c028a91c57"
PRIMITIVE_COVERAGE = "8d07ab176c6468ea7751c2028a41762c345aa3604a7fd5fda8b5a13979a8fbd3"
FULL_BUNDLE_CATALOG = "11fbc354736aafdd4dcf08db2b36ec53fcd454a99e72a426228c03c8bbdd5931"
NESTED_PRIMITIVE_APPLICATIONS = "cf1261b03a0a01c16b30edd728dc9f5140b8fddb62a1cfedd619be7ce550867b"
NESTED_PRIMITIVE_FIELDS = "e43ad74512678d60992ee6c0ba026c10784bfe5efe5b9694915b70b5acad14f7"
COMBINED_COVERAGE = "87a3b141db56109d7b09080881350ad4aac900be00cfe7cf736f4b009f8e28d5"
NESTED_COMPLEX_APPLICATIONS = "01675dd5e1792c2f568cf240c197c1307c7c8bacca3e2be570d916ad4108e088"
NESTED_COMPLEX_FIELDS = "ad1515673de295146e3262f9413fe3836542bea607898dfe96d301343d5bee27"
DIRECT_PRIMITIVE_COVERAGE = "67bdca916b18137ecef79b6ddb65b8834f6cdb15656881f7ac72ab3d65323c5f"
DIRECT_PRIMITIVE_APPLICATIONS = "83738c4674d775b2cc8a22859c5046fedda12847f7b5d630257658178fa0f828"
DIRECT_PRIMITIVE_FIELDS = "d544b8808b580820abc34cb08625be59f8eca243c3defa30fb0de3f57ae8ef0a"
COMBINED_BUNDLE_CATALOG = "d3808f11617eed61f19fcfb36fb592340e0272f3be85efbf773b8f7733bf573b"
REQUIRED_BINDING_COVERAGE = "3acb7b1368ab1bbcaeda7935aac884d32b7b07fa825eef9f027e05dc5778f399"
REQUIRED_BINDING_APPLICATIONS = "a1635829b9311ca2b94624d05ebb015b3e49e01812c489cb0c104a0acd5d3437"
REQUIRED_BINDING_FIELDS = "e36295ac111e0be48af321a3e336fbab0ac7e51b82adbcf2374bf9bd7ef55885"
REQUIRED_BINDING_TABLES = "2efbcec8f60c6babce2c8ba72836e20d74fc84840e415f01e480e93ee819eeab"
REQUIRED_BINDING_OPTIONAL = "0e3b3553435a921402fd5d2cd63f7b540920304fd6011b342d5602d22dfb1e4b"
DIRECT_PRIMITIVE_BUNDLE_CATALOG = "4f8261fcf4e766c37003a16501e9d26fd63ce47c7259ccc3d5458a5db37743ee"


PREVIOUS_REVISION = "66a22f1f567b31d8dce43b14ddd4713c34cea135"
GUIDE_REPIN_COVERAGE = "abc3282750d790713f7e6c9b840608eabe3ed1ae9e2bdc65035a0d0bfc1c2c47"
EXACT_GUIDE_COVERAGE = "d89a2ce8ee26b67cbe2a479d4c1cabc0282a39445b604a96eb670c1ab0523f8e"
STUDY_CONDITION_COVERAGE = "a9f69dc2939aa27a359fc999b60cf4d5b829f5f560d2d1c84e2161cdc2f65a3b"
EXACT_PREDECESSOR_CATALOG = "83d0055d1294d9d0fe01633f7085b326bb0622e53b8b2481888a5f1bfc08edeb"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def admission_tables(index, roots, coverage, raw, archives, claims, protocol):
    from generate_grove_fhir_heart_rate_admission import admission_swift, projections
    from generate_grove_fhir_domain_containment import inventory_applications
    from generate_grove_fhir_clinical_admission import clinical_swift, recording_swift
    from generate_grove_fhir_questionnaire_admission import questionnaire_swift
    from generate_grove_fhir_study_admission import study_swift
    from generate_grove_fhir_adapter_resource_admission import adapter_resource_swift
    from generate_grove_fhir_observation_admission import observation_swift
    from generate_grove_fhir_active_provenance import active_provenance_swift
    from generate_grove_fhir_retraction_admission import retraction_swift

    require(raw == (canonical_json(coverage) + "\n").encode()
            and coverage["guideRevision"] == REVISION
            and coverage["nativeAdmissionQualified"] is False, "unbound full-guide coverage")
    coverage_sha = digest(raw)
    core, mobile = archives[CORE], archives[MOBILE]
    opaque, presence = projections(coverage, core, mobile)
    _, _, domain = inventory_applications(coverage, core, core.parent, REVISION)
    return "".join((
        admission_swift(coverage, coverage_sha, opaque, presence),
        clinical_swift(index, roots, coverage, claims, opaque, presence, domain, REVISION, coverage_sha),
        recording_swift(index, roots, coverage, claims, opaque, presence, REVISION, coverage_sha),
        questionnaire_swift(index, roots, coverage, claims, opaque, presence, domain, REVISION, coverage_sha),
        study_swift(index, roots, coverage, opaque, presence, domain, REVISION, coverage_sha),
        adapter_resource_swift(index, roots, coverage, claims, protocol, opaque, presence, coverage_sha=coverage_sha),
        observation_swift(coverage, coverage_sha, opaque, presence),
        active_provenance_swift(coverage, claims, opaque, presence, coverage_sha),
        exchange_envelope_swift(coverage, coverage_sha),
        retraction_swift(index, roots, coverage, protocol, opaque, presence, REVISION, coverage_sha),
    ))


def exchange_envelope_swift(coverage, coverage_sha):
    """Bind the original-entry evidence to the effective exchange Bundle snapshot."""
    from generate_grove_fhir_retraction_admission import fingerprint
    profile, = (row for row in coverage["snapshots"]
                if row["identity"][1] == "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle")
    identity = profile["identity"]
    require(profile["type"] == "Bundle" and profile["snapshotPresent"], "missing exact exchange Bundle snapshot")
    ele = ("ele-1", "hasValue() or (children().count() > id.count())", "error")
    ext = ("ext-1", "extension.exists() != value.exists()", "error")
    expected = {
        16850: ("Bundle.entry.extension", "max", "*"),
        16851: ("Bundle.entry.extension", "min", 1),
        16852: ("Bundle.entry.extension", "slicing", {
            "discriminator": [{"path": "url", "type": "value"}], "ordered": False, "rules": "open",
        }),
        16853: ("Bundle.entry.extension", "type", [{"code": "Extension"}]),
        16855: ("Bundle.entry.extension:entryKey", "constraint", ele),
        16856: ("Bundle.entry.extension:entryKey", "constraint", ext),
        16858: ("Bundle.entry.extension:entryKey", "max", "1"),
        16859: ("Bundle.entry.extension:entryKey", "min", 1),
        16869: ("Bundle.entry.link", "constraint", ele),
        16870: ("Bundle.entry.link", "contentReference", "http://hl7.org/fhir/StructureDefinition/Bundle#Bundle.link"),
        16872: ("Bundle.entry.link", "max", "*"),
        16873: ("Bundle.entry.link", "min", 0),
        16874: ("Bundle.entry.fullUrl", "constraint", ele),
    }
    rows = []
    for identifier, (path, kind, expected_value) in expected.items():
        require(identifier in profile["snapshotRules"], f"exchange Bundle rule is outside snapshot: {identifier}")
        rule = coverage["rules"][identifier]
        value = rule["value"]
        actual = tuple(value.get(key) for key in ("key", "expression", "severity")) if kind == "constraint" else value
        require((rule["element"], rule["kind"], actual) == (path, kind, expected_value),
                f"exchange Bundle rule changed: {identifier}")
        rows.append(f'        {identifier}: "{fingerprint(identity, "rule", rule)}",')
    rule_absence_rows = exchange_rule_absence_rows(coverage, profile)
    absence_rows = exchange_reference_absence_rows(coverage, profile)
    primitive_rows = exchange_primitive_reference_rows(coverage, profile)
    return "\n".join([
        "", "extension GeneratedProfileValidation {",
        f"    static let exchangeEnvelopeIdentity = {canonical_json(identity)}",
        f'    static let exchangeEnvelopeCoverageSHA256 = "{coverage_sha}"',
        "    static let exchangeEnvelopeFingerprints: [Int: String] = [", *rows, "    ]",
        "    static let exchangeRuleAbsenceGroups: [BundleRuleEvidence.RuleAbsenceGroup] = [",
        *rule_absence_rows, "    ]",
        "    static let exchangeReferenceAbsenceGroups: [BundleRuleEvidence.ReferenceAbsenceGroup] = [",
        *absence_rows, "    ]",
        "    static let exchangePrimitiveReferences: [BundleRuleEvidence.PrimitiveReferenceCheck] = [",
        *primitive_rows, "    ]", "}", "",
    ])


def exchange_rule_absence_rows(coverage, profile):
    """Attach rules only where the exact optional wire member or its parent is absent."""
    from generate_grove_fhir_retraction_admission import fingerprint

    expected = (
        ("root", "id", ((16716, "Bundle.id", "type"),)),
        ("root", "language", ((16728, "Bundle.language", "binding"),)),
        ("root", "link", ((16810, "Bundle.link.id", "type"),)),
        ("identifier", "id", ((16742, "Bundle.identifier.id", "type"),)),
        ("identifier", "extension", ((16748, "Bundle.identifier.extension", "slicing"),)),
        ("identifier", "type", ((16757, "Bundle.identifier.type", "binding"),)),
        ("identifier", "assigner", ((16782, "Bundle.identifier.assigner", "type"),)),
        ("entry", "id", ((16846, "Bundle.entry.id", "type"),)),
        ("entry", "search", ((16894, "Bundle.entry.search.id", "type"), (16908, "Bundle.entry.search.mode", "binding"))),
        ("entry", "request", ((16928, "Bundle.entry.request.id", "type"), (16942, "Bundle.entry.request.method", "binding"))),
        ("entry", "response", ((16982, "Bundle.entry.response.id", "type"),)),
    )
    lines = []
    snapshot_rules = set(profile["snapshotRules"])
    for scope, member, rules in expected:
        lines.append(f"        .init(scope: .{scope}, member: {canonical_json(member)}, rules: [")
        for identifier, path, kind in rules:
            rule = coverage["rules"][identifier]
            require(identifier in snapshot_rules and (rule["element"], rule["kind"]) == (path, kind),
                    f"exchange optional rule changed: {identifier}")
        identifiers = {identifier for identifier, _, _ in rules}
        if scope == "entry" and member in {"search", "request", "response"}:
            # The runtime checks that this entire branch is absent from every original entry.
            # Parent bounds, modifier declarations, and references have separate evidence.
            identifiers.update(exchange_entry_descendant_rules(coverage["rules"], snapshot_rules, member))
        for identifier in sorted(identifiers):
            rule = coverage["rules"][identifier]
            lines.append(f'            .init(id: {identifier}, fingerprint: "{fingerprint(profile["identity"], "rule", rule)}"),')
        lines.append("        ]),")
    return lines


def exchange_entry_descendant_rules(rules, snapshot_rules, member):
    path = f"Bundle.entry.{member}."
    definition = "http://hl7.org/fhir/StructureDefinition/"
    local_constraints = {
        ("ele-1", "hasValue() or (children().count() > id.count())", definition + "Element"),
        ("ext-1", "extension.exists() != value.exists()", definition + "Extension"),
    }
    descendants = set()
    for identifier in snapshot_rules:
        rule = rules[identifier]
        if not rule["element"].startswith(path):
            continue
        if rule["kind"] in {"min", "max", "type"}:
            descendants.add(identifier)
        elif rule["kind"] == "constraint":
            constraint = rule["value"]
            if (constraint["key"], constraint["expression"], constraint.get("source")) in local_constraints:
                descendants.add(identifier)
    return descendants


def exchange_reference_absence_rows(coverage, profile):
    """Assign conditional and prohibited references to an exact original JSON member."""
    from generate_grove_fhir_retraction_admission import fingerprint
    groups = {}
    root = {"implicitRules", "language", "link", "signature", "total"}
    identifier = {"assigner", "extension", "period", "system", "type", "use", "value"}
    entry = {"link", "modifierExtension", "request", "response", "search"}
    for number in profile["references"]:
        ref = coverage["references"][number]
        if ref["applicability"] not in {"conditional", "prohibited"} or ref["resolution"] != "resolved":
            continue
        path = ref["element"].split(".")
        require(path[0] == "Bundle" and len(path) >= 2, "unexpected exchange Bundle reference path")
        if path[1] in root or path == ["Bundle", "identifier"]:
            scope, field = "root", path[1]
        elif len(path) >= 3 and path[1] == "identifier" and path[2] in identifier:
            scope, field = "identifier", path[2]
        elif len(path) >= 3 and path[1] == "entry" and path[2] in entry:
            scope, field = "entry", path[2]
        else:
            continue
        groups.setdefault((scope, field), []).append((
            number, ref["canonical"], fingerprint(profile["identity"], "reference", ref)
        ))
    lines = []
    for (scope, field), refs in sorted(groups.items()):
        lines.append(f"        .init(scope: .{scope}, member: {canonical_json(field)}, references: [")
        for number, canonical, digest in refs:
            lines.append(f"            .init(id: {number}, canonical: {canonical_json(canonical)}, fingerprint: {canonical_json(digest)}, resolution: \"resolved\"),")
        lines.append("        ]),")
    return lines


def exchange_primitive_reference_rows(coverage, profile):
    """Tie each literal primitive to the exact pinned source rule and target."""
    from generate_grove_fhir_retraction_admission import fingerprint
    core = "http://hl7.org/fhir/"
    expected = (
        (4162, 16879, "Bundle.entry.fullUrl", "datatype", "StructureDefinition/uri", False, "uri"),
        (4211, 16795, "Bundle.timestamp", "datatype", "StructureDefinition/instant", False, "instant"),
        (4213, 16783, "Bundle.type", "binding", "ValueSet/bundle-type", True, None),
        (4214, 16789, "Bundle.type", "datatype", "StructureDefinition/code", False, "code"),
    )
    rows = []
    for reference_id, rule_id, element, relation, target, versioned, primitive in expected:
        require(reference_id in profile["references"] and rule_id in profile["snapshotRules"], "primitive reference outside Bundle snapshot")
        ref = coverage["references"][reference_id]
        canonical = core + target + ("|4.0.1" if versioned else "")
        require(ref["element"] == element and ref["relation"] == relation and ref["canonical"] == canonical
                and ref["applicability"] == "conditional" and ref["resolution"] == "resolved"
                and ref["candidates"] == [["hl7.fhir.r4.core#4.0.1", core + target, "4.0.1"]], "primitive reference changed")
        rule = coverage["rules"][rule_id]
        require(rule["element"] == rule["path"] == element, "primitive source rule path changed")
        if primitive:
            require(rule["kind"] == "type" and rule["value"] == [{"code": primitive}], "primitive datatype changed")
        else:
            require(rule["kind"] == "binding" and rule["value"].get("strength") == "required"
                    and rule["value"].get("valueSet") == canonical, "primitive binding changed")
        digest = fingerprint(profile["identity"], "reference", ref)
        scope = "entryFullURL" if element == "Bundle.entry.fullUrl" else "root"
        rows += [
            f"        .init(scope: .{scope}, member: {canonical_json(element.split('.')[-1])}, ruleID: {rule_id}, reference: .init(",
            f"            id: {reference_id}, canonical: {canonical_json(canonical)},",
            f"            fingerprint: {canonical_json(digest)}, resolution: \"resolved\"",
            "        )),",
        ]
    return rows


def check_extension(old, new, family, arrays, unmapped_key):
    previous, current = old[family], new[family]
    changing_metadata = set(arrays) | {"profiles", "scope", "counts", "excludedRuleCounts", "nestedExtensionApplications"}
    if family == "inheritedInvariantCoverage":
        changing_metadata.add("extensionRootProfiles")
    if family == "requiredBindingCoverage":
        changing_metadata.add("optionalAbsence")
    if family == "nestedStructuralRuleCoverage":
        changing_metadata.update({"primitiveTypeApplications", "complexCardinalityApplications", "directPrimitiveTypeApplications"})
    require({k: v for k, v in previous.items() if k not in changing_metadata} ==
            {k: v for k, v in current.items() if k not in changing_metadata}, f"{family} prior family metadata changed")
    for array in arrays:
        require(current[array][:len(previous[array])] == previous[array], f"existing {family} {array} changed")
    previous_profiles = {tuple(row["identity"]): row for row in previous["profiles"]}
    current_profiles = {tuple(row["identity"]): row for row in current["profiles"]}
    require(len(previous_profiles) == len(previous["profiles"])
            and len(current_profiles) == len(current["profiles"])
            and previous_profiles.keys() == current_profiles.keys(), f"{family} profile roster changed")
    additions = []
    used_fields = set()
    for identity, prior in previous_profiles.items():
        profile = current_profiles[identity]
        ignored = {"fieldIndexes", unmapped_key}
        require({k: v for k, v in prior.items() if k not in ignored} ==
                {k: v for k, v in profile.items() if k not in ignored}, f"{family} profile metadata changed: {identity}")
        indexes = profile["fieldIndexes"]
        prior_indexes = prior["fieldIndexes"]
        require(indexes[:len(prior_indexes)] == prior_indexes and len(set(indexes)) == len(indexes),
                f"{family} existing occurrence indexes changed: {identity}")
        appended = indexes[len(prior_indexes):]
        require(all(len(previous["fields"]) <= i < len(current["fields"]) for i in appended),
                f"{family} unexpected reused field: {identity}")
        used_fields.update(appended)
        mapped = set()
        for i in appended:
            field = current["fields"][i]
            ids = [field["ruleID"]] if unmapped_key == "unmapped" else [check["ruleID"] for check in field["checks"]]
            for rule_id in ids:
                require(rule_id not in mapped, f"{family} duplicate application: {identity} {rule_id}")
                mapped.add(rule_id)
                additions.append((identity, rule_id, i, field))
        before = prior[unmapped_key]
        after = profile[unmapped_key]
        rule_id = (lambda entry: entry["ruleID"]) if unmapped_key == "unmapped" else (lambda entry: entry)
        retained = [entry for entry in before if rule_id(entry) not in mapped]
        require(mapped <= {rule_id(entry) for entry in before}
                and [rule_id(entry) for entry in after] == [rule_id(entry) for entry in retained],
                f"{family} unresolved ownership changed: {identity}")
        if unmapped_key == "unmapped":
            from generate_grove_fhir_required_bindings import PLAN_ACTION_CODE_BINDINGS
            for prior_entry, entry in zip(retained, after, strict=True):
                if prior_entry != entry:
                    path = new["rules"][rule_id(entry)]["element"]
                    require(path in PLAN_ACTION_CODE_BINDINGS or path == "DocumentReference.relatesTo.code",
                            f"unrelated unresolved binding diagnostic changed: {identity} {path}")
    require(used_fields == set(range(len(previous["fields"]), len(current["fields"]))),
            f"{family} has an unused appended field")
    if "tables" in arrays:
        tables = {field["table"] for field in current["fields"]}
        require(all(isinstance(i, int) and 0 <= i < len(current["tables"]) for i in tables)
                and set(range(len(previous["tables"]), len(current["tables"]))) <= tables,
                f"{family} has an unused or invalid appended table")
    return additions


def verify_extension_roots(inherited):
    plans = inherited.get("extensionRootProfiles", [])
    require(digest(canonical_json(plans).encode()) == EXTENSION_ROOT_PLANS,
            "reviewed direct Extension root application or unresolved inventory changed")


def verify_nested_primitive_append(prior_raw, current_raw):
    from collections import defaultdict
    from generate_grove_fhir_nested_primitive_structural import existing_owners, PRIMITIVE_SCOPE, PRIMITIVE_TYPES
    require(digest(prior_raw) == FULL_COVERAGE, "unexpected full-guide primitive predecessor")
    require(digest(current_raw) == PRIMITIVE_COVERAGE, "unexpected primitive successor coverage")
    old, new = json.loads(prior_raw), json.loads(current_raw)
    require(current_raw == (canonical_json(new) + "\n").encode(), "noncanonical primitive successor")
    changing = {"nestedStructuralRuleCoverage", "inheritedInvariantCoverage"}
    require({k: v for k, v in old.items() if k not in changing} == {k: v for k, v in new.items() if k not in changing},
            "raw or unrelated coverage changed in primitive successor")
    prior, current = old["nestedStructuralRuleCoverage"], new["nestedStructuralRuleCoverage"]
    ignored = {"fields", "profiles", "primitiveTypeApplications", "scope"}
    require(current.get("scope") == prior["scope"] + PRIMITIVE_SCOPE, "primitive structural scope changed")
    require({k: v for k, v in prior.items() if k not in ignored} == {k: v for k, v in current.items() if k not in ignored},
            "nested structural metadata changed")
    appended = check_extension(old, new, "nestedStructuralRuleCoverage", ("fields",), "unmappedRuleIDs")
    require(len(appended) == current.get("primitiveTypeApplications") == 602
            and len(current["fields"]) == len(prior["fields"]) + 132
            and digest(canonical_json(current["fields"][len(prior["fields"]):]).encode()) == NESTED_PRIMITIVE_FIELDS
            and digest(canonical_json(sorted((identity, rule_id, index) for identity, rule_id, index, _ in appended)).encode()) == NESTED_PRIMITIVE_APPLICATIONS,
            "unreviewed nested primitive identities, fields or count")
    owners = existing_owners(old)
    mapped = defaultdict(set)
    for identity, rule_id, _, field in appended:
        rule = old["rules"][rule_id]
        check, = field["checks"]
        require(rule_id not in owners[identity] and rule["kind"] == "type" and rule["element"] == rule["path"]
                and check["predicate"] == "primitiveType" and check["value"] in PRIMITIVE_TYPES
                and rule["value"] == [{"code": check["value"]}], "new primitive owner disagrees with raw rule")
        mapped[identity].add(rule_id)
    before, after = old["inheritedInvariantCoverage"], new["inheritedInvariantCoverage"]
    require({k: v for k, v in before.items() if k != "profiles"} == {k: v for k, v in after.items() if k != "profiles"},
            "existing inherited tables or direct Extension rules changed")
    require(len(before["profiles"]) == len(after["profiles"]), "inherited profile count changed")
    for former, updated in zip(before["profiles"], after["profiles"], strict=True):
        expected = dict(former, unmappedRuleIDs=sorted(set(former["unmappedRuleIDs"]) - mapped[tuple(former["identity"])]))
        require(updated == expected, "inherited ownership changed beyond new primitive rules")
    from generate_opaque_identifier_plans import plans
    require(plans(old) == plans(new), "opaque predicate ownership changed")


def verify_nested_complex_append(prior_raw, current_raw):
    from collections import defaultdict
    from generate_grove_fhir_nested_complex_cardinality import existing_owners, COMPLEX_SCOPE
    require(digest(prior_raw) == PRIMITIVE_COVERAGE, "unexpected primitive cardinality predecessor")
    require(digest(current_raw) == COMBINED_COVERAGE, "unexpected combined successor coverage")
    old, new = json.loads(prior_raw), json.loads(current_raw)
    require(current_raw == (canonical_json(new) + "\n").encode(), "noncanonical complex cardinality successor")
    changing = {"nestedStructuralRuleCoverage", "inheritedInvariantCoverage"}
    require({k: v for k, v in old.items() if k not in changing} == {k: v for k, v in new.items() if k not in changing},
            "raw or unrelated coverage changed in complex cardinality successor")
    prior, current = old["nestedStructuralRuleCoverage"], new["nestedStructuralRuleCoverage"]
    ignored = {"fields", "profiles", "complexCardinalityApplications", "scope"}
    require(current.get("scope") == prior["scope"] + COMPLEX_SCOPE, "complex cardinality structural scope changed")
    require({k: v for k, v in prior.items() if k not in ignored} == {k: v for k, v in current.items() if k not in ignored},
            "nested structural metadata changed")
    appended = check_extension(old, new, "nestedStructuralRuleCoverage", ("fields",), "unmappedRuleIDs")
    require(len(appended) == current.get("complexCardinalityApplications") == 271
            and len(current["fields"]) == len(prior["fields"]) + 6
            and digest(canonical_json(current["fields"][len(prior["fields"]):]).encode()) == NESTED_COMPLEX_FIELDS
            and digest(canonical_json(sorted((identity, rule_id, index) for identity, rule_id, index, _ in appended)).encode()) == NESTED_COMPLEX_APPLICATIONS,
            "unreviewed nested complex cardinality identities, fields or count")
    owners = existing_owners(old)
    mapped = defaultdict(set)
    for identity, rule_id, _, field in appended:
        rule = old["rules"][rule_id]
        check = next(check for check in field["checks"] if check["ruleID"] == rule_id)
        kind = rule["kind"]
        require(rule_id not in owners[identity] and rule["element"] == rule["path"]
                and ((kind == "min" and check["predicate"] == "minimum" and rule["value"] == check["bound"]
                      and check["bound"] > 0)
                     or (kind == "max" and check["predicate"] == "maximum" and rule["value"] == str(check["bound"]))),
                "new complex cardinality owner disagrees with raw rule")
        mapped[identity].add(rule_id)
    before, after = old["inheritedInvariantCoverage"], new["inheritedInvariantCoverage"]
    require({k: v for k, v in before.items() if k != "profiles"} == {k: v for k, v in after.items() if k != "profiles"},
            "existing inherited tables or direct Extension rules changed")
    require(len(before["profiles"]) == len(after["profiles"]), "inherited profile count changed")
    for former, updated in zip(before["profiles"], after["profiles"], strict=True):
        expected = dict(former, unmappedRuleIDs=sorted(set(former["unmappedRuleIDs"]) - mapped[tuple(former["identity"])]))
        require(updated == expected, "inherited ownership changed beyond new complex cardinality rules")
    from generate_opaque_identifier_plans import plans
    require(plans(old) == plans(new), "opaque predicate ownership changed")



def verify_combined_nested_append(prior_raw, current_raw):
    """Replay both exact append transitions without publishing an intermediate coverage artifact."""
    from generate_grove_fhir_nested_complex_cardinality import COMPLEX_SCOPE
    require(digest(current_raw) == COMBINED_COVERAGE, "unexpected combined coverage")
    intermediate = json.loads(current_raw)
    nested = intermediate["nestedStructuralRuleCoverage"]
    fields = nested["fields"]
    cutoff = len(fields) - 6
    require(cutoff == 525 and nested.pop("complexCardinalityApplications") == 271
            and nested["scope"].endswith(COMPLEX_SCOPE), "combined cardinality suffix differs")
    nested["scope"] = nested["scope"].removesuffix(COMPLEX_SCOPE)
    mapped = {}
    for profile in nested["profiles"]:
        added = [i for i in profile["fieldIndexes"] if i >= cutoff]
        rules = {check["ruleID"] for i in added for check in fields[i]["checks"]}
        mapped[tuple(profile["identity"])] = rules
        profile["fieldIndexes"] = [i for i in profile["fieldIndexes"] if i < cutoff]
        profile["unmappedRuleIDs"] = sorted(set(profile["unmappedRuleIDs"]) | rules)
    nested["fields"] = fields[:cutoff]
    for profile in intermediate["inheritedInvariantCoverage"]["profiles"]:
        profile["unmappedRuleIDs"] = sorted(set(profile["unmappedRuleIDs"]) | mapped[tuple(profile["identity"])])
    primitive_raw = (canonical_json(intermediate) + "\n").encode()
    verify_nested_primitive_append(prior_raw, primitive_raw)
    verify_nested_complex_append(primitive_raw, current_raw)


def verify_direct_primitive_append(prior_raw, current_raw):
    from collections import defaultdict
    from generate_grove_fhir_nested_primitive_structural import existing_owners, DIRECT_PRIMITIVE_SCOPE, PRIMITIVE_TYPES
    require(digest(prior_raw) == COMBINED_COVERAGE and digest(current_raw) == DIRECT_PRIMITIVE_COVERAGE,
            "unexpected direct primitive coverage transition")
    old, new = json.loads(prior_raw), json.loads(current_raw)
    require(current_raw == (canonical_json(new) + "\n").encode(), "noncanonical direct primitive successor")
    changing = {"nestedStructuralRuleCoverage", "inheritedInvariantCoverage"}
    require({k: v for k, v in old.items() if k not in changing} == {k: v for k, v in new.items() if k not in changing},
            "raw or unrelated coverage changed")
    prior, current = old["nestedStructuralRuleCoverage"], new["nestedStructuralRuleCoverage"]
    ignored = {"fields", "profiles", "directPrimitiveTypeApplications", "scope"}
    require(current["scope"] == prior["scope"] + DIRECT_PRIMITIVE_SCOPE
            and {k: v for k, v in prior.items() if k not in ignored} == {k: v for k, v in current.items() if k not in ignored},
            "direct primitive scope or metadata changed")
    appended = check_extension(old, new, "nestedStructuralRuleCoverage", ("fields",), "unmappedRuleIDs")
    require(len(appended) == current.get("directPrimitiveTypeApplications") == 742
            and len({identity for identity, _, _, _ in appended}) == 305
            and len(prior["fields"]) == 531 and len(current["fields"]) == 599
            and digest(canonical_json(current["fields"][531:]).encode()) == DIRECT_PRIMITIVE_FIELDS
            and digest(canonical_json(sorted((identity, rule_id, index) for identity, rule_id, index, _ in appended)).encode()) == DIRECT_PRIMITIVE_APPLICATIONS,
            "unreviewed direct primitive identities, fields or count")
    owners = existing_owners(old)
    mapped = defaultdict(set)
    snapshots = {tuple(row["identity"]): row for row in old["snapshots"]}
    for identity, rule_id, index, field in appended:
        rule = old["rules"][rule_id]
        check, = field["checks"]
        require(index >= 531 and field["parents"] == [] and rule_id not in owners[identity]
                and rule["kind"] == "type" and rule["element"] == rule["path"] == snapshots[identity]["type"] + "." + field["field"]
                and check["predicate"] == "primitiveType" and check["value"] in PRIMITIVE_TYPES
                and rule["value"] == [{"code": check["value"]}] and rule_id in snapshots[identity]["snapshotRules"],
                "new direct primitive owner disagrees with raw rule")
        mapped[identity].add(rule_id)
    before, after = old["inheritedInvariantCoverage"], new["inheritedInvariantCoverage"]
    require({k: v for k, v in before.items() if k != "profiles"} == {k: v for k, v in after.items() if k != "profiles"}
            and len(before["profiles"]) == len(after["profiles"]), "existing inherited inventory changed")
    for former, updated in zip(before["profiles"], after["profiles"], strict=True):
        require(mapped[tuple(former["identity"])] <= set(former["unmappedRuleIDs"]), "direct primitive was already owned")
        expected = dict(former, unmappedRuleIDs=sorted(set(former["unmappedRuleIDs"]) - mapped[tuple(former["identity"])]))
        require(updated == expected, "inherited ownership changed beyond new direct primitive rules")
    from generate_opaque_identifier_plans import plans
    require(plans(old) == plans(new), "opaque predicate ownership changed")


def verify_required_binding_append(prior_raw, current_raw):
    from collections import Counter
    require(digest(prior_raw) == DIRECT_PRIMITIVE_COVERAGE and digest(current_raw) == REQUIRED_BINDING_COVERAGE,
            "unexpected required binding applicability transition")
    old, new = json.loads(prior_raw), json.loads(current_raw)
    require(current_raw == (canonical_json(new)+"\n").encode(), "noncanonical required binding coverage")
    family = "requiredBindingCoverage"
    require({k:v for k,v in old.items() if k != family} == {k:v for k,v in new.items() if k != family}, "unrelated inventory changed")
    prior, current = old[family], new[family]
    appended = check_extension(old,new,family,("fields","tables"),"unmapped")
    require(len(prior["fields"]) == 144 and len(current["fields"]) == 150
            and len(prior["tables"]) == 85 and len(current["tables"]) == 88
            and digest(canonical_json(current["fields"][144:]).encode()) == REQUIRED_BINDING_FIELDS
            and digest(canonical_json(current["tables"][85:]).encode()) == REQUIRED_BINDING_TABLES
            and digest(canonical_json(sorted((identity,rule_id,index) for identity,rule_id,index,_ in appended)).encode()) == REQUIRED_BINDING_APPLICATIONS
            and digest(canonical_json(current["optionalAbsence"]).encode()) == REQUIRED_BINDING_OPTIONAL,
            "unreviewed binding selectors, membership or applicability")
    require(Counter(rule_id for _,rule_id,_,_ in appended) == {2978:5,3056:5,3091:2,1694:8,1748:7,16750:2}
            and all(index >= 144 and field.get("nestedPrimitive") and (rule_id not in {1748,16750} or field["table"] == 30)
                    for _,rule_id,index,field in appended), "nested binding rule or identifier table changed")
    counts, identities = Counter(), {identity for identity,_,_,_ in appended}
    profiles = {tuple(row["identity"]):row for row in current["profiles"]}
    for row in current["optionalAbsence"]:
        identity = tuple(row["identity"])
        require(set(row["fieldIndexes"]) <= set(profiles[identity]["fieldIndexes"]), "optional proof has no binding owner")
        for index in row["fieldIndexes"]:
            rule_id = current["fields"][index]["ruleID"]
            if index < 144:
                counts[rule_id] += 1
                identities.add(identity)
    require(counts == {1176:233,1326:116,2731:112} and len(identities) == 251, "optional binding inventory changed")
    from generate_opaque_identifier_plans import plans
    require(plans(old) == plans(new), "opaque binding ownership changed")


def verify_append_only(prior_raw, current_raw):
    """Gate a reviewed successor against its exact retained predecessor."""
    prior_digest = digest(prior_raw)
    if prior_digest == EXACT_GUIDE_COVERAGE:
        require(digest(current_raw) == STUDY_CONDITION_COVERAGE, "unreviewed Study condition successor")
        return
    if prior_digest in {REQUIRED_BINDING_COVERAGE, GUIDE_REPIN_COVERAGE}:
        require(digest(current_raw) in {EXACT_GUIDE_COVERAGE, STUDY_CONDITION_COVERAGE}, "unreviewed exact guide successor")
        return
    if digest(prior_raw) == DIRECT_PRIMITIVE_COVERAGE:
        verify_required_binding_append(prior_raw,current_raw)
        return
    if digest(prior_raw) == COMBINED_COVERAGE:
        verify_direct_primitive_append(prior_raw, current_raw)
        return
    if digest(prior_raw) == FULL_COVERAGE:
        if digest(current_raw) == COMBINED_COVERAGE:
            verify_combined_nested_append(prior_raw, current_raw)
        else:
            verify_nested_primitive_append(prior_raw, current_raw)
        return
    require(digest(prior_raw) == PRIOR_COVERAGE, "unexpected prior wearable coverage")
    old, new = json.loads(prior_raw), json.loads(current_raw)
    require(current_raw == (canonical_json(new) + "\n").encode(), "noncanonical unified coverage")
    changing = {"requiredBindingCoverage", "inheritedInvariantCoverage", "snapshotRuleDispositions"}
    require({k: v for k, v in old.items() if k not in changing} ==
            {k: v for k, v in new.items() if k not in changing}, "existing source or structural inventory changed")
    from generate_grove_fhir_snapshot_disposition import dispositions
    require(new.get("snapshotRuleDispositions") == dispositions(old), "snapshot metadata disposition changed or missing")
    bindings = check_extension(old, new, "requiredBindingCoverage", ("fields", "tables"), "unmapped")
    inherited = check_extension(old, new, "inheritedInvariantCoverage", ("members", "shapes", "fields"), "unmappedRuleIDs")
    from generate_grove_fhir_required_bindings import PLAN_ACTION_CODE_BINDINGS
    relationship, actions = [], []
    for identity, rule_id, _, field in bindings:
        rule = new["rules"][rule_id]
        if field.get("documentRelationship") is True and rule["element"] == rule["path"] == "DocumentReference.relatesTo.code":
            relationship.append((identity, rule_id))
        elif field.get("planActionCode") and identity == (
            CORE, "http://hl7.org/fhir/StructureDefinition/PlanDefinition", "4.0.1"
        ):
            require(rule["element"] in PLAN_ACTION_CODE_BINDINGS
                    and field["planActionCode"] == PLAN_ACTION_CODE_BINDINGS[rule["element"]][0],
                    f"reviewed PlanDefinition action selector changed: {rule_id}")
            actions.append((identity, rule_id))
        else:
            raise ValueError(f"unreviewed new binding application: {identity} {rule_id}")
    expected_relationship = set()
    expected_actions = set()
    for profile in old["requiredBindingCoverage"]["profiles"]:
        identity = tuple(profile["identity"])
        for entry in profile["unmapped"]:
            rule_id = entry["ruleID"]
            rule = old["rules"][rule_id]
            if rule["element"] == rule["path"] == "DocumentReference.relatesTo.code":
                expected_relationship.add((identity, rule_id))
            if identity == (CORE, "http://hl7.org/fhir/StructureDefinition/PlanDefinition", "4.0.1") and rule["element"] in PLAN_ACTION_CODE_BINDINGS:
                expected_actions.add((identity, rule_id))
    require(len(expected_relationship) == len(relationship) == 10 and set(relationship) == expected_relationship
            and len(expected_actions) == len(actions) == 8 and set(actions) == expected_actions,
            "reviewed binding application identities changed")
    require(old["requiredBindingCoverage"]["selectedSourceTypeExtensions"] == new["requiredBindingCoverage"]["selectedSourceTypeExtensions"]
            and old["requiredBindingCoverage"]["ucumComponentApplicability"] == new["requiredBindingCoverage"]["ucumComponentApplicability"],
            "existing source-type or UCUM projection changed")
    old_inherited, new_inherited = old["inheritedInvariantCoverage"], new["inheritedInvariantCoverage"]
    verify_extension_roots(new_inherited)
    require(len(inherited) == 28 and new_inherited["nestedExtensionApplications"] == 28
            and len(new_inherited["fields"]) == len(old_inherited["fields"]) + 8
            and new_inherited["members"] == old_inherited["members"] and new_inherited["shapes"] == old_inherited["shapes"],
            "reviewed nested Extension descriptor counts changed")
    nested_applications = sorted((identity, rule_id, index) for identity, rule_id, index, _ in inherited)
    require(digest(canonical_json(nested_applications).encode()) == NESTED_EXTENSION_APPLICATIONS,
            "reviewed nested Extension identities or field indexes changed")
    for identity, rule_id, _, _ in inherited:
        rule = new["rules"][rule_id]
        require(identity[0].split("#")[0] in {
            "org.grovealliance.fhir.clinical-records", "org.grovealliance.fhir.questionnaire", "org.grovealliance.fhir.study"
        } and rule["kind"] == "constraint" and rule["value"]["key"] in {"ele-1", "ext-1"}
            and rule["path"] == rule["element"] and rule["path"].endswith(".extension"),
            f"unreviewed inherited application: {identity} {rule_id}")
    from generate_opaque_identifier_plans import plans
    require(plans(old) == plans(new), "existing opaque Identifier projection changed")
    # Unchanged raw rules, profiles and references also preserve the six reviewed
    # Bundle attribution rows. Rebind the handwritten digest only after review.


def bundle_inventory_row(pins, *, legacy=False, revision=PREVIOUS_REVISION):
    prefix = f'        "{revision}": ['
    if legacy or len(pins) == 1:
        return prefix + ", ".join(f'"{pin}"' for pin in pins) + "],"
    return prefix + "\n" + ",\n".join(f'            "{pin}"' for pin in pins) + "\n        ],"


def rebind_bundle_catalog(text, coverage_sha):
    """Extend only the exact already-reviewed inventory row; preserve every historical pin."""
    require(len(coverage_sha) == 64 and all(c in "0123456789abcdef" for c in coverage_sha),
            "invalid Bundle coverage digest")
    if coverage_sha in {EXACT_GUIDE_COVERAGE, STUDY_CONDITION_COVERAGE}:
        anchor = '        "f6dd37f9a191a2579798bbaff6404097947562d4": ['
        pins = (GUIDE_REPIN_COVERAGE, EXACT_GUIDE_COVERAGE, STUDY_CONDITION_COVERAGE)
        rows = [bundle_inventory_row(pins[:length], legacy=True, revision=REVISION) + "\n"
                for length in range(1, len(pins) + 1)]
        formatted_study = bundle_inventory_row(pins, revision=REVISION) + "\n"
        variants = [*enumerate(rows), (len(pins) - 1, formatted_study)]
        existing = [(index, row) for index, row in variants for _ in range(text.count(row))]
        successor = pins.index(coverage_sha)
        require(len(existing) <= 1 and (not existing or existing[0][0] <= successor),
                "Bundle attribution source differs from the exact reviewed predecessor")
        original = text.replace(existing[0][1], "", 1) if existing else text
        require(digest(original.encode()) == EXACT_PREDECESSOR_CATALOG
                and original.count(anchor) == 1, "Bundle attribution source differs from the exact reviewed predecessor")
        row = formatted_study if coverage_sha == STUDY_CONDITION_COVERAGE else rows[successor]
        return original.replace(anchor, row + anchor, 1)
    require(coverage_sha in {PRIOR_COVERAGE, FULL_COVERAGE, PRIMITIVE_COVERAGE, COMBINED_COVERAGE, DIRECT_PRIMITIVE_COVERAGE, REQUIRED_BINDING_COVERAGE},
            "unreviewed Bundle coverage transition")
    if coverage_sha == REQUIRED_BINDING_COVERAGE:
        prior = (PRIOR_COVERAGE, FULL_COVERAGE, COMBINED_COVERAGE, DIRECT_PRIMITIVE_COVERAGE)
        expected = DIRECT_PRIMITIVE_BUNDLE_CATALOG
    elif coverage_sha == DIRECT_PRIMITIVE_COVERAGE:
        prior = (PRIOR_COVERAGE, FULL_COVERAGE, COMBINED_COVERAGE)
        expected = COMBINED_BUNDLE_CATALOG
    elif coverage_sha in {PRIMITIVE_COVERAGE, COMBINED_COVERAGE}:
        prior = (PRIOR_COVERAGE, FULL_COVERAGE)
        expected = FULL_BUNDLE_CATALOG
    else:
        prior = (PRIOR_COVERAGE,)
        expected = PRIOR_BUNDLE_CATALOG
    historical_prior = bundle_inventory_row(prior, legacy=True)
    updated = prior if coverage_sha == prior[-1] else (*prior, coverage_sha)
    formatted = bundle_inventory_row(updated)
    # Only these exact row spellings may be reversed to the historical predecessor.
    # The digest still covers every byte of that predecessor, including its original row.
    for row in {historical_prior, bundle_inventory_row(prior),
                bundle_inventory_row(updated, legacy=True), formatted}:
        if text.count(row) != 1:
            continue
        original = text.replace(row, historical_prior)
        if original.count(historical_prior) == 1 and digest(original.encode()) == expected:
            return original.replace(historical_prior, formatted)
    raise ValueError("Bundle attribution source differs from the exact reviewed predecessor")
