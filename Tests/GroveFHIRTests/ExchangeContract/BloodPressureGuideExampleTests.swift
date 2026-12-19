//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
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

/// The pinned package cache is shared with the offline guide conformance and profile generation lanes.
@Suite(.enabled(
    if: ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] != nil,
    "Requires the exact staged offline guide packages"
))
struct BloodPressureGuideExampleTests {
    @Test(arguments: [
        ("mobile", "GroveMobileBloodPressureExample", "8ddd8db452e9d14926866b32edec89ddbfe1e156a4bf65a84b54c6165e2b613f"),
        ("healthkit", "HealthKitBloodPressureObservationExample", "8043732ca6762d45d364a1a74970f595a6326eeb3b5bd6aac989836ad35c0323"),
        ("withings", "WithingsBloodPressureExample", "d50b5c32ed8c6f02c7ef51480d3edf22e0e36ead088f86dd065fbdf6c17623ec")
    ])
    func exactGuideExampleAndMissingNamedUnit(adapter: String, id: String, sha: String) throws {
        let assets = try #require(ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"])
        let url = URL(fileURLWithPath: assets, isDirectory: true)
            .appendingPathComponent("cache/org.grovealliance.fhir.\(adapter)#0.10.0/package/examples/Observation-\(id).json")
        let data = try Data(contentsOf: url)
        try #require(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha)
        let result = WearableProfileValidator.validate(observationJSON: data)
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == "profile.reference-target" })
        #expect(!result.diagnostics.contains { $0.code == "profile.component-coverage" })

        var resource = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        resource.removeValue(forKey: "text")
        let components = try #require(resource["component"] as? [[String: Any]])
        for index in components.indices {
            var quantity = try #require(components[index]["valueQuantity"] as? [String: Any])
            quantity.removeValue(forKey: "unit")
            var mutated = components
            mutated[index]["valueQuantity"] = quantity
            resource["component"] = mutated
            let bytes = try JSONSerialization.data(withJSONObject: resource)
            let missing = WearableProfileValidator.validate(observationJSON: bytes)
            #expect(missing.outcome == .invalid)
            #expect(missing.diagnostics.contains {
                $0.code == "profile.quantity-required" && $0.location == "Observation.component[\(index)].valueQuantity.unit"
            })
        }
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha)
    }
}
