//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing

@testable import GroveFHIRContract


struct AdapterResourceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] != nil), arguments: [
        ("Specimen", "HealthConnectCapillaryGlucoseSpecimenExample", "8c934ee76ad6750e2e0a458607613eac3fe7e6a6c62a269024518f3426e0f4e9"),
        ("Specimen", "HealthConnectInterstitialGlucoseSpecimenExample", "0e6d75fd334d6c4cfb8a89385cfc52526e020631d66a60234b8cd32bd93df9ec"),
        ("Specimen", "HealthConnectPlasmaGlucoseSpecimenExample", "43e0bfc952f7a104ee3ccdfcba79ca23b36df458c9e0a5540ef387e80715923b"),
        ("Specimen", "HealthConnectWholeBloodGlucoseSpecimenExample", "f35a8e902891354846fad0d63af97bbe520ef9b0dfd9cbee5ac9fc13b8add036"),
        ("MedicationAdministration", "HealthKitMedicationDoseEventExample", "469030028a43e9e6238d396bcdcc56105b2d8a2b4407ee7227825ee3117bd0ac"),
        ("MedicationStatement", "HealthKitUserAnnotatedMedicationExample", "da97603f2cb9a979829b59837d94de04bb3470b49674cf4487d669502c996e33"),
        ("VisionPrescription", "HealthKitVisionPrescriptionExample", "24abfc41e5821d91caf4aca09ce2165b00ccac3b4b7d4ba15640bea6b7f394e5")
    ])
    func exampleAndInvalidStatus(kind: String, name: String, digest: String) throws {
        let assets = try #require(ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"])
        let adapter = kind == "Specimen" ? "health-connect" : "healthkit"
        let file = URL(fileURLWithPath: assets).appendingPathComponent(
            "cache/org.grovealliance.fhir.\(adapter)#0.10.0/package/examples/\(kind)-\(name).json"
        )
        let bytes = try Data(contentsOf: file)
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
        let baseline = try AdapterResourceInspection.inspect(LosslessJSONValue(parsing: bytes))
        #expect(baseline.outcome == .indeterminate)
        #expect(baseline.diagnostics.contains { $0.code == "profile.graph-coverage" && $0.location == kind })
        var resource = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        try checkResidualApplications(resource, kind: kind)
        let subject = kind == "VisionPrescription" ? "patient" : "subject"
        var missing = resource
        missing.removeValue(forKey: subject)
        let omitted = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: missing))
        let cardinality = try AdapterResourceInspection.inspect(omitted)
        #expect(cardinality.outcome == .invalid)
        #expect(cardinality.diagnostics.contains { $0.code == "profile.generated-structural" && $0.location == kind + "." + subject })
        resource["status"] = "outside-reviewed-status-values"
        let changed = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource))
        let negative = try AdapterResourceInspection.inspect(changed)
        #expect(negative.outcome == .invalid)
        #expect(negative.diagnostics.contains { $0.code == "profile.generated-binding" && $0.location == kind + ".status" })
    }

    @Test
    func unsupportedMetadataDoesNotSelectAnAdapter() throws {
        for (kind, profile) in ProfileClaims.adapterOnlyOutputProfiles {
            let claim = try #require(ExchangeGraph.canonicalStrings([profile]).first)
            for (type, claims) in [
                (kind, [claim + "|0.10.0"]), (kind, [claim, claim]), (kind, [claim, "foreign"]), ("DocumentReference", [claim])
            ] {
                let bytes = try JSONSerialization.data(withJSONObject: ["resourceType": type, "meta": ["profile": claims]])
                let result = try AdapterResourceInspection.inspect(LosslessJSONValue(parsing: bytes))
                #expect(result.outcome == .indeterminate)
                #expect(result.diagnostics.map(\.code) == ["profile.unsupported-claim"])
            }
        }
    }
}

extension AdapterResourceTests {
    private func checkResidualApplications(_ original: [String: Any], kind: String) throws {
        func check(_ field: String, _ value: Any, code: String, id: Int, location: String) throws {
            var changed = original
            changed[field] = value
            let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: changed))
            let result = try AdapterResourceInspection.inspect(written)
            #expect(result.outcome == .invalid)
            let findings = result.diagnostics.filter { $0.code == code }
            #expect(findings.count == 1 && findings.first?.location == location && findings.first?.reason.contains("rule \(id) failed") == true)
        }
        if kind == "Specimen" {
            let type = try #require(original["type"] as? [String: Any])
            let coding = try #require((type["coding"] as? [[String: Any]])?.first)
            try check("type", ["coding": [coding, coding]], code: "health-connect-specimen-type-1", id: 2046, location: kind)
            return
        }
        let ids = ["MedicationAdministration": 13817, "MedicationStatement": 15105, "VisionPrescription": 15538]
        let writer = try #require(ids[kind])
        let ext = try #require(original["extension"] as? [[String: Any]])
        let version = ["url": "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-writer-record-version", "valueString": "1"]
        try check("extension", ext + [version], code: "healthkit-writer-record-1", id: writer, location: kind)
        if kind == "MedicationStatement" {
            let identifiers = try #require(original["identifier"] as? [[String: Any]])
            try check("identifier", identifiers + identifiers, code: "healthkit-medication-concept-identity-1", id: 15106, location: kind)
        } else if kind == "MedicationAdministration" {
            try check("dosage", ["text": "oral"], code: "mad-1", id: 14294, location: kind + ".dosage")
        }
    }
}
