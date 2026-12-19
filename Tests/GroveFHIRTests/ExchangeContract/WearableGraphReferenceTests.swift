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
        #expect(result.diagnostics.map(\.code) == ["profile.graph-coverage"], "\(result.diagnostics)")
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
        #expect(missingEvidence.diagnostics.contains { $0.code == "profile.required-terminology" })
        let withEvidence = WearableProfileValidator.validate(
            graph: graph,
            requiredCodeSets: ["http://hl7.org/fhir/ValueSet/timezones": [Data("Etc/UTC".utf8)]]
        )
        #expect(withEvidence.outcome == .indeterminate)
        #expect(withEvidence.diagnostics.map(\.code) == ["profile.graph-coverage", "profile.timezone-offset"])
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
