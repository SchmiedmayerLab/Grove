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
        ("sensor", "GroveSensorRecordingDocumentExample", "bdb6f4156703d012c9a32c4bea4352ee3cdf59315b2453d4d5b8be3d6fbea925"),
        ("healthkit", "HealthKitHeartbeatSeriesRecordingExample", "6a2e0b09a0cb2de638715e17ceacf8dec551bc82d64858fa3adce212720461d7"),
        ("providers", "GoogleHealthHeartRateRecordingExample", "d002bfdc779fd2b8e5b9545f2f8e4b4b456f02acbbd36f5d9b6d550a9a1b01f6"),
        ("sensorkit", "SensorKitAccelerometerDocumentExample", "e1e8818fdb2c4cd2c0d420ec7ade8b5535fd444545ca96701540e72bc72c90c9"),
        ("sensorkit", "SensorKitDeviceUsageDocumentExample", "14a621a7dc87caf8fb394994f9d91a2f4a67850a16e332807e02f8f911ecaf91"),
        ("sensorkit", "SensorKitECGDocumentExample", "4813bf8d7b4b68dd42cdb0c3a603cecc4863244a683e16acdee5672078004fa9"),
        ("sensorkit", "SensorKitInverseECGDocumentExample", "f29795e9e26cd6963884a3cc090b379c48b95702bf0020905f80bb1866b64e57"),
        ("sensorkit", "SensorKitKeyboardMetricsDocumentExample", "fed335b4e7ade1cda52ff358e27b3af07d6222c806b7eb2df05355a54fbd6d62"),
        ("sensorkit", "SensorKitPPGDocumentExample", "4fa51df578877bb174beb6a4ea9ad191736c229f936e127041b724845ba8f038"),
        ("sensorkit", "SensorKitWristTemperatureDocumentExample", "ea1a8f7964773835916d23db9b85b15f396dc533609bc4f5ecc97a1992aabbdd")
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
