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

struct HealthKitPercentDomainTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] != nil), arguments: [
        ("AtrialFibrillationBurden", 3344, "c430b5172788764c72af35c7acccbfbc89da6de4d9c5c8daf6478488b3f547ca"),
        ("BloodAlcoholContent", 12908, "f06c87633f0b5070a9231a3f8b6cccf86300f47e10b0e88981847b26d511f0dc"),
        ("PeripheralPerfusionIndex", 14553, "f684ac5e918766e6b0a93b8c81a785696ad975a7949c8876663dce9c3458c15f"),
        ("WalkingAsymmetry", 16035, "b3940d118f6afcc1ba4d20d477aceda3785f1bd6d2d3baa583f239efdec86a4a"),
        ("WalkingDoubleSupport", 16037, "83394fe8d3691dab868ad0d0ef8ccce1e50a5612d81aa520104b94eb31d05cd5"),
        ("WalkingSteadiness", 16041, "5a2a37efeb66ba57432ca53343e52b38aaa33a2ab72a25d5f3c1442dfc7596a3")
    ])
    func exactQuantityDomain(name: String, rule: Int, sha: String) throws {
        let assets = try #require(ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"])
        let path = "cache/org.grovealliance.fhir.healthkit#0.10.0/package/examples/Observation-Healthkit\(name)Example.json"
        let bytes = try Data(contentsOf: URL(fileURLWithPath: assets).appendingPathComponent(path))
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == sha)
        var root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let baseline = try ObservationProfileInspection.inspect(bytes)
        let identity = try #require(baseline.direct.first)
        let canonical = try #require(URL(string: identity[1]))
        let key = canonical.lastPathComponent + "-value-domain-1"
        #expect(!baseline.result.diagnostics.contains { $0.code == key })
        var quantity = try #require(root["valueQuantity"] as? [String: Any])
        for value in [-0.125, 0, 100, 100.25] {
            quantity["value"] = value
            root["valueQuantity"] = quantity
            let changed = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: root))
            #expect(changed.direct == baseline.direct)
            let findings = changed.result.diagnostics.filter { $0.code == key }
            if value < 0 || value > 100 {
                #expect(changed.result.outcome == .invalid)
                #expect(findings.count == 1 && findings.first?.location == "Observation" && findings.first?.reason == "The exact rule \(rule) failed")
            } else {
                #expect(findings.isEmpty)
            }
        }
    }
}
