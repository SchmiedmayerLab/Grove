# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Bind the four closed adapter-only output claims to their effective R4 snapshots."""
from generate_grove_fhir_profile_validation import canonical_json, digest, guide_profile, required_imposed_profiles
from generate_grove_fhir_heart_rate_admission import application_rows, profile_applications

REVISION = "66a22f1f567b31d8dce43b14ddd4713c34cea135"
COVERAGE = "4332229810baafeda3359aeb05653a21d6d9ce41d5b836321a18b1e4f655a05a"
TYPES = {"MedicationAdministration", "MedicationStatement", "Specimen", "VisionPrescription"}


def selections(index, roots, coverage, claims, protocol):
    modes = [claims["healthConnectSpecimenClaim"], *claims["healthKitPlatformExclusiveResourceClaims"]]
    types = sorted(TYPES)
    if (sorted(mode["resourceType"] for mode in modes) != types
            or sorted(protocol["lifecycle"]["active"]["adapterOnlyOutputProfileClaims"]["resourceTypes"]) != types):
        raise ValueError("adapter-only output inventory differs")
    snapshots = {tuple(row["identity"]): row for row in coverage["snapshots"]}
    guides = set(map(tuple, coverage["guideProfiles"]))
    result = []
    for mode in sorted(modes, key=lambda row: row["resourceType"]):
        kind = mode["resourceType"]
        key, definition = guide_profile(index, roots, mode["profile"])
        identity = key[:3]
        row = snapshots[identity]
        base = "http://hl7.org/fhir/StructureDefinition/" + kind
        base_key = ("hl7.fhir.r4.core#4.0.1", base, "4.0.1")
        edges = [coverage["references"][i] for i in row["references"]]
        bases = [edge for edge in edges if edge["relation"] == "base" and edge["applicability"] == "profile"]
        if (mode["cardinality"] != 1 or mode["otherProfilesAllowed"] is not False
                or identity not in guides or row["type"] != kind or not row["snapshotPresent"]
                or definition["type"] != kind or definition["baseDefinition"] != base
                or len(bases) != 1 or bases[0]["resolution"] != "resolved" or bases[0]["candidates"] != [list(base_key)]
                or required_imposed_profiles(identity, snapshots, coverage["references"]) != ([], [])):
            raise ValueError("adapter-only effective snapshot or prerequisite differs")
        result.append((kind, list(identity)))
    return result


# Reviewed root constraints and the single dosage-context application, pinned to the coverage above.
APPLICATIONS = {
    "Specimen": [(2046, "specimen")],
    "MedicationStatement": [(15105, "writer"), (15106, "concept")],
    "MedicationAdministration": [(13817, "writer"), (14294, "dosage")],
    "VisionPrescription": [(15538, "writer")],
}
PREDICATES = {
    'specimen': ('health-connect-specimen-type-1',
        "type.coding.where(system = 'http://snomed.info/sct').count() = 1 and type.coding.where(system = 'http://snomed.info/sct' and (code = '258580003' or code = '122554006' or code = '119361006' or code = '119364003' or code = '258479004')).count() = 1"),
    'writer': ('healthkit-writer-record-1',
        "extension('https://grovealliance.org/fhir/mobile/StructureDefinition/grove-writer-record-version').exists() = identifier.where(type.coding.where(system = 'https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role' and code = 'writer-record').exists()).exists()"),
    'concept': ('healthkit-medication-concept-identity-1',
        "identifier.where(type.coding.where(system = 'https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role' and code = 'source-context').exists()).count() = 1"),
    'dosage': ('mad-1',
        'dose.exists() or rate.exists()'),
}


def residual_registration(coverage, kind, row):
    identity, _, owners = row[:3]
    registrations = []
    for rule_id, operation in APPLICATIONS[kind]:
        rule = coverage["rules"][rule_id]
        key, expression = PREDICATES[operation]
        path = kind + ".dosage" if operation == "dosage" else kind
        source = "http://hl7.org/fhir/StructureDefinition/" + kind if operation == "dosage" else identity[1]
        value = rule["value"]
        if (rule_id not in owners["unresolved"] or rule["kind"] != "constraint" or rule["element"] != path
                or rule["path"] != path or value["key"] != key or value["expression"] != expression
                or value["source"] != source or value["severity"] != "error"):
            raise ValueError("adapter invariant source or ownership differs")
        registrations.append(f'.init(id: {rule_id}, operation: .{operation}, key: "{key}", location: "{path}")')
    return "        " + canonical_json(identity) + ": [" + ", ".join(registrations) + "],"


def adapter_resource_swift(index, roots, coverage, claims, protocol, opaque, presence, *, coverage_sha=COVERAGE):
    if (coverage["guideRevision"] != REVISION or coverage["nativeAdmissionQualified"] is not False
            or digest((canonical_json(coverage) + "\n").encode()) != coverage_sha):
        raise ValueError("adapter-only coverage pin differs")
    rows = []
    supplemental = []
    for kind, identity in selections(index, roots, coverage, claims, protocol):
        row, = profile_applications(coverage, [identity], kind, opaque, presence)
        rows.append(row)
        supplemental.append(residual_registration(coverage, kind, row))
    return "\n".join(["", "extension GeneratedProfileValidation {",
                      f'    static let adapterResourceCoverage = "{coverage_sha}"',
                      "    static let adapterResourceApplications: [ProfileAdmissionEvaluator.Application] = [",
                      *application_rows(rows), "    ]",
                      "    static let adapterInvariants: [[String]: [AdapterInvariant]] = [",
                      *supplemental, "    ]", "}", ""])
