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
        WearableGraphReferenceTests.expectSupportingDeferrals(result, in: graph)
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
        WearableGraphReferenceTests.expectSupportingDeferrals(withEvidence, in: graph)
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
        var type = try #require(versions[0]["type"] as? [String: Any])
        var codings = try #require(type["coding"] as? [[String: Any]])
        codings[0]["display"] = "Unverified software display"
        type["coding"] = codings
        versions[0]["type"] = type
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


extension WearableGraphReferenceTests {
    private static let supportingDeferrals: Set<String> = [
        "profile.device-coding-display", "profile.device-parent-coverage",
        "profile.recording-device-target-coverage", "profile.gateway-application-target-coverage",
        "profile.provenance-assembler-target", "profile.provenance-target-coverage"
    ]

    static func expectSupportingDeferrals(_ result: ProfileValidationResult) {
        #expect(result.outcome == .indeterminate)
        let remaining = result.diagnostics.filter { !supportingDeferrals.contains($0.code) }
        #expect(remaining.map(\.code) == ["profile.graph-coverage"], "\(remaining)")
        #expect(remaining.map(\.location) == ["Bundle"])
    }

    private static func expectSupportingDeferrals(_ result: ProfileValidationResult, in graph: ExchangeGraph) {
        #expect(result.outcome == .indeterminate)
        let remaining = result.diagnostics.filter { !supportingDeferrals.contains($0.code) }
        expectStudyCoverageDeferrals(remaining, in: graph)
    }

    private static func expectStudyCoverageDeferrals(_ diagnostics: [ProducerDiagnostic], in graph: ExchangeGraph) {
        let entries = graph.bundle.entry ?? []
        let studyLocations = entries.indices.compactMap { index -> String? in
            switch entries[index].resource {
            case .researchStudy, .planDefinition, .researchSubject:
                "Bundle.entry[\(index)].resource"
            default:
                nil
            }
        }
        #expect(studyLocations.count == 3)
        #expect(diagnostics.allSatisfy { $0.code == "profile.graph-coverage" }, "\(diagnostics)")
        #expect(diagnostics.map(\.location) == ["Bundle"] + studyLocations)
    }

    private func withoutDeviceDisplays() throws -> [[String: Any]] {
        let root = try #require(JSONSerialization.jsonObject(with: record().json) as? [String: Any])
        let entries = try #require(root["entry"] as? [[String: Any]])
        return entries.map { entry in
            guard let resource = entry["resource"] as? [String: Any], resource["resourceType"] as? String == "Device" else {
                return entry
            }
            func removingDisplays(_ value: Any) -> Any {
                if let array = value as? [Any] {
                    return array.map(removingDisplays)
                }
                guard var object = value as? [String: Any] else {
                    return value
                }
                object.removeValue(forKey: "display")
                return object.mapValues(removingDisplays)
            }
            var result = entry
            result["resource"] = removingDisplays(resource)
            return result
        }
    }

    private func bytes(entries: [[String: Any]]) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: record().json) as? [String: Any])
        root["entry"] = entries
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    @Test(arguments: [false, true])
    func fullyCheckedSyntheticTargetsCloseOnlyTheirScopedEdges(reverse: Bool) throws {
        let entries = try withoutDeviceDisplays()
        let input = try bytes(entries: reverse ? Array(entries.reversed()) : entries)
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let result = WearableProfileValidator.validate(graphJSON: input, kind: .active)
        #expect(graph.json == input)
        #expect(result == WearableProfileValidator.validate(graph: graph))
        #expect(result.outcome == .indeterminate)
        Self.expectStudyCoverageDeferrals(result.diagnostics, in: graph)
        _ = try ExchangeGraph(validating: input, kind: .active) { _, evaluate in
            #expect(evaluate() == result)
        }
    }

    @Test(arguments: [
        "host", "application", "recording", "output", "unresolved-host", "unresolved-application", "unresolved-recording", "unresolved-output"
    ])
    func declaredTargetDoesNotSupplyProof(mutation: String) throws {
        let role = mutation.replacingOccurrences(of: "unresolved-", with: "")
        let (entries, targetURL) = try mutatedTarget(role: role, unresolved: mutation.hasPrefix("unresolved-"))
        for ordered in [entries, Array(entries.reversed())] {
            try verifyTargetDeferral(entries: ordered, role: role, targetURL: targetURL, unresolved: mutation.hasPrefix("unresolved-"))
        }
        if mutation == "output" {
            let wrongUnit = try Fixtures.json(of: record(), changing: "Observation") { resource in
                var quantity = resource["valueQuantity"] as? [String: Any] ?? [:]
                quantity["code"] = "kg"
                resource["valueQuantity"] = quantity
            }
            let rejected = WearableProfileValidator.validate(graphJSON: wrongUnit, kind: .active)
            #expect(rejected.outcome == .invalid && rejected.diagnostics.map(\.code) == ["mobile-output.fixed-quantity-unit"])
            #expect(rejected.diagnostics.first?.location == "Bundle.entry[0].resource.valueQuantity.code")
            let graphError = #expect(throws: ExchangeGraphError.self) {
                try ExchangeGraph(validating: wrongUnit, kind: .active) { _, _ in Issue.record("Inspected a rejected graph") }
            }
            #expect(graphError?.diagnostic == rejected.diagnostics.first)
        }
    }

    private func mutatedTarget(role: String, unresolved: Bool) throws -> ([[String: Any]], String) {
        var entries = try withoutDeviceDisplays()
        let targetIndex: Int
        if role == "output" {
            targetIndex = try #require(entries.firstIndex {
                ($0["resource"] as? [String: Any])?["resourceType"] as? String == "Observation"
            })
        } else {
            targetIndex = try #require(deviceIndex("grove-\(role)-device", in: entries))
        }
        var target = try #require(entries[targetIndex]["resource"] as? [String: Any])
        if unresolved {
            // A modeled, unsupported member leaves the local result unresolved without changing the claim.
            if role == "output" {
                target["note"] = [["text": "Additional annotation"]]
            } else {
                target["extension"] = [["url": "https://example.org/unknown-device-extension", "valueString": "additional"]]
            }
        } else {
            switch role {
            case "host":
                target.removeValue(forKey: "version")
            case "application":
                target.removeValue(forKey: "deviceName")
            case "recording":
                var versions = try #require(target["version"] as? [[String: Any]])
                versions.append(try #require(versions.first))
                target["version"] = versions
            default:
                // The graph enforces the fixed quantity unit before profile inspection. A missing
                // vital-signs category leaves the exact reference and graph intact but fails the target profile.
                target.removeValue(forKey: "category")
            }
        }
        entries[targetIndex]["resource"] = target
        return (entries, try #require(entries[targetIndex]["fullUrl"] as? String))
    }

    private func verifyTargetDeferral(entries: [[String: Any]], role: String, targetURL: String, unresolved: Bool) throws {
        let input = try bytes(entries: entries)
        let checked = try ExchangeGraph(validating: input, kind: .active)
        let result = WearableProfileValidator.validate(graph: checked)
        #expect(result == WearableProfileValidator.validate(graphJSON: input, kind: .active))
        #expect(result.outcome == (unresolved ? .indeterminate : .invalid), "\(role) \(result.diagnostics)")
        let expected: Set<String>
        switch role {
        case "host":
            expected = [
                "profile.device-parent-coverage", "profile.gateway-application-target-coverage",
                "profile.provenance-assembler-target", "profile.provenance-target-coverage"
            ]
        case "application":
            expected = [
                "profile.gateway-application-target-coverage", "profile.provenance-assembler-target", "profile.provenance-target-coverage"
            ]
        case "recording":
            expected = ["profile.recording-device-target-coverage", "profile.provenance-target-coverage"]
        default:
            expected = ["profile.provenance-target-coverage"]
        }
        let edgeCodes: Set<String> = [
            "profile.device-parent-coverage", "profile.gateway-application-target-coverage", "profile.recording-device-target-coverage",
            "profile.provenance-assembler-target", "profile.provenance-target-coverage"
        ]
        #expect(Set(result.diagnostics.map(\.code)).intersection(edgeCodes) == expected, "\(role) \(result.diagnostics)")
        let original = try #require(entries.firstIndex { $0["fullUrl"] as? String == targetURL })
        #expect(result.diagnostics.contains {
            !edgeCodes.contains($0.code) && $0.location.hasPrefix("Bundle.entry[\(original)].resource")
        })
        #expect(checked.json == input)
        if role == "output", !unresolved {
            #expect(result.diagnostics.contains { $0.code == "profile.vital-sign-category" && $0.location == "Bundle.entry[\(original)].resource.category" })
        }
    }

    @Test
    func originalTargetIdentityCannotBeSubstituted() throws {
        let input = try bytes(entries: withoutDeviceDisplays())
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let parsed = try LosslessJSONValue(parsing: input)
        guard case .object(let root) = parsed, case .array(var rawEntries)? = root["entry"] else {
            Issue.record("Expected the original Bundle entry array")
            return
        }
        let entries = try #require(graph.bundle.entry)
        let host = try #require(entries.firstIndex {
            if case .device(let device)? = $0.resource {
                return device.meta?.profile == [Profile.groveHostDevice]
            }
            return false
        })
        guard case .object(var altered) = rawEntries[host] else {
            Issue.record("Expected the original Host entry")
            return
        }
        altered["fullUrl"] = .string("urn:uuid:00000000-0000-4000-8000-000000000000")
        rawEntries[host] = .object(altered)
        var mismatched = root
        mismatched["entry"] = .array(rawEntries)
        let result = WearableProfileValidator.validate(graph: graph, original: .object(mismatched), requiredCodeSets: [:])
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains {
            $0.code == "profile.target-entry-identity" && $0.location == "Bundle.entry[\(host)].resource"
        })
        #expect(result.diagnostics.contains { $0.code == "profile.device-parent-coverage" })
        #expect(result.diagnostics.contains { $0.code == "profile.provenance-assembler-target" })
        #expect(result.diagnostics.contains { $0.code == "profile.graph-coverage" })
    }

    @Test
    func originalIndexRejectsAnAmbiguousResolution() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let entries = try #require(graph.bundle.entry)
        let index = try #require(entries.indices.first)
        let literal = try #require(entries[index].fullUrl?.value?.url.absoluteString)
        let unique = ExchangeGraph.ReferenceResolutionContext(entries: entries)
        #expect(unique.entryIndex(for: literal) == index)
        let ambiguous = ExchangeGraph.ReferenceResolutionContext(entries: entries + [entries[index]])
        #expect(ambiguous.entryIndex(for: literal) == nil)
    }
}
