# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Six effective conversion snapshots. Snapshot target alternatives and catalog direct claims are distinct."""
from generate_grove_fhir_profile_validation import REVISION, canonical_json, digest, required_imposed_profiles
from generate_grove_fhir_heart_rate_admission import application_rows, profile_applications

BASE = {"mobile": "core", "sensor": "mobile", "providers": "sensor", "sensorkit": "sensor",
        "health-connect": "mobile", "healthkit": "mobile"}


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


def active_provenance_swift(coverage, catalog, opaque, presence, coverage_sha):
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
    return "\n".join(lines + ["    ]", *reference_roster_rows(coverage, [mode["identity"] for mode in modes]), "}", ""])
