# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Exact retraction scopes and the already checked graph predicates."""

from generate_grove_fhir_profile_validation import canonical_json, digest, guide_profile, required_imposed_profiles
from generate_grove_fhir_heart_rate_admission import application_rows, profile_applications

GRAPH_RULES = {
    "Bundle": {
        "grove-exchange-full-url-1": "5e3a86bec778c372fefc5e5c42c5d30fdcb991f509e122897fa697a71cf888e6",
        "grove-exchange-entry-identity-1": "e0498867538855a4e20229c5e998b8343d5e5717a91bd19a8054dffdf1a549e6",
        "grove-retraction-bundle-provenance-1": "cbefac86245a946f727c8349b2a13817ab684ba443691af15ddec6cdfc643116",
        "grove-exchange-contained-resource-1": "ec68599d196843134f683d4a2b07e189a8eddce5775448ba942778ef4fe0500f",
        "grove-retraction-direct-profile-1": "021dae4712ea757123cd8ed09393688d79c9389fb4fac8502d9527fe42b48dc2",
    },
    "Provenance": {
        "grove-retraction-target-1": "b79b1875fab33aa50eeaeb853b8d839eafb9223f059e055203535c98baac9334",
        "grove-retraction-lifecycle-coding-1": "c154f2a3b218f5d49fa64292edf83ee0387ba36d62673be5cefd9641d4324cf5",
        "grove-lifecycle-source-entity-1": "bd15460ebf8f526c35ee8e744575b08b2f717999655780c7550ff388299fde66",
        "grove-retraction-source-record-target-1": "7cbc4139c63032ddad5b2754f477c4930959990ffeb39f0a584fce1488ec4144",
        "grove-retraction-no-record-version-1": "fd62444526c0dcd89f5213a4da9f34759914ce9608b0fe1caf9a47b638ce306d",
    },
}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def fingerprint(identity, member, value):
    return digest(canonical_json({"profile": identity, member: value}).encode())


def retraction_projection(index, roots, coverage, protocol, opaque, presence):
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    references, rules = coverage["references"], coverage["rules"]
    guide = set(map(tuple, coverage["guideProfiles"]))
    selected = []
    for kind, name, count, reference_count in (("Bundle", "retractionBundle", 329, 58), ("Provenance", "retractionProvenance", 420, 109)):
        identity, resource = guide_profile(index, roots, protocol["profiles"][name])
        identity = identity[:3]
        snapshot = snapshots[identity]
        require(identity in guide and resource["type"] == snapshot["type"] == kind
                and snapshot["snapshotPresent"] and len(snapshot["snapshotRules"]) == count
                and len(snapshot["references"]) == reference_count
                and required_imposed_profiles(identity, snapshots, references) == ([], []),
                "retraction exact snapshot or imposed scope changed")
        application, = profile_applications(coverage, [list(identity)], kind, opaque, presence)
        owners = application[2]
        # The attribution catalog carries only predicates that can produce findings.
        # Source annotations and pending actor policy remain in the Application ledger.
        mapped = set.union(*(ids for name, ids in owners.items() if name not in {"unresolved", "annotations", "actorPolicy"}))
        graph = {}
        for key, expected in GRAPH_RULES[kind].items():
            matches = [i for i in snapshot["snapshotRules"] if rules[i]["kind"] == "constraint"
                       and rules[i]["element"] == rules[i]["path"] == kind and rules[i]["value"]["key"] == key]
            require(len(matches) == 1 and matches[0] in owners["unresolved"], "graph rule missing or already mapped")
            number, = matches
            require(fingerprint(list(identity), "rule", rules[number]) == expected, "retraction graph expression differs")
            graph[key] = number
        obligations = []
        if kind == "Provenance":
            for element, relation, extension in (
                ("Provenance.target", "referenceTarget", None),
                ("Provenance.target.extension:targetRole", "typeProfile", "retractionTargetRole"),
                ("Provenance.target.extension:nativeIdentifier", "typeProfile", "retractionTargetNativeIdentifier"),
            ):
                number, = [i for i in snapshot["snapshotRules"] if rules[i]["element"] == element and rules[i]["kind"] == "type"]
                edges = [i for i in snapshot["references"] if references[i]["element"] == element and references[i]["relation"] == relation]
                require(len(edges) == (1 if extension else 7)
                        and all(references[i]["resolution"] == "resolved" and references[i]["applicability"] == "conditional" for i in edges),
                        "retraction target reference roster differs")
                if extension:
                    canonical = protocol["extensions"][extension]
                    key, definition = guide_profile(index, roots, canonical)
                    extension_snapshot = snapshots[key[:3]]
                    expected_counts = (30, 4) if extension == "retractionTargetRole" else (76, 13)
                    require(key[:3] in guide and definition["type"] == "Extension"
                            and (len(extension_snapshot["snapshotRules"]), len(extension_snapshot["references"])) == expected_counts
                            and extension_snapshot["snapshotPresent"]
                            and references[edges[0]]["canonical"] == canonical
                            and references[edges[0]]["candidates"] == [list(key[:3])],
                            "retraction target Extension differs")
                obligations.append((element, number, edges))
        selected.append({
            "identity": list(identity), "application": application, "graph": graph, "obligations": obligations,
            "rules": {i: fingerprint(list(identity), "rule", rules[i]) for i in sorted(mapped | set(graph.values()))},
            "referenceCount": len(snapshot["references"]),
        })
    return selected


def retraction_swift(index, roots, coverage, protocol, opaque, presence, expected_revision, coverage_sha):
    require(coverage["guideRevision"] == expected_revision and coverage["nativeAdmissionQualified"] is False
            and digest((canonical_json(coverage) + "\n").encode()) == coverage_sha, "unbound retraction coverage")
    rows = retraction_projection(index, roots, coverage, protocol, opaque, presence)
    q = canonical_json
    lines = ["", "extension GeneratedProfileValidation {",
             f"    static let retractionAdmissionCoverageSHA256 = {q(coverage_sha)}",
             "    static let retractionAdmissionApplications: [ProfileAdmissionEvaluator.Application] = ["]
    lines += application_rows([row["application"] for row in rows])
    lines += ["    ]", "    static let retractionGraphRuleIDs: [String: Int] = ["]
    lines += [f"        {q(key)}: {number}," for row in rows for key, number in row["graph"].items()]
    lines += ["    ]", "    static let retractionAttributionProfiles: [BundleRuleAttributionCatalog.Profile] = ["]
    for row in rows:
        identity = row["identity"]
        lines += ["        .init(", f"            identity: {q(identity)},",
                  f"            effectiveRuleCount: {row['application'][1]}, effectiveReferenceCount: {row['referenceCount']},",
                  "            fingerprints: ["]
        lines += [f"                {number}: {q(value)}," for number, value in row["rules"].items()]
        lines += ["            ], referenceObligations: ["]
        for element, type_rule, edges in row["obligations"]:
            lines += [f"                .init(element: {q(element)}, typeRule: .init(id: {type_rule}, "
                      f"fingerprint: {q(fingerprint(identity, 'rule', coverage['rules'][type_rule]))}), references: ["]
            for number in edges:
                ref = coverage["references"][number]
                lines.append(f"                    .init(id: {number}, canonical: {q(ref['canonical'])}, "
                             f"fingerprint: {q(fingerprint(identity, 'reference', ref))}, resolution: {q(ref['resolution'])}),")
            lines += ["                ]),"]
        lines += ["            ]),"]
    return "\n".join(lines + ["    ]", "}", ""])
