//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4
import Testing

@testable import GroveFHIRContract

struct DeviceProfileValidationTests {
    private static let application = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device"
    private static let host = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device"
    private static let recording = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-recording-device"
    private static let parentURL = "urn:uuid:77577aab-f5ce-4d25-8bce-835d01fc71c9"

    @Test(arguments: ["null", "[]", "true", "42", "\"Device\""])
    func nonObjectCannotEstablishDeviceCoverage(json: String) throws {
        let written = try LosslessJSONValue(parsing: Data(json.utf8))
        let result = DeviceProfileValidation.validate(written, references: nil)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.map(\.code) == ["profile.device-shape"])
        #expect(result.diagnostics.map(\.location) == ["Device"])
    }

    @Test(arguments: ["missing", "foreign", "case", "number", "null"])
    func resourceTypeMustBeExactlyDevice(mutation: String) throws {
        var device = applicationDevice()
        switch mutation {
        case "missing": device.removeValue(forKey: "resourceType")
        case "foreign": device["resourceType"] = "Observation"
        case "case": device["resourceType"] = "device"
        case "number": device["resourceType"] = 42
        default: device["resourceType"] = NSNull()
        }
        let result = try validate(device)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.map(\.code) == ["profile.device-shape"])
        #expect(result.diagnostics.map(\.location) == ["Device.resourceType"])
    }

    @Test(arguments: ["device\n", "device\r\n", "device\r", "device/1", " ", String(repeating: "a", count: 65)])
    func idMustMatchWholePrimitive(value: String) throws {
        var device = applicationDevice()
        device["id"] = value
        let result = try validate(device)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.device-shape" && $0.location == "Device.id" })
    }

    @Test(arguments: ["status", "name", "identifier", "version"])
    func malformedPrimitiveCannotEstablishDeviceCoverage(field: String) throws {
        var device = applicationDevice()
        let location: String
        switch field {
        case "status":
            device["status"] = true
            location = "Device.status"
        case "name":
            device["deviceName"] = [["name": 42, "type": "user-friendly-name"]]
            location = "Device.deviceName[0].name"
        case "identifier":
            var identifiers = try #require(device["identifier"] as? [[String: Any]])
            identifiers[0]["system"] = 42
            device["identifier"] = identifiers
            location = "Device.identifier[0].system"
        default:
            device["version"] = [["value": false]]
            location = "Device.version[0].value"
        }
        let result = try validate(device)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.device-shape" && $0.location == location })
    }

    @Test(arguments: [
        "https://example.org/identifier\n", "https://example.org/identifier%", "https://example.org/%XZ",
        "https://example.org/%0", "https://[zz]/identifier", "relative/identifier", "https://example.org/K"
    ])
    func unverifiedURIDefers(system: String) throws {
        let result = try validate(applicationDevice(system: system))
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.map(\.code) == ["profile.identifier-uri"])
        #expect(result.diagnostics.map(\.location) == ["Device.identifier[0].system"])
    }

    @Test(arguments: ["https://example.org/identifier", "https://example.org/identifier%20value", "urn:oid:1.2.3"])
    func ordinaryDeviceLexicalControl(system: String) throws {
        var device = applicationDevice(system: system)
        device["id"] = String(repeating: "A", count: 64)
        let result = try validate(device)
        #expect(result.outcome == .valid, "\(result.diagnostics)")
        #expect(result.diagnostics.isEmpty)
    }

    @Test
    func resolvedHostClaimDoesNotEstablishParentConformance() throws {
        let parent: [String: Any] = ["resourceType": "Device", "meta": ["profile": [Self.host]]]
        let parentResult = try validate(parent)
        #expect(parentResult.outcome == .invalid)
        let context = try referenceContext(parent: parent)
        var device = applicationDevice()
        device["parent"] = ["reference": Self.parentURL]
        let result = try validate(device, references: context)
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.map(\.code) == ["profile.device-parent-coverage"])
        #expect(result.diagnostics.map(\.location) == ["Device.parent"])
    }

    @Test
    func resolvedNonHostClaimStillFailsApplicationParent() throws {
        let parent: [String: Any] = ["resourceType": "Device", "meta": ["profile": [Self.recording]]]
        let context = try referenceContext(parent: parent)
        var device = applicationDevice()
        device["parent"] = ["reference": Self.parentURL]
        let result = try validate(device, references: context)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.map(\.code) == ["profile.device-parent-target"])
        #expect(result.diagnostics.map(\.location) == ["Device.parent"])
    }

    @Test
    func genericDeviceParentStillRequiresTargetConformance() throws {
        let parent = applicationDevice()
        let context = try referenceContext(parent: parent)
        var device = applicationDevice()
        device["meta"] = ["profile": [Self.recording]]
        device["parent"] = ["reference": Self.parentURL]
        let result = try validate(device, references: context)
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.map(\.code) == ["profile.device-parent-coverage"])
        #expect(result.diagnostics.map(\.location) == ["Device.parent"])
    }

    private func applicationDevice(system: String = "https://example.org/identifier") -> [String: Any] {
        let role = ["system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role", "code": "device-snapshot"]
        let identifier: [String: Any] = [
            "system": system,
            "value": "v0:test-key:1:Gm8_MD0ZNlH6vNBsj8s11GgVDJGHMUROX1amyK00jFs",
            "type": ["coding": [role]]
        ]
        return [
            "resourceType": "Device",
            "id": "device-1",
            "meta": ["profile": [Self.application]],
            "identifier": [identifier],
            "status": "active",
            "deviceName": [["type": "user-friendly-name", "name": "Mobile Study"]]
        ]
    }

    private func validate(
        _ device: [String: Any], references: ExchangeGraph.ReferenceResolutionContext? = nil
    ) throws -> ProfileValidationResult {
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        return DeviceProfileValidation.validate(written, references: references)
    }

    private func referenceContext(parent: [String: Any]) throws -> ExchangeGraph.ReferenceResolutionContext {
        let entry: [String: Any] = ["fullUrl": Self.parentURL, "resource": parent]
        let decoded = try JSONDecoder().decode(BundleEntry.self, from: JSONSerialization.data(withJSONObject: entry))
        return ExchangeGraph.ReferenceResolutionContext(entries: [decoded])
    }
}
