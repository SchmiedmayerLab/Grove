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

struct WearableGraphReferenceTests {
    private typealias Fixtures = ExchangeRecordFixtures

    private struct DeviceCopyOwner {
        static let host = Self(
            identity: ["org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device", "0.10.0"],
            rules: [
                .init(id: 16125, fingerprint: "ebacc0509180538b8fb1475699893ee3feb612b6bb7cec8bd7e1376031f69bd1"),
                .init(id: 16211, fingerprint: "0272d54cac1994493423bb2bd2f4fd1aa4ccd5c7b9942318a11b7aec950f03fe")
            ],
            referenceIDs: [4050, 4070],
            referenceFingerprints: [
                "1190e6b1d3c5e8074920ac5d535af88cb793043e6eed63cd7b79f4a9a2d41321",
                "94d30cb49f9666adde7257ddbc104472a0610e15f9ba8305b032afc8e2fe96bc"
            ]
        )

        static let recording = Self(
            identity: ["org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-recording-device", "0.10.0"],
            rules: [
                .init(id: 16125, fingerprint: "0f054ed4d50ab130624a5679e793a43ef6f6542b63b800c58558eb2970d70599"),
                .init(id: 16211, fingerprint: "304fad82c879db7ec526ba099afd5cbd72c6d5a1f277133d1a8cd00bda91a62c")
            ],
            referenceIDs: [4050, 4070],
            referenceFingerprints: [
                "2fdea42952069df50e62a371fb961c127fea72c8755922d13a4c65f3928d8f6d",
                "7ee066a4639fec78297141df4d444bd6a8184e4e9d65bae970fcc8aa8ef26fc5"
            ]
        )

        static let healthKitApplication = Self(
            identity: ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-application-device", "0.10.0"],
            rules: [
                .init(id: 2844, fingerprint: "e61ca49def5ab33c264839387091e43c2b38542848965a3c4f676a8c84666e40")
            ],
            referenceIDs: [779],
            referenceFingerprints: [
                "5f56c1d4309dae43643ede6bab5ad8615137f5c6aba59e3f6fbbabe6022ff17a"
            ]
        )

        static let groveApplication = Self(
            identity: ["org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device", "0.10.0"],
            rules: [
                .init(id: 16125, fingerprint: "b658ffcab6110cfe26561c7edadb540a3686a6bb9c5e3dfd7816be86619cff0f"),
                .init(id: 2844, fingerprint: "2cea71305e2cdec77daee66f895d96936b4945434981050e171c7423632d7e2e")
            ],
            referenceIDs: [4050, 779],
            referenceFingerprints: [
                "41392f8342f654fbb934d848d3fe7a191569659b5cf7d1f19e363c99999fa147",
                "f6ba86226f037e902160f0ae8a9d2da10f75d27bcdbceb1cb1d05a6aac5ad4f4"
            ]
        )

        let identity: [String]
        let rules: [ProfileRuleIdentity]
        let referenceIDs: [Int]
        let referenceFingerprints: [String]
    }

    private static let exactWearableCorpus = ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"]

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
    func hostSnapshotCopyRetainsBothBindingsAtTheOriginalOccurrence() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let host = try #require(graph.bundle.entry?.firstIndex {
            if case .device(let device)? = $0.resource {
                return device.meta?.profile == [Profile.groveHostDevice]
            }
            return false
        })
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspected.evidence)
        let canonical = try #require(Profile.groveHostDevice.value?.url.absoluteString)
        let copy = try #require(evidence.deviceIdentifierCopies.first { $0.findings.first?.entryIndices == [host] })
        #expect(copy.identity[1] == canonical)
        #expect(copy.findings.map(\.rule.id) == [16125, 16211])
        #expect(copy.findings.allSatisfy { $0.entryIndices == [host] && $0.resourceLocation == "identifier[0].type" && $0.status == .verified })
        #expect(copy.verifiedReferences.map(\.id) == [4050, 4070])
        #expect(copy.unverifiedReferenceCount > 0 && !copy.complete && !evidence.complete)
        #expect(inspected.result.outcome == .indeterminate && !WearableProfileValidator.admissionQualified)

        let entries = try #require(LosslessJSONValue(parsing: graph.json).object?["entry"]?.array)
        let entry = try #require(entries[host].object)
        let resource = try #require(entry["resource"]?.object)
        let identifier = try #require(resource["identifier"]?.array?.first?.object)
        let type = try #require(identifier["type"]?.object)
        let coding = try #require(type["coding"]?.array?.first?.object)
        let foreign = identifier.merging(["value": .string("v0:key:2:" + String(repeating: "a", count: 43))]) { _, new in new }
        let metadata = coding.merging(["_code": .object(["id": .string("shadow")])]) { _, new in new }
        let decorated = identifier.merging(["type": .object(["coding": .array([.object(metadata)])])]) { _, new in new }
        let translated = identifier.merging(["type": .object(["coding": .array([.object(coding), .object(coding)])])]) { _, new in new }
        for fields: [String: LosslessJSONValue] in [
            ["identifier": .array([.object(identifier), .object(identifier)])],
            ["identifier": .array([.object(foreign)])],
            ["identifier": .array([.object(decorated)])],
            ["identifier": .array([.object(translated)])],
            ["meta": .object(["profile": .array([.string(canonical + "-foreign")])])],
            ["meta": .object(["profile": .array([.string(canonical + "|0.10.0")])])],
            ["meta": .object(["profile": .array([.string(canonical), .string(canonical + "-foreign")])])],
            ["meta": .object([:])]
        ] {
            let changed = resource.merging(fields) { _, new in new }
            let changedEntry = entry.merging(["resource": .object(changed)]) { _, new in new }
            #expect(BundleWrittenEntryChecks.deviceIdentifierCopy(in: changedEntry, at: host, canonical: canonical) == nil)
        }
        let key = try #require(entry["extension"]?.array?.first)
        let duplicate = entry.merging(["extension": .array([key, key])]) { _, new in new }
        #expect(BundleWrittenEntryChecks.deviceIdentifierCopy(in: duplicate, at: host, canonical: canonical) == nil)
        let recording = try #require(Profile.groveRecordingDevice.value?.url.absoluteString)
        let siblingCode = coding.merging(["code": .string("recording-device")]) { _, new in new }
        let sibling = identifier.merging(["type": .object(["coding": .array([.object(siblingCode)])])]) { _, new in new }
        let shadow: LosslessJSONValue = .object(["id": .string("shadow")])
        let ambiguousCodings: [LosslessJSONValue] = [
            .object(siblingCode), .array([]), .array([.object(siblingCode), .null]),
            .array([.object(siblingCode.filter { $0.key != "code" }.merging(["_code": shadow]) { _, new in new })]),
            .array([.object(siblingCode.merging(["_system": shadow]) { _, new in new })]),
            .array([.object(siblingCode.merging(["system": .boolean(false)]) { _, new in new })]),
            .array([.object(siblingCode.merging(["code": .string(" device-snapshot")]) { _, new in new })])
        ]
        let ambiguousSiblings = [
            decorated,
            sibling.merging(["_type": shadow]) { _, new in new },
            sibling.merging(["type": .null]) { _, new in new },
            sibling.merging(["type": .object(["_coding": .array([shadow])])]) { _, new in new }
        ] + ambiguousCodings.map { written in
            sibling.merging(["type": .object(["coding": written])]) { _, new in new }
        }
        let cases: [([String: LosslessJSONValue], String?)] = [(sibling, "identifier[1].type")]
            + ambiguousSiblings.map { ($0, nil) }
        for (first, expectedLocation) in cases {
            let changed = resource.merging([
                "meta": .object(["profile": .array([.string(recording)])]),
                "identifier": .array([.object(first), .object(identifier)])
            ]) { _, new in new }
            let changedEntry = entry.merging(["resource": .object(changed)]) { _, new in new }
            let recordingCopy = BundleWrittenEntryChecks.deviceIdentifierCopy(in: changedEntry, at: host, canonical: recording)
            #expect(recordingCopy?.findings.first?.resourceLocation == expectedLocation)
        }
    }

    @Test(.enabled(if: WearableGraphReferenceTests.exactWearableCorpus != nil))
    func exactWearableInputsReportDeviceSnapshotCopiesByOwner() throws {
        let corpus = URL(fileURLWithPath: try #require(Self.exactWearableCorpus))
        struct Fixture {
            let name: String
            let digest: String
            let devices: [(Int, DeviceCopyOwner)]
        }
        let fixtures: [Fixture] = [
            .init(name: "healthkit-retained.json", digest: "f394fba24dcb14c40112ccbeeb049bc83d9f667a5e076ad7395e155ccb15b854", devices: [(4, .recording), (5, .host), (6, .healthKitApplication), (7, .host), (8, .healthKitApplication)]),
            .init(name: "withings-serving-heart-rate.json", digest: "db49626c2f503b65a3202417808a15dc28a2f68a8bdd367c6589a31811e2a463", devices: [(1, .host), (2, .groveApplication)]),
            .init(name: "withings-serving-blood-pressure.json", digest: "5392ea0ab7fa2646b285847c50f274788d8800c355d44a16cf746bbc39d6dc78", devices: [(1, .host), (2, .groveApplication)])
        ]
        for fixture in fixtures {
            let input = try Data(contentsOf: corpus.appendingPathComponent(fixture.name))
            let digest = SHA256.hash(data: input)
            try #require(digest.map { String(format: "%02x", $0) }.joined() == fixture.digest)
            let graph = try ExchangeGraph(validating: input, kind: .active)
            let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
            let evidence = try #require(inspection.evidence)
            try checkAssemblerStatuses(evidence, healthKit: fixture.name == "healthkit-retained.json")
            let copies = evidence.deviceIdentifierCopies
            #expect(graph.json == input && evidence.bundleSHA256 == Data(digest))
            #expect(WearableProfileValidator.validate(graphJSON: input, kind: .active).outcome == .indeterminate)
            #expect(inspection.result.outcome == .indeterminate && !evidence.complete)
            try #require(copies.count == fixture.devices.count)
            for (copy, (index, owner)) in zip(copies, fixture.devices) {
                #expect(copy.identity == owner.identity)
                #expect(copy.findings.map(\.rule) == owner.rules)
                #expect(copy.findings.allSatisfy {
                    $0.status == .verified && $0.entryIndices == [index] && $0.resourceLocation == "identifier[0].type"
                })
                #expect(copy.verifiedReferences.map(\.id) == owner.referenceIDs)
                #expect(copy.verifiedReferences.map(\.fingerprint) == owner.referenceFingerprints)
                #expect(copy.unverifiedReferenceCount > 0 && !copy.complete)
            }
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    private func checkAssemblerStatuses(_ evidence: BundleRuleEvidence, healthKit: Bool) throws {
        let core = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/Device", "4.0.1"]
        let application = healthKit ? DeviceCopyOwner.healthKitApplication : DeviceCopyOwner.groveApplication
        let entries = healthKit ? [5, 5, 6, 6] : [1, 1, 2, 2]
        let reports = evidence.deviceStatuses
        try #require(reports.map(\.identity) == [DeviceCopyOwner.host.identity, core, application.identity, core])
        for (report, index) in zip(reports, entries) {
            #expect(report.findings.map(\.rule.id) == [2984, 2985, 2988, 2989, 2990])
            #expect(report.findings.allSatisfy {
                $0.entryIndices == [index] && $0.resourceLocation == "status" && $0.status == .verified
            })
            #expect(report.verifiedReferences.map(\.id) == [816, 817])
            #expect(!report.complete && report.unmappedRuleCount > 0 && report.unverifiedReferenceCount > 0)
        }
        let coverage = try #require(evidence.provenances.first?.activeCoverage)
        #expect(Set([1617, 1665]).isSubset(of: coverage.unresolvedRuleIDs))
        #expect(Set([375, 396]).isSubset(of: coverage.unresolvedReferenceIDs))
    }

    @Test
    func deviceStatusRequiresOneOriginalUnextendedMember() throws {
        let canonical = DeviceCopyOwner.host.identity[1]
        var resource: [String: LosslessJSONValue] = [
            "resourceType": .string("Device"), "meta": .object(["profile": .array([.string(canonical)])]),
            "status": .string("active")
        ]
        func reports(_ claim: String) -> [BundleRuleEvidence.Profile] {
            BundleWrittenEntryChecks.deviceStatuses(.object(resource), at: 5, canonical: claim)
        }
        let valid = reports(canonical)
        try #require(valid.count == 2)
        #expect(valid[0].findings.map(\.rule) != valid[1].findings.map(\.rule))
        #expect(valid[0].verifiedReferences != valid[1].verifiedReferences)
        #expect(reports(DeviceCopyOwner.groveApplication.identity[1]).isEmpty)
        resource["_status"] = .object(["id": .string("extra")])
        #expect(reports(canonical).isEmpty)
        resource["_status"] = nil
        for invalid: LosslessJSONValue? in [nil, .null, .string("unsupported"), .string(" active"), .array([.string("active")])] {
            resource["status"] = invalid
            #expect(reports(canonical).isEmpty)
        }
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
