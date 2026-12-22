//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

@Suite(.enabled(
    if: FileManager.default.fileExists(
        atPath: groveFHIRRoot.appendingPathComponent("Conformance/corpora/mobile-exchange/exchange-bundle.json").path
    ),
    "Requires the grove-fhir Mobile exchange corpus"
))
struct MobileDeviceProfileCorpusTests {
    private var corpus: URL { groveFHIRRoot.appendingPathComponent("Conformance/corpora/mobile-exchange") }

    @Test(arguments: ["exchange-bundle", "retraction-bundle", "source-record-target-retraction-bundle"])
    func guideApplicationControl(file: String) throws {
        let kind: ExchangeGraph.Kind = file == "exchange-bundle" ? .active : .retraction
        let bytes = try Data(contentsOf: corpus.appendingPathComponent(file + ".json"))
        let graph = try ExchangeGraph(validating: bytes, kind: kind)
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(graph.json == bytes)
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!result.diagnostics.contains { $0.code.hasPrefix("profile.device-") })
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func healthKitApplicationAddsAppleBundleIdentifierSlice() throws {
        let bytes = try Data(contentsOf: corpus.appendingPathComponent("exchange-bundle.json"))
        let root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let entries = try #require(root["entry"] as? [[String: Any]])
        let resources = entries.compactMap { $0["resource"] as? [String: Any] }
        var device = try #require(resources.first { $0["resourceType"] as? String == "Device" })
        let profile = "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-application-device"
        device["meta"] = ["profile": [profile]]
        var identifiers = try #require(device["identifier"] as? [[String: Any]])
        let coding = [
            "system": "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-identifier-type",
            "code": "apple-bundle-id"
        ]
        let bundleID: [String: Any] = [
            "system": "https://grovealliance.org/fhir/healthkit/NamingSystem/apple-bundle-id",
            "value": "org.example.study",
            "type": ["coding": [coding]]
        ]
        identifiers.append(bundleID)
        device["identifier"] = identifiers
        let control = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        let controlResult = DeviceProfileValidation.validate(control, references: nil)
        #expect(controlResult.outcome == .valid, "\(controlResult.diagnostics)")
        identifiers.removeLast()
        device["identifier"] = identifiers
        let mutation = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        let result = DeviceProfileValidation.validate(mutation, references: nil)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.device-slice" && $0.reason.contains("appleBundleId") })
    }

    @Test(arguments: ["missing-name", "wrong-name", "duplicate-name", "missing-name-value", "status-case", "name-case"])
    func guideApplicationRejectsDeviceViolation(mutation: String) throws {
        let bytes = try Data(contentsOf: corpus.appendingPathComponent("exchange-bundle.json"))
        var root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var entries = try #require(root["entry"] as? [[String: Any]])
        let index = try #require(entries.firstIndex { ($0["resource"] as? [String: Any])?["resourceType"] as? String == "Device" })
        var device = try #require(entries[index]["resource"] as? [String: Any])
        switch mutation {
        case "missing-name": device.removeValue(forKey: "deviceName")
        case "wrong-name": device["deviceName"] = [["type": "model-name", "name": "Mobile Study"]]
        case "duplicate-name": device["deviceName"] = Array(repeating: ["type": "user-friendly-name", "name": "Mobile Study"], count: 2)
        case "missing-name-value": device["deviceName"] = [["type": "user-friendly-name"]]
        case "status-case": device["status"] = "Active"
        default: device["deviceName"] = [["type": "User-friendly-name", "name": "Mobile Study"]]
        }
        entries[index]["resource"] = device
        root["entry"] = entries
        let mutationBytes = try JSONSerialization.data(withJSONObject: root)
        let result = WearableProfileValidator.validate(graphJSON: mutationBytes, kind: .active)
        #expect(result.outcome == .invalid, "\(result.diagnostics)")
        #expect(result.diagnostics.contains {
            $0.code.hasPrefix("profile.device-") && $0.location.hasPrefix("Bundle.entry[\(index)].resource")
        })
    }
}
