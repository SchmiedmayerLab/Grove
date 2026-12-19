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

struct WearableGraphReferenceTests {
    private typealias Fixtures = ExchangeRecordFixtures

    private func record() throws -> ExchangeRecord {
        let identifier = try Fixtures.subject().identifier
        let subject = Subject.bundled(identifier, Patient(identifier: [identifier.fhirIdentifier]))
        let assembler = try Fixtures.assembler(subject: subject, studies: [Fixtures.enrollment()])
        var recording = RecordingDevice()
        recording.name = "Watch"
        recording.hardwareVersion = "1"
        recording.localIdentifier = "test-local"
        var draft = try Fixtures.draft(recordingDevice: recording, assembler: assembler)
        guard case .observation(var observation) = draft.outputs[0].resource else {
            throw ExchangeAssemblyError.noOutputs
        }
        observation.category = [
            CodeableConcept(coding: [Coding(code: "vital-signs", system: "http://terminology.hl7.org/CodeSystem/observation-category")])
        ]
        draft.outputs[0].resource = .observation(observation)
        draft.outputs[0].wasUserEntered = true
        draft.converterRole = .gateway
        return try assembler.assemble(draft).record
    }

    @Test
    func scopedInspectionPreservesReceivedBytesAndMatchesIndependentValidation() throws {
        let encoded = String(decoding: try record().json, as: UTF8.self)
        let exact = encoded.replacingOccurrences(of: #""value":72"#, with: #""value":72.0000"#)
        try #require(exact != encoded)
        let raw = Data((exact + " \n").utf8)
        let expected = WearableProfileValidator.validate(graph: try ExchangeGraph(validating: raw, kind: .active))
        var results: [ProfileValidationResult] = []
        let graph = try ExchangeGraph(validating: raw, kind: .active) { checked, evaluate in
            #expect(checked.json == raw)
            results.append(evaluate())
        }
        #expect(results == [expected])
        #expect(graph.json == raw)
    }

    @Test
    func failedReceivedGraphNeverStartsInspection() throws {
        let record = try record()
        let droppedMember = try Fixtures.json(of: record, changing: "Observation") { $0["unmodeled"] = true }
        for (bytes, kind) in [(droppedMember, ExchangeGraph.Kind.active), (record.json, .retraction), (Data("{}".utf8), .active)] {
            let ordinary = #expect(throws: ExchangeGraphError.self) { try ExchangeGraph(validating: bytes, kind: kind) }
            let inspected = #expect(throws: ExchangeGraphError.self) {
                try ExchangeGraph(validating: bytes, kind: kind) { _, _ in Issue.record("Inspected a rejected graph") }
            }
            #expect(ordinary == inspected)
        }
    }

    @Test
    func resolvesActualProducerEdgesWithoutQualifyingSupportProfiles() throws {
        let record = try record()
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let observation = try #require(graph.bundle.entry?.compactMap { entry -> Observation? in
            if case .observation(let resource)? = entry.resource { resource } else { nil }
        }.first)
        #expect(observation.subject?.reference != nil)
        #expect(observation.device != nil)
        for url in [Canonicals.gatewayDevice, Canonicals.researchStudy, Canonicals.recordingMethod] {
            #expect(observation.extension?.contains { $0.url == url } == true)
        }
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(graph.json == record.json)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.device-parent-coverage" && $0.location.hasSuffix(".parent") })
        let remaining = result.diagnostics.filter {
            !["profile.device-coding-display", "profile.device-parent-coverage"].contains($0.code)
        }
        #expect(remaining.map(\.code) == ["profile.graph-coverage"], "\(result.diagnostics)")
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func gatewayMustNameApplicationAndRecordingDeviceMustNameHardware() throws {
        let record = try record()
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let host = try #require(graph.bundle.entry?.first {
            if case .device(let device)? = $0.resource {
                return device.meta?.profile == [Profile.groveHostDevice]
            }
            return false
        }?.fullUrl?.value?.url.absoluteString)
        let gateway = try Fixtures.json(of: record, changing: "Observation") { resource in
            var extensions = resource["extension"] as? [[String: Any]] ?? []
            for index in extensions.indices where extensions[index]["url"] as? String == Canonicals.gatewayDevice.value?.url.absoluteString {
                extensions[index]["valueReference"] = ["reference": host]
            }
            resource["extension"] = extensions
        }
        let result = WearableProfileValidator.validate(graphJSON: gateway, kind: .active)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.gateway-application-target" })
        _ = try ExchangeGraph(validating: gateway, kind: .active) { _, evaluate in
            #expect(evaluate() == result)
        }

        let device = try Fixtures.json(of: record, changing: "Observation") { $0["device"] = ["reference": host] }
        #expect(WearableProfileValidator.validate(graphJSON: device, kind: .active).outcome == .invalid)

        let study = try Fixtures.json(of: record, changing: "Observation") { resource in
            var extensions = resource["extension"] as? [[String: Any]] ?? []
            for index in extensions.indices where extensions[index]["url"] as? String == Canonicals.researchStudy.value?.url.absoluteString {
                extensions[index]["valueReference"] = ["reference": host]
            }
            resource["extension"] = extensions
        }
        #expect(WearableProfileValidator.validate(graphJSON: study, kind: .active).outcome == .invalid)
    }

    @Test
    func graphTimezoneEvidenceDoesNotQualifySupportingProfiles() throws {
        let record = try record()
        let bytes = try Fixtures.json(of: record, changing: "Observation") {
            $0["_effectiveDateTime"] = [
                "extension": [["url": "http://hl7.org/fhir/StructureDefinition/timezone", "valueCode": "Etc/UTC"]]
            ]
        }
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let missingEvidence = WearableProfileValidator.validate(graph: graph)
        #expect(!missingEvidence.diagnostics.contains { $0.code == "profile.required-terminology" || $0.code == "profile.timezone-offset" })
        let withEvidence = WearableProfileValidator.validate(
            graph: graph,
            requiredCodeSets: ["http://hl7.org/fhir/ValueSet/timezones": [Data("Etc/UTC".utf8)]]
        )
        #expect(withEvidence.outcome == .indeterminate)
        #expect(withEvidence.diagnostics.contains { $0.code == "profile.device-parent-coverage" && $0.location.hasSuffix(".parent") })
        let remaining = withEvidence.diagnostics.filter {
            !["profile.device-coding-display", "profile.device-parent-coverage"].contains($0.code)
        }
        #expect(remaining.map(\.code) == ["profile.graph-coverage"])
        #expect(missingEvidence == withEvidence)
        #expect(graph.json == bytes)
    }

    @Test(arguments: ["system", "value"])
    func graphLogicalReferencesStillRequireBusinessIdentifiers(member: String) throws {
        let record = try record()
        let identifier = [member: member == "system" ? "https://example.org/external" : "external"]
        let device = try Fixtures.json(of: record, changing: "Observation") {
            $0["device"] = ["type": "Device", "identifier": identifier]
        }
        #expect(WearableProfileValidator.validate(graphJSON: device, kind: .active).outcome == .invalid)
        for (canonical, type) in [(Canonicals.gatewayDevice, "Device"), (Canonicals.researchStudy, "ResearchStudy")] {
            let bytes = try Fixtures.json(of: record, changing: "Observation") { resource in
                var extensions = resource["extension"] as? [[String: Any]] ?? []
                for index in extensions.indices where extensions[index]["url"] as? String == canonical.value?.url.absoluteString {
                    extensions[index]["valueReference"] = ["type": type, "identifier": identifier]
                }
                resource["extension"] = extensions
            }
            #expect(WearableProfileValidator.validate(graphJSON: bytes, kind: .active).outcome == .invalid)
        }
    }

    @Test
    func supportedGraphEdgeWithAdditionalReferenceMemberDefers() throws {
        let record = try record()
        let bytes = try Fixtures.json(of: record, changing: "Observation") { resource in
            var extensions = resource["extension"] as? [[String: Any]] ?? []
            for index in extensions.indices where extensions[index]["url"] as? String == Canonicals.gatewayDevice.value?.url.absoluteString {
                var reference = extensions[index]["valueReference"] as? [String: Any] ?? [:]
                reference["display"] = "Application"
                extensions[index]["valueReference"] = reference
            }
            resource["extension"] = extensions
        }
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(graph.json == bytes)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.element-coverage" && $0.location.hasSuffix(".valueReference.display") })
    }
}

extension WearableGraphReferenceTests {
    @Test(arguments: ["missing-os", "duplicate-os", "hardware", "local", "local-value", "version-value", "version-type", "duplicate-token"])
    func deviceProfileMutations(mutation: String) throws {
        var root = try #require(JSONSerialization.jsonObject(with: record().json) as? [String: Any])
        var entries = try #require(root["entry"] as? [[String: Any]])
        let profile = mutation.hasSuffix("-os") ? "grove-host-device" : "grove-recording-device"
        let index = try #require(deviceIndex(profile, in: entries))
        var resource = try #require(entries[index]["resource"] as? [String: Any])
        var expectedCode = "profile.device-slice"
        switch mutation {
        case "missing-os", "duplicate-os", "hardware", "version-value", "version-type":
            var versions = try #require(resource["version"] as? [[String: Any]])
            let code = mutation.hasSuffix("-os") ? "os-version" : "531974"
            let version = try #require(versions.firstIndex {
                (($0["type"] as? [String: Any])?["coding"] as? [[String: Any]])?.first?["code"] as? String == code
            })
            switch mutation {
            case "missing-os": versions.remove(at: version)
            case "version-value":
                versions[version].removeValue(forKey: "value")
                expectedCode = "profile.device-required"
            case "version-type":
                versions[version].removeValue(forKey: "type")
                expectedCode = "profile.device-required"
            default: versions.append(versions[version])
            }
            resource["version"] = versions
        default:
            var identifiers = try #require(resource["identifier"] as? [[String: Any]])
            let local = try #require(identifiers.firstIndex { $0["value"] as? String == "test-local" })
            if mutation == "local-value" {
                identifiers[local].removeValue(forKey: "value")
                expectedCode = "profile.device-required"
            } else {
                var duplicate = identifiers[local]
                if mutation == "duplicate-token" {
                    duplicate.removeValue(forKey: "type")
                    expectedCode = "grove-identifier-token-1"
                } else {
                    duplicate["value"] = "different-local"
                }
                identifiers.append(duplicate)
            }
            resource["identifier"] = identifiers
        }
        entries[index]["resource"] = resource
        root["entry"] = entries
        let bytes = try JSONSerialization.data(withJSONObject: root)
        let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
        #expect(result.outcome == .invalid, "\(mutation) \(result.diagnostics)")
        #expect(result.diagnostics.contains {
            $0.code == expectedCode && $0.location.hasPrefix("Bundle.entry[\(index)].resource")
        })
    }

    @Test
    func applicationParentMustTargetHostDevice() throws {
        var root = try #require(JSONSerialization.jsonObject(with: record().json) as? [String: Any])
        var entries = try #require(root["entry"] as? [[String: Any]])
        let application = try #require(deviceIndex("grove-application-device", in: entries))
        let recording = try #require(deviceIndex("grove-recording-device", in: entries))
        var resource = try #require(entries[application]["resource"] as? [String: Any])
        var hardware = try #require(entries[recording]["resource"] as? [String: Any])
        // Retain the original host edge through the recording Device so the graph remains connected.
        hardware["parent"] = resource["parent"]
        entries[recording]["resource"] = hardware
        resource["parent"] = ["reference": try #require(entries[recording]["fullUrl"] as? String)]
        entries[application]["resource"] = resource
        root["entry"] = entries
        let bytes = try JSONSerialization.data(withJSONObject: root)
        let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
        #expect(result.outcome == .invalid, "\(result.diagnostics)")
        #expect(result.diagnostics.contains {
            $0.code == "profile.device-parent-target" && $0.location == "Bundle.entry[\(application)].resource.parent"
        })
    }

    @Test
    func deviceOpenSliceAndUnverifiedDisplayRemainUnresolved() throws {
        var root = try #require(JSONSerialization.jsonObject(with: record().json) as? [String: Any])
        var entries = try #require(root["entry"] as? [[String: Any]])
        let index = try #require(deviceIndex("grove-application-device", in: entries))
        var device = try #require(entries[index]["resource"] as? [String: Any])
        var versions = try #require(device["version"] as? [[String: Any]])
        versions.append(["type": ["coding": [["system": "https://example.org/version", "code": "additional"]]], "value": "3"])
        device["version"] = versions
        device["extension"] = [["url": "https://example.org/extension", "valueString": "additional"]]
        entries[index]["resource"] = device
        root["entry"] = Array(entries.reversed())
        let bytes = try JSONSerialization.data(withJSONObject: root)
        let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
        let location = "Bundle.entry[\(entries.count - index - 1)].resource"
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        for code in ["profile.device-open-slice", "profile.device-coding-display", "profile.device-element-coverage"] {
            #expect(result.diagnostics.contains { $0.code == code && $0.location.hasPrefix(location) })
        }
    }

    private func deviceIndex(_ profile: String, in entries: [[String: Any]]) -> Int? {
        entries.firstIndex {
            let resource = $0["resource"] as? [String: Any]
            let meta = resource?["meta"] as? [String: Any]
            return (meta?["profile"] as? [String])?.contains("https://grovealliance.org/fhir/mobile/StructureDefinition/" + profile) == true
        }
    }
}
