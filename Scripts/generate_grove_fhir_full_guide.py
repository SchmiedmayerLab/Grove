# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Compose the reviewed profile source projections over one verified inventory."""

import json

from generate_grove_fhir_profile_validation import REVISION, canonical_json, digest

CORE = "hl7.fhir.r4.core#4.0.1"
MOBILE = "org.grovealliance.fhir.mobile#0.10.0"
PRIOR_COVERAGE = "4332229810baafeda3359aeb05653a21d6d9ce41d5b836321a18b1e4f655a05a"
PRIOR_BUNDLE_CATALOG = "bfacd88d77962321f8291c3532c20955a7c30965c67f6e38cc124fa4ae22d449"
# Exact reviewed (profile, rule, appended field index) applications from the nested Extension proof.
NESTED_EXTENSION_APPLICATIONS = "5e9598540a557f85bbe099422f45084ebf4fe7b5d86407107a17ac77ea18d6dd"
# Exact direct Extension identities, reused root shape, checks, and residual obligations.
EXTENSION_ROOT_PLANS = "0830a893fe31ef48d4719a611ddfacb1937ed4c462e66d596c0b919fb2202df3"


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
        retraction_swift(index, roots, coverage, protocol, opaque, presence, REVISION, coverage_sha),
    ))


def check_extension(old, new, family, arrays, unmapped_key):
    previous, current = old[family], new[family]
    changing_metadata = set(arrays) | {"profiles", "scope", "counts", "excludedRuleCounts", "nestedExtensionApplications"}
    if family == "inheritedInvariantCoverage":
        changing_metadata.add("extensionRootProfiles")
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


def verify_append_only(prior_raw, current_raw):
    """Gate the first unified successor against the exact reviewed wearable report."""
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


def rebind_bundle_catalog(text, coverage_sha):
    """Extend only the exact already-reviewed inventory row; preserve every historical pin."""
    require(len(coverage_sha) == 64 and all(c in "0123456789abcdef" for c in coverage_sha),
            "invalid Bundle coverage digest")
    prior = f'        "{REVISION}": ["{PRIOR_COVERAGE}"],'
    updated = f'        "{REVISION}": ["{PRIOR_COVERAGE}", "{coverage_sha}"],'
    if coverage_sha == PRIOR_COVERAGE:
        updated = prior
    original = text.replace(updated, prior) if text.count(updated) == 1 else text
    require(digest(original.encode()) == PRIOR_BUNDLE_CATALOG and original.count(prior) == 1,
            "Bundle attribution source differs from the reviewed catalog")
    return original.replace(prior, updated)
