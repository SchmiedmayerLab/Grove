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


struct ActiveConversionInspectionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] != nil), arguments: [
        ("health-connect", "HealthConnectCapillaryGlucoseProvenanceExample", 1540,
         "af278af999de3db30367b41cc85c0020f03e8e4fd6a5b9d8c8c713368db5caac"),
        ("healthkit", "HealthKitClinicalNoteRecordProvenanceExample", 13009,
         "9c3b22a4601af55db853ae5fbc746aa8d77662b08f2733d582f92893d53e258e"),
        ("mobile", "GroveMobileConversionProvenanceExample", 16640,
         "f7d82a4ef23593d77915a1765405f4e4a5432fe2a9f1131af6dcd3aac042baa9"),
        ("providers", "GoogleHealthHeartRateRecordingProvenanceExample", 19182,
         "ebe30f68ebfd76c838f1874d49dfaccfd3083ee7d8f3c70d3f1404a14183fabc"),
        ("sensor", "GroveSensorConversionProvenanceExample", 21133,
         "18d0b3dec925cde3c2de381c2ce3efa27dd1a083e45333f0b70a48060ca169e9"),
        ("sensorkit", "SensorKitECGProvenanceExample", 21623,
         "07bcfceaae8f09e29c89a2e8966198a84559f5a7e7e75cbce3d57f88fedf5102"),
        ("withings", "WithingsBloodPressureProvenanceExample", 19182,
         "f584c6627b6100da7eb4a7a42d090f47d2cd756cec99c8991ae420cbd18bdfa0")
    ])
    func inspectExample(package: String, name: String, rule: Int, digest: String) throws {
        let assets = try #require(ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"])
        let file = URL(fileURLWithPath: assets).appendingPathComponent(
            "cache/org.grovealliance.fhir.\(package)#0.10.0/package/examples/Provenance-\(name).json"
        )
        let bytes = try Data(contentsOf: file)
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
        let original = try LosslessJSONValue(parsing: bytes)
        let baseline = try ActiveConversionInspection.inspect(original)
        #expect(baseline.outcome == .indeterminate)
        #expect(baseline.diagnostics.contains { $0.code == "profile.graph-coverage" })
        var resource = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        resource.removeValue(forKey: "recorded")
        let missing = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource))
        let result = try ActiveConversionInspection.inspect(missing)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.generated-structural" && $0.location == "Provenance.recorded" })
        resource["recorded"] = original.object?["recorded"]?.string
        resource["target"] = [["reference": "urn:uuid:00000000-0000-4000-8000-000000000001"]]
        let input = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource))
        let wrong = try ActiveConversionInspection.inspect(input) { _, _ in ("Patient", []) }
        #expect(wrong.outcome == .invalid)
        #expect(wrong.diagnostics.contains {
            $0.code == "profile.conversion-target-type" && $0.location == "Provenance.target[0]" && $0.reason.contains("rule \(rule) failed")
        })
        let compatible = try ActiveConversionInspection.inspect(input) { _, _ in ("Observation", []) }
        #expect(compatible.outcome == .indeterminate)
        #expect(compatible.diagnostics.contains { $0.code == "profile.conversion-target-pending" })
        let claim = try #require(original.object?["meta"]?.object?["profile"]?.array?.first?.string)
        for claims in [[claim, claim], [claim + "|0.10.0"], ["foreign"]] {
            resource["meta"] = ["profile": claims]
            let changed = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource))
            let rejected = try ActiveConversionInspection.inspect(changed)
            #expect(rejected.outcome == .indeterminate)
            #expect(rejected.diagnostics.map(\.code) == ["profile.unsupported-claim"])
        }
    }

    @Test
    func activeRootContextAndLifecycleKindStayScoped() throws {
        let record = try ExchangeRecordFixtures.record()
        #expect(throws: ExchangeGraph.ReceivedJSONFailure.self) {
            _ = try ExchangeGraph.inspectReceivedRetractionProfiles(json: record.json)
        }
        var bundle = try #require(JSONSerialization.jsonObject(with: record.json) as? [String: Any])
        bundle["implicitRules"] = "https://example.invalid/other-rules"
        let changed = try JSONSerialization.data(withJSONObject: bundle)
        _ = try ExchangeGraph(validating: changed, kind: .active)
        let deferred = try ExchangeGraph.inspectReceivedActiveConversionProfiles(json: changed)
        #expect(deferred.outcome == .indeterminate)
        #expect(deferred.diagnostics.map(\.code) == ["profile.unsupported-claim"])
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["GROVE_ACTIVE_CONVERSION_CORPUS_DIR"] != nil),
        arguments: [2, 3]
    )
    func originalEntryModifierContextDefersOnlyAffectedConversion(modifiedIndex: Int) throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_ACTIVE_CONVERSION_CORPUS_DIR"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("exchange-bundle.json"))
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "62678f09d8288cbbbabf2f976750dd3dccf627fb6403ec96ec68ec66be918c12")
        let baseline = try ExchangeGraph.inspectReceivedActiveConversionProfiles(json: bytes)
        let affected = "Bundle.entry[3].resource"
        let unaffected = "Bundle.entry[6].resource"
        #expect(baseline.outcome == .indeterminate)
        for location in [affected, unaffected] {
            #expect(baseline.diagnostics.contains { $0.location == location + ".target[0]" && $0.code == "profile.conversion-target-pending" })
        }
        var bundle = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var entries = try #require(bundle["entry"] as? [[String: Any]])
        entries[modifiedIndex]["modifierExtension"] = [["url": "https://example.invalid/unknown", "valueBoolean": true]]
        bundle["entry"] = entries
        let changed = try JSONSerialization.data(withJSONObject: bundle)
        _ = try ExchangeGraph(validating: changed, kind: .active)
        let deferred = try ExchangeGraph.inspectReceivedActiveConversionProfiles(json: changed)
        #expect(deferred.outcome == .indeterminate)
        #expect(deferred.diagnostics.filter { $0.location.hasPrefix(unaffected) } ==
                baseline.diagnostics.filter { $0.location.hasPrefix(unaffected) })
        let findings = deferred.diagnostics.filter { $0.location.hasPrefix(affected) }
        #expect(!findings.contains { $0.code == "profile.conversion-target-pending" || $0.code == "profile.conversion-target-type" })
        if modifiedIndex == 3 {
            #expect(findings.map(\.code) == ["profile.unsupported-claim"])
        } else {
            #expect(findings.contains { $0.location == affected + ".target[0]" && $0.code == "profile.reference-target" })
        }
    }

    @Test
    func indexedMobileTargetRemainsUnproved() throws {
        let record = try ExchangeRecordFixtures.record()
        let entries = try #require(LosslessJSONValue(parsing: record.json).object?["entry"]?.array)
        let index = try #require(entries.firstIndex { $0.object?["resource"]?.object?["resourceType"]?.string == "Provenance" })
        let result = try ExchangeGraph.inspectReceivedActiveConversionProfiles(json: record.json)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains {
            $0.location == "Bundle.entry[\(index)].resource.target[0]" && $0.code == "profile.conversion-target-pending"
        })
    }
}
