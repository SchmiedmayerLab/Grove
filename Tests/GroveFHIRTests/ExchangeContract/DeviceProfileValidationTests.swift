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

    @Test
    func literalRecordingUDIContributesDeviceEvidence() throws {
        var device = applicationDevice()
        device["meta"] = ["profile": [Self.recording]]
        device["udiCarrier"] = [["deviceIdentifier": "test-udi"]]
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        let evidence = DeviceProfileValidation.evaluate(written, references: nil)
        #expect(evidence.establishes(profile: Self.recording))
        #expect(evidence.result.diagnostics.isEmpty)

        device["meta"] = ["profile": [Self.application]]
        #expect(try validate(device).outcome == .indeterminate)
    }

    @Test(arguments: ["empty", "numeric", "companion", "extra"])
    func recordingUDIFailuresAndDeferrals(mutation: String) throws {
        var device = applicationDevice()
        device["meta"] = ["profile": [Self.recording]]
        let carrier: [String: Any]
        switch mutation {
        case "empty": carrier = [:]
        case "numeric": carrier = ["deviceIdentifier": 42]
        case "companion": carrier = ["deviceIdentifier": "test-udi", "_deviceIdentifier": ["id": "metadata"]]
        default: carrier = ["deviceIdentifier": "test-udi", "issuer": "https://example.org/udi"]
        }
        device["udiCarrier"] = [carrier]
        let result = try validate(device)
        let invalid = mutation == "empty" || mutation == "numeric"
        #expect(result.outcome == (invalid ? .invalid : .indeterminate))
        let code = mutation == "empty" ? "ele-1" : mutation == "numeric" ? "profile.device-shape" : "profile.device-element-coverage"
        let location = mutation == "numeric" ? "Device.udiCarrier[0].deviceIdentifier" : "Device.udiCarrier[0]"
        #expect(result.diagnostics.map(\.code) == [code])
        #expect(result.diagnostics.map(\.location) == [location])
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


extension DeviceProfileValidationTests {
    private static var operatingSystem: [String: String] {
        [
            "system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-application-version-type",
            "code": "os-version",
            "display": "Operating system version"
        ]
    }

    private func hostDevice(_ codings: [[String: String]]) -> [String: Any] {
        var device = applicationDevice()
        device["meta"] = ["profile": [Self.host]]
        device["version"] = [["type": ["coding": codings], "value": "1"]]
        return device
    }

    private func hostEvidence(_ codings: [[String: String]]) throws -> DeviceProfileValidation.Evidence {
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: hostDevice(codings)))
        return DeviceProfileValidation.evaluate(written, references: nil)
    }

    @Test(arguments: [false, true])
    func pinnedHostDisplay(explicit: Bool) throws {
        var coding = Self.operatingSystem
        if explicit { coding["version"] = "0.10.0" }
        let evidence = try hostEvidence([coding])
        #expect(evidence.establishes(profile: Self.host))
        #expect(!evidence.establishes(profile: Self.application))
        #expect(evidence.nameBindings.map(\.ruleID) == [3056])
        #expect(evidence.nameBindings.map(\.index) == [0])
    }

    @Test(arguments: [false, true])
    func applicationBuildDisplayUsesPinnedGuide(explicitEdition: Bool) throws {
        var device = applicationDevice()
        var coding = [
            "system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-application-version-type",
            "code": "build", "display": "Build"
        ]
        if explicitEdition { coding["version"] = "0.10.0" }
        device["version"] = [["type": ["coding": [coding]], "value": "3"]]
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        let valid = DeviceProfileValidation.evaluate(written, references: nil)
        #expect(valid.result.outcome == .valid, "\(valid.result.diagnostics)")
        #expect(valid.establishes(profile: Self.application))
        coding["display"] = "Unverified build"
        device["version"] = [["type": ["coding": [coding]], "value": "3"]]
        let invalid = try validate(device)
        #expect(invalid.outcome == .indeterminate)
        #expect(invalid.diagnostics.contains { $0.code == "profile.device-coding-display" })
    }

    @Test(arguments: ["wrong", "unknown-edition", "ambiguous", "additional", "duplicate"])
    func uncertainDisplayCannotEstablishTarget(mutation: String) throws {
        var codings = [Self.operatingSystem]
        switch mutation {
        case "wrong": codings[0]["display"] = "Operating System version"
        case "unknown-edition": codings[0]["version"] = "0.11.0"
        case "ambiguous": codings.append(["system": try #require(codings[0]["system"]), "code": "os-name"])
        case "additional": codings.append(["system": "https://example.org", "code": "additional"])
        default: codings.append(Self.operatingSystem)
        }
        let evidence = try hostEvidence(codings)
        #expect(evidence.result.outcome == .indeterminate)
        #expect(!evidence.establishes(profile: Self.host))
        #expect(evidence.result.diagnostics.contains {
            $0.code == "profile.device-coding-display" && $0.location == "Device.version[0].type.coding[0].display"
        })
    }

    @Test(arguments: ["531974", "531975", "531976"], [false, true])
    func scopedMDCDisplay(code: String, explicitEdition: Bool) throws {
        let slices = try #require(GeneratedProfileValidation.devices[Self.recording]?.slices["version"])
        let slice = try #require(slices.first { $0.code == code })
        var coding = [
            "system": try #require(slice.system), "code": code, "display": try #require(slice.preferredDisplay)
        ]
        if explicitEdition { coding["version"] = "2024-12-05" }
        var device = applicationDevice()
        device["meta"] = ["profile": [Self.recording]]
        device["version"] = [["type": ["coding": [coding]], "value": "device-release"]]
        let bytes = try JSONSerialization.data(withJSONObject: device)
        let written = try LosslessJSONValue(parsing: bytes)
        let before = written.canonicalBytes()
        let result = DeviceProfileValidation.validate(written, references: nil)
        #expect(result.outcome == .valid, "\(result.diagnostics)")
        #expect(written.canonicalBytes() == before)
        let storedCoding = written.object?["version"]?.array?.first?.object?["type"]?.object?["coding"]?.array?.first?.object
        #expect(storedCoding?["version"]?.string == (explicitEdition ? "2024-12-05" : nil))
    }

    @Test(arguments: ["unsupported-edition", "guide-release", "wrong-display", "extra-coding", "wrong-scope", "unknown-code"])
    func unsupportedMDCDeviceEvidenceDefers(mutation: String) throws {
        let slices = try #require(GeneratedProfileValidation.devices[Self.recording]?.slices["version"])
        let slice = try #require(slices.first { $0.code == "531974" })
        var coding = [
            "system": try #require(slice.system), "code": slice.code, "display": try #require(slice.preferredDisplay)
        ]
        var device = applicationDevice()
        device["meta"] = ["profile": [mutation == "wrong-scope" ? Self.application : Self.recording]]
        switch mutation {
        case "unsupported-edition": coding["version"] = "1990-01-01"
        case "guide-release": coding["version"] = "2.0.1"
        case "wrong-display": coding["display"] = "Wrong"
        case "unknown-code": coding["code"] = "131329"
        default: break
        }
        let codings = mutation == "extra-coding" ? [coding, coding] : [coding]
        device["version"] = [["type": ["coding": codings], "value": "1"]]
        #expect(try validate(device).outcome == .indeterminate)
    }

    @Test
    func producerUsesGeneratedEditionForDeviceVersionTypes() throws {
        var recording = RecordingDevice()
        recording.hardwareVersion = "2"
        recording.firmwareVersion = "3"
        recording.softwareVersion = "4"
        recording.systemVersion = "unchanged"
        let body = ExchangeGraphAssembler.recordingDevice(recording, localIdentifierSystem: try IdentifierSystem("https://example.org/local"))
        let versions = try #require(body.version)
        let expected = ["531974": "2", "531975": "4", "531976": "3"]
        #expect(versions.count == 4)
        #expect(Set(versions.compactMap { $0.type?.coding?.first?.code?.value?.string }) == Set(expected.keys).union(["os-version"]))
        for entry in versions {
            let coding = try #require(entry.type?.coding?.first)
            let code = try #require(coding.code?.value?.string)
            if let value = expected[code] {
                let slice = try #require(GeneratedProfileValidation.devices[Self.recording]?.slices["version"]?.first { $0.code == code })
                #expect(coding.system == Canonicals.mdc)
                #expect(coding.version?.value?.string == "2024-12-05")
                #expect(coding.display?.value?.string == slice.preferredDisplay)
                #expect(entry.value.value?.string == value)
            } else {
                #expect(code == "os-version")
                #expect(coding.version == nil)
                #expect(entry.value.value?.string == "unchanged")
            }
        }
        for profile in [Profile.groveApplicationDevice, Profile.healthkitApplicationDevice] {
            let application = ExchangeGraphAssembler.applicationDevice(name: "App", version: "2.0", build: "3", profile: profile)
            let versions = try #require(application.version)
            #expect(versions.count == 2)
            let coding = try #require(versions[0].type?.coding?.first)
            #expect(coding.system == Canonicals.mdc)
            #expect(coding.code?.value?.string == "531975")
            #expect(coding.version?.value?.string == "2024-12-05")
            #expect(versions[0].value.value?.string == "2.0")
            #expect(versions[1].type?.coding?.first?.version == nil)
        }
    }

    @Test(arguments: ["531974", "531975", "531976"])
    func unverifiedMDCDisplayStillDefers(code: String) throws {
        var device = applicationDevice()
        device["meta"] = ["profile": [Self.recording]]
        let coding = ["system": "urn:iso:std:iso:11073:10101", "code": code, "display": "Unverified"]
        device["version"] = [["type": ["coding": [coding]], "value": "1"]]
        let result = try validate(device)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.map(\.code) == ["profile.device-coding-display"])
    }

    @Test
    func nameEvidenceUsesOriginalIndicesAndRequiresOneClaim() throws {
        var device = applicationDevice()
        device["deviceName"] = [["type": "wrong", "name": "Other"], ["type": "user-friendly-name", "name": "App"]]
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        let invalid = DeviceProfileValidation.evaluate(written, references: nil)
        #expect(invalid.result.outcome == .invalid)
        #expect(!invalid.establishes(profile: Self.application))
        #expect(invalid.nameBindings.map(\.index) == [1, 1])
        device["meta"] = ["profile": [Self.application, Self.host]]
        let multiple = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        let ambiguous = DeviceProfileValidation.evaluate(multiple, references: nil)
        #expect(ambiguous.identity.isEmpty)
        #expect(ambiguous.nameBindings.isEmpty)
        #expect(!ambiguous.establishes(profile: Self.application))
    }

    @Test
    func onlyValidatedHostCanResolveParent() throws {
        var application = applicationDevice()
        application["parent"] = ["reference": Self.parentURL]
        let context = try referenceContext(parent: hostDevice([Self.operatingSystem]))
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: application))
        let source = DeviceProfileValidation.evaluate(written, references: context)
        let host = try hostEvidence([Self.operatingSystem])
        var unknown = Self.operatingSystem
        unknown["version"] = "unrecognized"
        let unresolved = try hostEvidence([unknown])
        let invalid = try hostEvidence([])
        #expect(source.result.outcome == .indeterminate)
        for evidence in [invalid, unresolved] {
            let checked = DeviceProfileValidation.evaluate(written, references: context) { _, profile in
                evidence.establishes(profile: profile)
            }
            #expect(checked.result == source.result)
        }
        let resolved = DeviceProfileValidation.evaluate(written, references: context) { literal, profile in
            literal == Self.parentURL && host.establishes(profile: profile)
        }
        #expect(resolved.establishes(profile: Self.application))
    }

    @Test
    func additionalParentContentCannotBeWaived() throws {
        var device = applicationDevice()
        device["parent"] = ["reference": Self.parentURL, "identifier": ["value": "unverified"]] as [String: Any]
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: device))
        let context = try referenceContext(parent: hostDevice([Self.operatingSystem]))
        let evidence = DeviceProfileValidation.evaluate(written, references: context) { _, _ in
            Issue.record("Only a literal Host reference can use the target lookup")
            return true
        }
        #expect(evidence.result.outcome == .indeterminate)
        #expect(evidence.result.diagnostics.contains { $0.location == "Device.parent.identifier" })
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["GROVE_DEVICE_WITHINGS_BUNDLE"] != nil,
        "Requires the public Withings heart-rate Bundle"
    ))
    func publicWithingsDeviceOccurrences() throws {
        let path = try #require(ProcessInfo.processInfo.environment["GROVE_DEVICE_WITHINGS_BUNDLE"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        try #require(bytes.count == 7244)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "18ff702ba0a1909a9a2de0e8767e77afbe00886c08ecf079314de22ef3b1e51d")
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let references = ExchangeGraph.ReferenceResolutionContext(entries: try #require(graph.bundle.entry))
        let written = try LosslessJSONValue(parsing: bytes)
        guard case .object(let bundle) = written, case .array(let entries)? = bundle["entry"], entries.count > 2,
              case .object(let hostEntry) = entries[1], let host = hostEntry["resource"], case .string(let url)? = hostEntry["fullUrl"],
              case .object(let appEntry) = entries[2], let application = appEntry["resource"] else {
            Issue.record("Expected the public Bundle's Host and Application entries")
            return
        }
        let target = DeviceProfileValidation.evaluate(host, references: references)
        #expect(target.establishes(profile: Self.host))
        let source = DeviceProfileValidation.evaluate(application, references: references) { literal, profile in
            literal.utf8.elementsEqual(url.utf8) && target.establishes(profile: profile)
        }
        #expect(source.nameBindings.map(\.ruleID) == [3056, 3091])
        #expect(source.nameBindings.map(\.index) == [0, 0])
        #expect(source.establishes(profile: Self.application))
        #expect(source.result.outcome == .valid)
        #expect(source.result.diagnostics.isEmpty)
        let coding = application.object?["version"]?.array?.first?.object?["type"]?.object?["coding"]?.array?.first?.object
        #expect(coding?["version"] == nil)
        #expect(graph.json == bytes)
    }
}
