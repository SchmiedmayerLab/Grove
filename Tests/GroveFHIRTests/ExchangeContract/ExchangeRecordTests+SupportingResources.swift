//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
import ModelsR4
import Testing


extension ExchangeRecordTests {
    @Test("Every content key of a record recomputes from what it carries")
    func derivedKeysRecompute() throws {
        let assembler = try Fixtures.assembler(studies: [Fixtures.enrollment()])
        var device = RecordingDevice()
        device.name = "Strap"
        let record = try Fixtures.record(recordingDevice: device, assembler: assembler)
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        try graph.validateDerivedKeys(in: Fixtures.identityScope)
    }

    @Test("A bundled Patient is a content-keyed node, and every record states it the same way")
    func bundledPatient() throws {
        let identifier = try Fixtures.subject().identifier
        let subject = Subject.bundled(identifier, Patient(identifier: [identifier.fhirIdentifier]))
        let assembler = try Fixtures.assembler(subject: subject, studies: [Fixtures.enrollment()])
        let first = try Fixtures.record(assembler: assembler)
        let second = try Fixtures.record(nativeRecordID: "record-2", assembler: assembler)
        #expect(first.subject == identifier)
        #expect(first.sharedNodeFullURLs == second.sharedNodeFullURLs)
        try ExchangeGraph(validating: first.json, kind: .active).validateDerivedKeys(in: Fixtures.identityScope)
    }

    @Test("A bundled Patient names exactly one pseudonym, the subject its records state")
    func bundledPatientNamesOnePseudonym() throws {
        let identifier = try Fixtures.subject().identifier
        let subject = Subject.bundled(identifier, Patient(identifier: [identifier.fhirIdentifier]))
        let record = try Fixtures.record(assembler: Fixtures.assembler(subject: subject, studies: [Fixtures.enrollment()]))
        let index = try #require(try Fixtures.resources(of: record).firstIndex { $0["resourceType"] as? String == "Patient" })
        let reserved = Canonicals.identifierRoleCodeSystemValue
        let cases: [(String, ([[String: Any]]) -> [[String: Any]])] = [
            ("a medical record number", { $0 + [["system": "https://hospital.example.org/mrn", "value": "mrn-7"]] }),
            ("no pseudonym", { $0.filter { $0["type"] != nil } }),
            ("a reserved system", { $0.map { $0["type"] == nil ? ["system": reserved, "value": "p-1"] : $0 } }),
            ("a relative system", { $0.map { $0["type"] == nil ? ["system": "participant", "value": "p-1"] : $0 } })
        ]
        for (name, change) in cases {
            let tampered = try Fixtures.json(of: record, changing: "Patient") { patient in
                patient["identifier"] = change(patient["identifier"] as? [[String: Any]] ?? [])
            }
            #expect("\(name)") {
                try ExchangeGraph(validating: tampered, kind: .active)
            } throws: { error in
                let diagnostic = (error as? ExchangeGraphError)?.diagnostic
                return diagnostic?.code == "mobile-exchange.patient-pseudonym"
                    && diagnostic?.location == "Bundle.entry[\(index)].resource.identifier"
            }
        }
    }

    @Test("A bundled Patient that names another participant than the records is refused")
    func bundledPatientNamesTheRecordsSubject() throws {
        let identifier = try Fixtures.subject().identifier
        let subject = Subject.bundled(identifier, Patient(identifier: [identifier.fhirIdentifier]))
        let record = try Fixtures.record(assembler: Fixtures.assembler(subject: subject))
        let resources = try Fixtures.resources(of: record)
        let index = try #require(resources.firstIndex { $0["resourceType"] as? String == "Patient" })
        let patientURL = try #require(
            (resources.first { $0["resourceType"] as? String == "Observation" }?["subject"] as? [String: Any])?["reference"] as? String
        )
        // The Observation names the pseudonym identifier-only, and reaches the Patient, which names participant-999, as its
        // performer.
        var root = try #require(try JSONSerialization.jsonObject(with: record.json) as? [String: Any])
        var entries = root["entry"] as? [[String: Any]] ?? []
        for position in entries.indices {
            guard var resource = entries[position]["resource"] as? [String: Any] else {
                continue
            }
            switch resource["resourceType"] as? String {
            case "Observation":
                resource["subject"] = ["type": "Patient", "identifier": ["system": identifier.system.rawValue, "value": identifier.value]]
                resource["performer"] = [["reference": patientURL]]
            case "Patient":
                resource["identifier"] = (resource["identifier"] as? [[String: Any]] ?? []).map {
                    $0["type"] == nil ? ["system": identifier.system.rawValue, "value": "participant-999"] : $0
                }
            default:
                continue
            }
            entries[position]["resource"] = resource
        }
        root["entry"] = entries
        let tampered = try JSONSerialization.data(withJSONObject: root)
        #expect {
            try ExchangeGraph(validating: tampered, kind: .active)
        } throws: { error in
            let diagnostic = (error as? ExchangeGraphError)?.diagnostic
            return diagnostic?.code == "mobile-exchange.patient-pseudonym"
                && diagnostic?.location == "Bundle.entry[\(index)].resource.identifier"
        }
    }

    @Test("An active record that states no subject cannot recompute its content snapshots, and is refused")
    func subjectlessSnapshotsFailClosed() throws {
        let assembler = try Fixtures.assembler()
        var draft = try Fixtures.draft(assembler: assembler)
        draft.outputs[0].links.remove(.subject)
        let record = try assembler.assemble(draft).record
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        #expect {
            try graph.validateDerivedKeys(in: Fixtures.identityScope)
        } throws: { error in
            let diagnostic = (error as? ExchangeGraphError)?.diagnostic
            return diagnostic?.code == "mobile-exchange.content-snapshot-key"
                && diagnostic?.location.hasSuffix(".extension.valueIdentifier.value") == true
        }
    }

    @Test("A retraction checks its Device snapshots for shape only, as nothing in it states their subject")
    func retractionSnapshotsAreShapeOnly() throws {
        let retraction = try Fixtures.retraction()
        try ExchangeGraph(validating: retraction.json, kind: .retraction).validateDerivedKeys(in: Fixtures.identityScope)
        let changed = try Fixtures.json(of: retraction, changing: "Device") { device in
            device["meta"] = (device["meta"] as? [String: Any] ?? [:]).merging(
                ["tag": [["system": "https://example.org/tag", "code": "changed"]]]
            ) { $1 }
        }
        try ExchangeGraph(validating: changed, kind: .retraction).validateDerivedKeys(in: Fixtures.identityScope)
    }

    @Test("Study nodes carry their context-snapshot Identifier, and a new revision is a new node")
    func studyNodes() throws {
        let record = try Fixtures.record(assembler: Fixtures.assembler(studies: [Fixtures.enrollment()]))
        for type in ["ResearchStudy", "ResearchSubject", "PlanDefinition"] {
            let resource = try #require(try Fixtures.resources(of: record).first { $0["resourceType"] as? String == type })
            let identifiers = try #require(resource["identifier"] as? [[String: Any]])
            let roles = identifiers.compactMap { (($0["type"] as? [String: Any])?["coding"] as? [[String: Any]])?.first?["code"] as? String }
            #expect(roles == ["context-snapshot"])
        }
        let revised = try Fixtures.record(assembler: Fixtures.assembler(studies: [Fixtures.enrollment(protocolVersion: "2.0")]))
        #expect(revised.sharedNodeFullURLs != record.sharedNodeFullURLs)
    }

    @Test("A changed host is a new host and a new application, which names it")
    func hostFoldsIntoApplication() throws {
        let record = try Fixtures.record()
        let updated = try Fixtures.record(assembler: Fixtures.assembler(operatingSystemVersion: "26.1.0"))
        #expect(updated.sharedNodeFullURLs.isDisjoint(with: record.sharedNodeFullURLs))
    }

    @Test("Records of two subjects share no snapshot, however alike their content")
    func snapshotsAreScopedToTheSubject() throws {
        let first = try Fixtures.record()
        let second = try Fixtures.record(assembler: Fixtures.assembler(subject: Fixtures.subject("participant-002")))
        #expect(first.sharedNodeFullURLs.isDisjoint(with: second.sharedNodeFullURLs))
    }

    @Test("A recording Device needs no unit: it always carries its snapshot, and its unit only with a token")
    func recordingDeviceIdentities() throws {
        var device = RecordingDevice()
        device.name = "Strap"
        let snapshotOnly = try recordingDevice(of: Fixtures.record(recordingDevice: device))
        #expect(roles(of: snapshotOnly) == ["device-snapshot"])

        device.stableUnitToken = "token"
        device.tokenScope = "org.example.writer"
        let unit = try recordingDevice(of: Fixtures.record(recordingDevice: device))
        #expect(roles(of: unit) == ["device-snapshot", "recording-device"])
    }

    @Test("A unit token needs a scope, which says who assigned it")
    func unitTokenNeedsAScope() throws {
        var device = RecordingDevice()
        device.stableUnitToken = "token"
        #expect(throws: ExchangeIdentityError.emptyComponent("recording-device.token-scope")) {
            try Fixtures.record(recordingDevice: device)
        }
    }

    @Test("A recording Device states every fact, each where the catalog maps it")
    func recordingDeviceFacts() throws {
        var device = RecordingDevice()
        device.name = "My Watch"
        device.manufacturer = "Apple"
        device.model = "Apple Watch"
        device.productType = "Watch7,1"
        device.systemName = "watchOS"
        device.systemVersion = "26.0"
        device.hardwareVersion = "hw"
        device.firmwareVersion = "fw"
        device.softwareVersion = "sw"
        device.localIdentifier = "local"
        device.udiDeviceIdentifier = "udi-di"
        device.udiProductionIdentifier = "udi-pi"
        device.serialNumber = "serial"
        let resource = try recordingDevice(of: Fixtures.record(recordingDevice: device))
        #expect(resource["manufacturer"] as? String == "Apple")
        #expect(resource["modelNumber"] as? String == "Watch7,1")
        #expect(resource["serialNumber"] as? String == "serial")
        let names = try #require(resource["deviceName"] as? [[String: Any]])
        #expect(names.compactMap { $0["type"] as? String } == ["user-friendly-name", "model-name"])
        #expect(names.compactMap { $0["name"] as? String } == ["My Watch", "Apple Watch"])
        let versions = try #require(resource["version"] as? [[String: Any]])
        #expect(versions.compactMap { $0["value"] as? String } == ["hw", "fw", "sw", "watchOS", "26.0"])
        let carrier = try #require((resource["udiCarrier"] as? [[String: Any]])?.first)
        #expect(carrier["deviceIdentifier"] as? String == "udi-di")
        let production = try #require((carrier["extension"] as? [[String: Any]])?.first)
        #expect(production["valueString"] as? String == "udi-pi")

        let identifiers = try #require(resource["identifier"] as? [[String: Any]])
        let local = try #require(identifiers.first { $0["value"] as? String == "local" })
        let coding = try #require(((local["type"] as? [String: Any])?["coding"] as? [[String: Any]])?.first)
        #expect(coding["code"] as? String == "device-local-identifier")
        #expect(coding["system"] as? String == Canonicals.groveDeviceIdentifierType.value?.url.absoluteString)
        #expect(local["system"] as? String == "https://study.example.org/fhir/NamingSystem/grove-device-local-identifier")
    }

    @Test("A source's one model is the Device's model number")
    func modelWithoutProductType() throws {
        var device = RecordingDevice()
        device.model = "HRM-2"
        let resource = try recordingDevice(of: Fixtures.record(recordingDevice: device))
        #expect(resource["modelNumber"] as? String == "HRM-2")
        #expect(resource["deviceName"] == nil)
    }

    @Test("A blank fact counts as unset")
    func blankFacts() throws {
        var device = RecordingDevice()
        device.name = " "
        device.localIdentifier = ""
        let resource = try recordingDevice(of: Fixtures.record(recordingDevice: device))
        #expect(resource["deviceName"] == nil)
        #expect(roles(of: resource) == ["device-snapshot"])
        #expect((resource["identifier"] as? [[String: Any]])?.count == 1)
    }

    @Test("Equal facts are one snapshot, and changed firmware a new one")
    func snapshotsFollowContent() throws {
        var device = RecordingDevice()
        device.firmwareVersion = "1"
        let first = try Fixtures.record(recordingDevice: device)
        let second = try Fixtures.record(nativeRecordID: "record-2", recordingDevice: device)
        device.firmwareVersion = "2"
        let updated = try Fixtures.record(nativeRecordID: "record-3", recordingDevice: device)
        #expect(first.sharedNodeFullURLs == second.sharedNodeFullURLs)
        #expect(first.sharedNodeFullURLs != updated.sharedNodeFullURLs)
    }

    private func recordingDevice(of record: ExchangeRecord) throws -> [String: Any] {
        let profile = Profile.groveRecordingDevice.value?.url.absoluteString ?? ""
        return try #require(try Fixtures.resources(of: record).first { resource in
            ((resource["meta"] as? [String: Any])?["profile"] as? [String])?.contains(profile) == true
        })
    }

    private func roles(of resource: [String: Any]) -> [String] {
        (resource["identifier"] as? [[String: Any]] ?? []).compactMap { identifier in
            let codings = (identifier["type"] as? [String: Any])?["coding"] as? [[String: Any]] ?? []
            return codings.first { $0["system"] as? String == Canonicals.identifierRoleCodeSystemValue }?["code"] as? String
        }
    }
}
