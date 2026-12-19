# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Source-verified clinical dispatch and ownership for the later clinical generation."""

from generate_grove_fhir_profile_validation import canonical_json, digest, guide_profile, required_imposed_profiles
from generate_grove_fhir_heart_rate_admission import application_rows, profile_applications, unique

CLAIMS = (
    "clinicalRecordDocumentClaim", "clinicalRecordAttachmentClaim", "healthKitClinicalRecordDocumentClaim",
    "healthKitCDADocumentClaim", "healthKitClinicalRecordAttachmentClaim",
)
PAYLOAD_FINGERPRINTS = {
    "clinicalRecordDocumentClaim": "562fad7e4d7cae90b0edc396b1d84be9cebc112dc19709b976ad8ec2131da9fc",
    "clinicalRecordAttachmentClaim": "a07f71e03d1b20b78a2f352ea256eab1f1b6f9c892cb50f715b03a3c88094c93",
}
DOMAIN_KEYS = (
    ("dom-2", "contained.contained.empty()"),
    ("dom-4", "contained.meta.versionId.empty() and contained.meta.lastUpdated.empty()"),
    ("dom-5", "contained.meta.security.empty()"),
)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def selection_rows(index, roots, coverage, catalog):
    """Use the same actual ResourceIndex and verified inventory as the final generation."""
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    require(len(snapshots) == len(coverage["snapshots"]), "duplicate clinical inventory snapshot")
    guide_identities = {tuple(identity) for identity in coverage["guideProfiles"]}
    references = coverage["references"]
    result = []
    for name in CLAIMS:
        claim = catalog[name]
        canonicals = claim["profiles"]
        require(len(canonicals) == claim["cardinality"] == len(set(canonicals))
                and claim["otherProfilesAllowed"] is False and 1 <= len(canonicals) <= 2, "invalid clinical claim")
        direct, imposed, unresolved = [], set(), set()
        for canonical in canonicals:
            identity, definition = guide_profile(index, roots, canonical)
            key = identity[:3]
            require(key in guide_identities and key in snapshots and definition["type"] == "DocumentReference"
                    and snapshots[key]["snapshotPresent"] and snapshots[key]["type"] == "DocumentReference",
                    "clinical claim lacks exact reachable snapshot")
            direct.append(key)
            extra, pending = required_imposed_profiles(key, snapshots, references)
            imposed.update(tuple(value) for value in extra)
            unresolved.update(pending)
        for key in set(direct) | imposed:
            snapshot = snapshots[key]
            require(snapshot["snapshotPresent"] and snapshot["type"] == "DocumentReference",
                    "clinical imposed profile type differs")
            unresolved.update(i for i in snapshot["references"] if references[i]["applicability"] != "prohibited"
                              and references[i]["resolution"] != "resolved")
        result.append({"name": name, "direct": [list(key) for key in direct],
                       "imposed": [list(key) for key in sorted(imposed - set(direct))],
                       "unresolved": sorted(unresolved)})
    unique([tuple(sorted(tuple(identity) for identity in row["direct"])) for row in result])
    return result


def member_matches(member, name, repeating, arms):
    return member == {"logical": name, "knownNames": [name, "_" + name],
                      "repeating": repeating, "choice": False, "arms": arms}


def payload_projection(coverage, modes):
    """Rebind the two reviewed source fingerprints and the exact physical Attachment readers."""
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    inherited = coverage["inheritedInvariantCoverage"]
    members, shapes, fields = (inherited[key] for key in ("members", "shapes", "fields"))
    profiles = {tuple(row["identity"]): row for row in inherited["profiles"]}
    result = {}
    for mode in modes:
        if mode["name"] not in PAYLOAD_FINGERPRINTS:
            continue
        identity, = mode["direct"]
        key = tuple(identity)
        snapshot = snapshots[key]
        profile = profiles[key]
        candidates = [(i, coverage["rules"][i]) for i in snapshot["snapshotRules"]
                      if coverage["rules"][i]["kind"] == "constraint"
                      and coverage["rules"][i]["value"]["key"] == "clinical-record-payload-1"]
        (rule_id, rule), = candidates
        fingerprint = digest(canonical_json({"profile": identity, "rule": rule}).encode())
        require(fingerprint == PAYLOAD_FINGERPRINTS[mode["name"]] and rule_id in profile["unmappedRuleIDs"]
                and rule["element"] == rule["path"] == "DocumentReference.content.attachment"
                and rule["value"]["source"] == identity[1], "clinical payload rule differs from reviewed proof")
        for name, type_code in (("data", "base64Binary"), ("url", "url")):
            details = {row["kind"]: row["value"] for i in snapshot["snapshotRules"]
                       if (row := coverage["rules"][i])["element"] == rule["element"] + "." + name}
            require(details["type"] == [{"code": type_code}] and str(details["min"]) == "0"
                    and str(details["max"]) == "1", "payload primitive wire shape differs")
        paths = [fields[i] for i in profile["fieldIndexes"] if len(fields[i]["parents"]) == 1
                 and members[fields[i]["parents"][0]]["logical"] == "content"
                 and members[fields[i]["target"]]["logical"] == "attachment"]
        path, = paths
        content = path["parents"][0]
        attachment = path["target"]
        arm, = members[attachment]["arms"]
        shape = arm["shape"]
        require(member_matches(members[content], "content", True, [
            {"name": "content", "representation": "object", "shape": None, "typeCode": "BackboneElement", "wireKind": "object"}
        ]) and member_matches(members[attachment], "attachment", False, [
            {"name": "attachment", "representation": "object", "shape": shape, "typeCode": "Attachment", "wireKind": "object"}
        ]), "payload ancestors changed")
        children = {members[i]["logical"]: i for i in shapes[shape]["children"]}
        require(len(children) == len(shapes[shape]["children"])
                and set(children) == {"id", "extension", "contentType", "language", "data", "url", "size", "hash", "title", "creation"},
                "payload Attachment shape changed")
        require(member_matches(members[children["data"]], "data", False, [])
                and member_matches(members[children["url"]], "url", False, [
                    {"name": "url", "representation": "primitive", "shape": None, "typeCode": "url", "wireKind": "string"}
                ]), "payload primitive readers changed")
        result[key] = {"ruleID": rule_id, "fingerprint": fingerprint, "contentMember": content,
                       "attachmentMember": attachment, "urlMember": children["url"], "attachmentShape": shape}
    require(len(result) == 2, "missing package-local payload applications")
    return result


def registration_rows(coverage, applications, payloads, domain_applications):
    domains = {tuple(row["identity"]): row for row in domain_applications}
    require(len(domains) == len(domain_applications), "duplicate containment application")
    registrations = []
    for identity, _, owners, *_ in applications:
        key = tuple(identity)
        payload = payloads.get(key, {}).get("ruleID")
        domain = domains[key]
        rules = domain["ruleIDs"]
        require(domain["resourceType"] == "DocumentReference" and len(rules) == len(DOMAIN_KEYS),
                "missing exact clinical containment projection")
        for rule_id, (name, expression) in zip(rules, DOMAIN_KEYS):
            row = coverage["rules"][rule_id]
            require(row["kind"] == "constraint" and row["element"] == row["path"] == "DocumentReference"
                    and row["value"]["key"] == name and row["value"]["expression"] == expression
                    and row["value"]["severity"] == "error"
                    and row["value"]["source"] == "http://hl7.org/fhir/StructureDefinition/DomainResource",
                    "clinical containment identity differs")
        extra = rules + ([payload] if payload is not None else [])
        require(unique(extra) <= owners["unresolved"], "clinical supplemental ownership overlaps a mapped rule")
        registrations.append({"identity": identity, "payloadRule": payload, "containmentRules": rules})
    require(set(payloads) <= {tuple(row["identity"]) for row in registrations}, "unused clinical payload application")
    return registrations


def clinical_swift(index, roots, coverage, profile_claims, opaque, presence, domain_applications, expected_revision, coverage_sha):
    """Called only by the owner on the verified successor source, after its other projections are complete."""
    require(coverage["guideRevision"] == expected_revision and coverage["nativeAdmissionQualified"] is False
            and digest((canonical_json(coverage) + "\n").encode()) == coverage_sha, "unbound clinical coverage")
    modes = selection_rows(index, roots, coverage, profile_claims)
    identities = [list(key) for key in dict.fromkeys(tuple(key) for row in modes for key in row["direct"] + row["imposed"])]
    rows = list(profile_applications(coverage, identities, "DocumentReference", opaque, presence))
    payloads = payload_projection(coverage, modes)
    registrations = registration_rows(coverage, rows, payloads, domain_applications)

    def identity(key):
        return ".init(package: " + canonical_json(key[0]) + ", canonical: " + canonical_json(key[1]) + ", version: " + canonical_json(key[2]) + ")"

    def identities_swift(keys):
        return "[" + ", ".join(identity(key) for key in keys) + "]"

    lines = ["", "extension GeneratedProfileValidation {",
             f"    static let clinicalAdmissionCoverageSHA256 = {canonical_json(coverage_sha)}",
             f"    static let clinicalPayloadCoverageSHA256 = {canonical_json(coverage_sha)}",
             "    static let clinicalProfileSelections: [ClinicalProfileSelection] = ["]
    for mode in modes:
        lines.append("        .init(direct: " + identities_swift(mode["direct"]) + ", imposed: "
                     + identities_swift(mode["imposed"]) + ", unresolvedProfileReferenceIDs: "
                     + canonical_json(mode["unresolved"]) + "),")
    lines += ["    ]", "    static let clinicalAdmissionApplications: [ProfileAdmissionEvaluator.Application] = ["]
    lines += application_rows(rows)
    lines += ["    ]", "    static let clinicalAdmissionRegistrations: [ClinicalAdmissionRegistration] = ["]
    for row in registrations:
        payload = "nil" if row["payloadRule"] is None else str(row["payloadRule"])
        lines.append(f"        .init(identity: {identity(row['identity'])}, payloadRule: {payload}, containmentRules: {canonical_json(row['containmentRules'])}),")
    lines += ["    ]", "    static let clinicalPayloadPlans: [[String]: ClinicalPayloadPresence.Plan] = ["]
    for key, row in payloads.items():
        lines.append(f"        {canonical_json(key)}: .init(rule: .init(id: {row['ruleID']}, fingerprint: {canonical_json(row['fingerprint'])}), "
                     + ", ".join(f"{name}: {row[name]}" for name in ("contentMember", "attachmentMember", "urlMember", "attachmentShape")) + "),")
    return "\n".join(lines + ["    ]", "}", ""])
