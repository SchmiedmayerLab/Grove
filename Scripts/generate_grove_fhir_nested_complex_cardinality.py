# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Append ordinary nested complex cardinalities using the existing structural projection."""

from collections import defaultdict
from generate_grove_fhir_profile_validation import canonical_json, nested_structural_rule_coverage

# Exact R4 specialization bases. These types are terminal objects only; their
# children, lexical/semantic types and datatype invariants are separate obligations.
COMPLEX_TYPES = {"Range": "Element", "Expression": "Element", "Duration": "Quantity"}
COMPLEX_SCOPE = " Exact ordinary terminal Range, Expression and Duration cardinalities at reached parents."


def existing_owners(report):
    result = defaultdict(set)
    for name in ("structuralRuleCoverage", "nestedStructuralRuleCoverage", "inheritedInvariantCoverage", "requiredBindingCoverage"):
        coverage = report[name]
        for profile in coverage["profiles"]:
            identity = tuple(profile["identity"])
            for index in profile["fieldIndexes"]:
                field = coverage["fields"][index]
                result[identity].update(check["ruleID"] for check in field.get("checks", [field]))
    for profile in report["heartRateRuleCoverage"]:
        result[tuple(profile["identity"])].update(row["ruleID"] for row in profile["mapped"].values())
    for profile in report["snapshotRuleDispositions"]["profiles"]:
        result[tuple(profile["identity"])].update(profile["annotations"] + profile["actorPolicy"])
    return result


def append_complex_cardinalities(index, report):
    nested = report["nestedStructuralRuleCoverage"]
    inherited = {tuple(row["identity"]): row for row in report["inheritedInvariantCoverage"]["profiles"]}
    owners = existing_owners(report)
    projection = nested_structural_rule_coverage(
        index, report, report["structuralRuleCoverage"], terminal_object_types=COMPLEX_TYPES)
    candidates = {tuple(row["identity"]): row for row in projection["profiles"]}
    descriptors = nested["fields"]
    indices = {canonical_json(field): i for i, field in enumerate(descriptors)}
    applications = []
    for profile in nested["profiles"]:
        identity = tuple(profile["identity"])
        pending = set(profile["unmappedRuleIDs"])
        pending_inherited = set(inherited[identity]["unmappedRuleIDs"])
        mapped = set()
        for i in candidates[identity]["fieldIndexes"]:
            descriptor = projection["fields"][i]
            ids = {check["ruleID"] for check in descriptor["checks"]}
            if (ids & (owners[identity] | mapped)
                    or not ids <= pending & pending_inherited):
                raise ValueError(f"unexpected existing complex cardinality owner: {identity} {ids}")
            token = canonical_json(descriptor)
            if token not in indices:
                indices[token] = len(descriptors)
                descriptors.append(descriptor)
            field_index = indices[token]
            profile["fieldIndexes"].append(field_index)
            applications.extend((identity, rule, field_index) for rule in ids)
            mapped.update(ids)
        profile["unmappedRuleIDs"] = sorted(pending - mapped)
        inherited[identity]["unmappedRuleIDs"] = sorted(pending_inherited - mapped)
    nested["complexCardinalityApplications"] = len(applications)
    nested["scope"] += COMPLEX_SCOPE
    return sorted(applications)
