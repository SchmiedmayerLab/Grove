# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Project the exact Observation snapshot selection and unresolved rule partition."""

from collections import Counter
import json

from generate_grove_fhir_heart_rate_admission import FAMILIES, application_rows, profile_applications
from generate_grove_fhir_profile_validation import REVISION, canonical_json, digest, required_imposed_profiles


def observation_selection(coverage):
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    if len(snapshots) != len(coverage["snapshots"]):
        raise ValueError("duplicate snapshot identity")
    direct = sorted(tuple(identity) for identity in coverage["guideProfiles"]
                    if snapshots[tuple(identity)]["type"] == "Observation"
                    and snapshots[tuple(identity)]["kind"] == "resource")
    if len(direct) != 250 or len({identity[1] for identity in direct}) != len(direct):
        raise ValueError("direct Observation inventory changed")
    mapped = set.intersection(*(
        {tuple(row["identity"]) for row in coverage[family]["profiles"]}
        for family in FAMILIES.values()
    ))
    references = coverage["references"]
    rows = []
    for identity in direct:
        imposed, unresolved = required_imposed_profiles(identity, snapshots, references)
        if unresolved:
            raise ValueError("unresolved base or imposed profile reference")
        inherited = set()
        for root in [identity, *map(tuple, imposed)]:
            pending = [root]
            visited = set()
            while pending:
                current = pending.pop()
                if current in visited:
                    raise ValueError("cyclic or ambiguous base chain")
                visited.add(current)
                bases = [references[index] for index in snapshots[current]["references"]
                         if references[index]["relation"] == "base"
                         and references[index]["applicability"] == "profile"]
                if len(bases) > 1:
                    raise ValueError("ambiguous base chain")
                for reference in bases:
                    target, = map(tuple, reference["candidates"])
                    inherited.add(target)
                    pending.append(target)
        if identity in inherited or set(map(tuple, imposed)) & inherited:
            raise ValueError("overlapping imposed and inherited modes")
        selectable = identity in mapped
        if selectable and not set(map(tuple, imposed)) <= mapped:
            raise ValueError("missing imposed profile application")
        rows.append(dict(identity=list(identity), selectable=selectable, imposed=imposed,
                         inherited=[list(value) for value in sorted(inherited)]))
    bases = {tuple(identity) for row in rows for identity in row["inherited"]}
    excluded = {tuple(row["identity"]) for row in rows if not row["selectable"]}
    if len(excluded) != 2 or not excluded <= bases:
        raise ValueError("unassignable direct Observation profiles changed")
    return rows


def observation_projection(coverage, opaque_projection, presence_projection):
    rows = observation_selection(coverage)
    identities = sorted({tuple(identity) for row in rows if row["selectable"]
                         for identity in [row["identity"], *row["imposed"]]})
    applications = list(profile_applications(coverage, [list(identity) for identity in identities],
                                             "Observation", opaque_projection, presence_projection))
    return rows, applications


def observation_swift(coverage, coverage_sha256, opaque_projection, presence_projection):
    if (coverage["guideRevision"] != REVISION or coverage["nativeAdmissionQualified"] is not False
            or digest((canonical_json(coverage) + "\n").encode()) != coverage_sha256):
        raise ValueError("unbound Observation coverage")
    rows, applications = observation_projection(coverage, opaque_projection, presence_projection)
    lines = ["", "extension GeneratedProfileValidation {",
             f"    static let observationAdmissionCoverageSHA256 = {json.dumps(coverage_sha256)}",
             "    static let observationAdmissionSelections: [ObservationProfileInspection.Selection] = ["]
    for row in rows:
        lines.append(f"        .init(identity: {json.dumps(row['identity'])}, "
                     f"selectable: {json.dumps(row['selectable'])}, imposed: {json.dumps(row['imposed'])}, "
                     f"inherited: {json.dumps(row['inherited'])}),")
    lines += ["    ]", "    static let observationAdmissionApplications: [ProfileAdmissionEvaluator.Application] = ["]
    lines += application_rows(applications)
    return "\n".join(lines + ["    ]", "}", ""])


def partition_evidence(coverage, rows, applications):
    partition = []
    for identity, count, owners, *_ in applications:
        unresolved = Counter(coverage["rules"][index]["kind"] for index in owners["unresolved"])
        partition.append(dict(identity=identity, effectiveCount=count,
                              ownerCounts={key: len(values) for key, values in owners.items()},
                              unresolvedKinds=dict(sorted(unresolved.items()))))
    return dict(guideRevision=coverage["guideRevision"], nativeAdmissionQualified=False,
                selections=rows, applications=partition)
