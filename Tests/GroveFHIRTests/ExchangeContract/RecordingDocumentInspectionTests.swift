//
// This source file is part of the Grove open-source project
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

struct RecordingDocumentInspectionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] != nil), arguments: [
        ("sensor", "GroveSensorRecordingDocumentExample", "de6b6f81d73aa4bfe4b596884bcea4b66b434779d0f22459cf6e25869f5d7b7a"),
        ("healthkit", "HealthKitHeartbeatSeriesRecordingExample", "172d88acb56788ac172e7f06bdf6cf56fdd8c8065692a98bae6e453e0a91b5a2"),
        ("providers", "GoogleHealthHeartRateRecordingExample", "de974e6a9bd31ae52bd99e13a92d7a5a9890bf32ab2caea98048265c7512ae20"),
        ("sensorkit", "SensorKitAccelerometerDocumentExample", "a8ee5f14a925259be37a3a6fb4dcc38c209da150a1479d542a00f0b3c5e8c36a"),
        ("sensorkit", "SensorKitDeviceUsageDocumentExample", "d4039814d5128259fe0e7463146b83e8e2eff0a649baeec6f0b5f2d780f2ecbe"),
        ("sensorkit", "SensorKitECGDocumentExample", "0a7fb1462f72bc4fe60ef4930dc2b681333619acacfe5606fe0eea04986d4ea1"),
        ("sensorkit", "SensorKitInverseECGDocumentExample", "950eae83b03c2c043bb54268c7d8697c5648bc5bd60cc48e49d77a8ca732677c"),
        ("sensorkit", "SensorKitKeyboardMetricsDocumentExample", "78f68cdf77c8cc6f86496f6c48c4291573456c43b4d34bae0b173e718cc7b258"),
        ("sensorkit", "SensorKitPPGDocumentExample", "b7ebe9531b0c2d512fa155fb3ea71b5af660a218255f2fc4c58d6b63854166a2"),
        ("sensorkit", "SensorKitWristTemperatureDocumentExample", "fae24a41e676c757ae368a4eb56d7e4818aa4a524b78664792077593052abad7")
    ])
    func exactExamplesAndStatusControls(adapter: String, name: String, digest: String) throws {
        let assets = try #require(ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"])
        let file = URL(fileURLWithPath: assets).appendingPathComponent(
            "cache/org.grovealliance.fhir.\(adapter)#0.10.0/package/examples/DocumentReference-\(name).json"
        )
        let bytes = try Data(contentsOf: file)
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
        let original = try LosslessJSONValue(parsing: bytes)
        let selector = try #require(DocumentProfileSelector(modes: GeneratedProfileValidation.recordingProfileSelections, family: .recording))
        let mode = try #require(try selector.select(original))
        let expected = Set(["org.grovealliance.fhir.sensor#0.10.0", "org.grovealliance.fhir.\(adapter)#0.10.0"])
        #expect(Set(mode.direct.map(\.package)) == expected)
        #expect(mode.direct.count == expected.count && mode.imposed.isEmpty)
        let baseline = try RecordingDocumentInspection.inspect(original)
        #expect(baseline.outcome == .indeterminate)
        #expect(baseline.diagnostics.contains { $0.code == "profile.graph-coverage" && $0.location == "DocumentReference" })
        var resource = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        resource["status"] = "outside-reviewed-status-values"
        let nonmember = try RecordingDocumentInspection.inspect(LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource)))
        #expect(nonmember.outcome == .invalid)
        let binding = nonmember.diagnostics.filter { $0.code == "profile.generated-binding" && $0.location == "DocumentReference.status" }
        #expect(binding.map(\.reason) == ["The exact pinned profile rule 225 failed"])
        resource.removeValue(forKey: "status")
        let missing = try RecordingDocumentInspection.inspect(LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource)))
        #expect(missing.outcome == .invalid)
        let minimum = missing.diagnostics.filter { $0.code == "profile.generated-structural" && $0.location == "DocumentReference.status" }
        #expect(minimum.map(\.reason) == ["The exact pinned profile rule 231 failed"])
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func exactModeBoundaries() throws {
        let modes = GeneratedProfileValidation.recordingProfileSelections
        let selector = try #require(DocumentProfileSelector(modes: modes, family: .recording))
        let clinical = try #require(DocumentProfileSelector(modes: GeneratedProfileValidation.clinicalProfileSelections, family: .clinical))
        #expect(modes.count == 4)
        #expect(DocumentProfileSelector(modes: modes, family: .clinical) == nil)
        for mode in modes {
            let claims = mode.direct.map(\.canonical)
            let selected = try written(claims: Array(claims.reversed()))
            #expect(try selector.select(selected) == mode)
            #expect(try clinical.select(selected) == nil)
            let clinicalClaim = try #require(GeneratedProfileValidation.clinicalProfileSelections.first?.direct.first?.canonical)
            let invalidClaims = [
                claims + claims, claims + ["https://example.invalid/Profile"],
                claims + [clinicalClaim], claims.map { $0 + "|0.10.0" }
            ]
            for invalid in invalidClaims {
                let changed = try written(claims: invalid)
                #expect(try selector.select(changed) == nil)
                let result = try RecordingDocumentInspection.inspect(changed)
                #expect(result.outcome == .indeterminate && result.diagnostics.map(\.code) == ["profile.unsupported-claim"])
            }
            if claims.count == 2, let adapter = mode.direct.first(where: { !$0.package.hasPrefix("org.grovealliance.fhir.sensor#") }) {
                #expect(try selector.select(written(claims: [adapter.canonical])) == nil)
            }
        }
        for mode in GeneratedProfileValidation.clinicalProfileSelections {
            let resource = try written(claims: mode.direct.map(\.canonical))
            #expect(try selector.select(resource) == nil)
            #expect(try clinical.select(resource) == mode)
        }
    }

    private func written(claims: [String]) throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: [
            "resourceType": "DocumentReference", "meta": ["profile": claims], "status": "current"
        ]))
    }
}
