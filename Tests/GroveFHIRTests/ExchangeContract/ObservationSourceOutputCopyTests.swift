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

struct ObservationSourceOutputCopyTests {
    private struct Fixture {
        let name: String
        let sha256: String
        let owners: [String]
    }

    private static let corpus = ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"]
    private static let fixtures: [Fixture] = [
        .init(
            name: "healthkit-retained.json",
            sha256: "f394fba24dcb14c40112ccbeeb049bc83d9f667a5e076ad7395e155ccb15b854",
            owners: ["grove-mobile-heart-rate", "healthkit-observation"]
        ),
        .init(
            name: "withings-serving-heart-rate.json",
            sha256: "db49626c2f503b65a3202417808a15dc28a2f68a8bdd367c6589a31811e2a463",
            owners: ["grove-mobile-heart-rate", "withings-observation"]
        ),
        .init(
            name: "withings-serving-blood-pressure.json",
            sha256: "5392ea0ab7fa2646b285847c50f274788d8800c355d44a16cf746bbc39d6dc78",
            owners: ["grove-mobile-blood-pressure", "withings-observation"]
        )
    ]

    @Test(.enabled(if: ObservationSourceOutputCopyTests.corpus != nil))
    func originalBundlesKeepSourceOutputBindingsInTheirDirectOwners() throws {
        for fixture in Self.fixtures {
            let bytes = try input(fixture)
            let graph = try ExchangeGraph(validating: bytes, kind: .active)
            let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
            let evidence = try #require(inspected.evidence)
            let copies = evidence.observationSourceOutputCopies
            #expect(graph.json == bytes && evidence.bundleSHA256 == Data(SHA256.hash(data: bytes)))
            #expect(inspected.result.outcome == .indeterminate && !evidence.complete)
            #expect(WearableProfileValidator.validate(graph: graph).outcome == .indeterminate)
            #expect(copies.map { $0.identity[1].split(separator: "/").last.map(String.init) ?? "" } == fixture.owners)
            for copy in copies {
                let healthKit = copy.identity[1].hasSuffix("/healthkit-observation")
                let plan = try #require(GeneratedProfileValidation.observationSourceOutputCopies[copy.identity[1]])
                #expect(copy.identity == plan.identity)
                #expect(copy.findings.map(\.rule.id) == (healthKit ? [866] : [761, 866]))
                #expect(copy.verifiedReferences.map(\.id) == (healthKit ? [236] : [225, 236]))
                #expect(copy.findings.map(\.rule) == plan.rules && copy.verifiedReferences == plan.references)
                #expect(copy.findings.allSatisfy {
                    $0.status == .verified && $0.entryIndices == [0] && $0.resourceLocation == "identifier[1].type"
                })
                #expect(copy.unverifiedReferenceCount > 0 && !copy.complete)
            }
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(.enabled(if: ObservationSourceOutputCopyTests.corpus != nil))
    func sourceOutputCopyTracksTheOriginalOffsetAndRefusesForeignShapes() throws {
        let input = try input(Self.fixtures[0])
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let typedEntry = try #require(graph.bundle.entry?.first)
        guard case .observation(var typed)? = typedEntry.resource else {
            Issue.record("Expected the original Observation")
            return
        }
        let entries = try #require(LosslessJSONValue(parsing: input).object?["entry"]?.array)
        var entry = try #require(entries.first?.object)
        var resource = try #require(entry["resource"]?.object)
        let identifiers = try #require(resource["identifier"]?.array)
        let typedIdentifiers = try #require(typed.identifier)
        try #require(identifiers.count == 3 && typedIdentifiers.count == 3)
        let reordered = [identifiers[1], identifiers[0], identifiers[2]]
        resource["identifier"] = .array(reordered)
        entry["resource"] = .object(resource)
        #expect(BundleWrittenEntryChecks.sourceOutputCopy(in: entry, typed: typed, at: 0).isEmpty)
        typed.identifier = [typedIdentifiers[1], typedIdentifiers[0], typedIdentifiers[2]]
        let copies = BundleWrittenEntryChecks.sourceOutputCopy(in: entry, typed: typed, at: 0)
        try #require(copies.count == 2)
        #expect(copies.flatMap(\.findings).allSatisfy { $0.resourceLocation == "identifier[0].type" })
        try expectRefusals(entry, resource: resource, typed: typed, identifiers: reordered)
    }

    private func expectRefusals(
        _ entry: [String: LosslessJSONValue], resource: [String: LosslessJSONValue], typed: Observation, identifiers: [LosslessJSONValue]
    ) throws {
        let selected = try #require(identifiers[0].object)
        let metadata = selected.merging(["_type": .object(["id": .string("shadow")])]) { _, new in new }
        let foreign = selected.merging(["value": .string("v0:key:2:" + String(repeating: "a", count: 43))]) { _, new in new }
        let sibling = try #require(identifiers[2].object)
        let untyped = selected.filter { $0.key != "type" }
        let versionedClaims: LosslessJSONValue = .array([
            .string(GeneratedProfileValidation.heartRate.mobileProfile + "|0.10.0"),
            .string(GeneratedProfileValidation.heartRate.healthKitProfile)
        ])
        let controls: [[String: LosslessJSONValue]] = [
            ["identifier": .array([.object(metadata), identifiers[1], identifiers[2]])],
            ["identifier": .array([.object(foreign), identifiers[1], identifiers[2]])],
            ["identifier": .array([identifiers[0], identifiers[0], identifiers[2]])],
            ["identifier": .array([.object(untyped), identifiers[1], .object(sibling)])],
            ["meta": .object(["profile": versionedClaims])],
            ["_identifier": .null]
        ]
        for fields in controls {
            let changed = resource.merging(fields) { _, new in new }
            let changedEntry = entry.merging(["resource": .object(changed)]) { _, new in new }
            #expect(BundleWrittenEntryChecks.sourceOutputCopy(in: changedEntry, typed: typed, at: 0).isEmpty)
        }
    }

    private func input(_ fixture: Fixture) throws -> Data {
        let corpus = URL(fileURLWithPath: try #require(Self.corpus))
        let bytes = try Data(contentsOf: corpus.appendingPathComponent(fixture.name))
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == fixture.sha256)
        return bytes
    }
}


extension ObservationSourceOutputCopyTests {
    @Test(.enabled(if: ObservationSourceOutputCopyTests.corpus != nil))
    func originalBundlesComposeObservationOccurrencesWithoutClosingTargets() throws {
        for fixture in Self.fixtures {
            let bytes = try input(fixture)
            let graph = try ExchangeGraph(validating: bytes, kind: .active)
            let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
            let evidence = try #require(inspection.evidence)
            #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
            #expect(inspection.result.outcome == .indeterminate && !evidence.complete)
            try #require(evidence.observations.count == 1)
            let report = try #require(evidence.observations.first)
            let panel = fixture.owners[0] == "grove-mobile-blood-pressure"
            let expected = [fixture.owners[0], panel ? "bp" : "heartrate", "vitalsigns", fixture.owners[1]]
            let owners = report.applications.map { String($0.structure.identity[1].split(separator: "/").last ?? "") }
            try #require(owners == expected)
            #expect(report.entryIndex == 0 && report.scopedValidation.outcome == .valid)
            #expect((report.heartRate == nil) == panel)
            let written = try #require(LosslessJSONValue(parsing: bytes).object?["entry"]?.array?.first?.object?["resource"])
            try checkObservationApplications(report, original: written, copies: evidence.observationSourceOutputCopies)
            let mobile = report.applications[0]
            #expect(mobile.coverage.verifiedRuleIDs.contains(958))
            #expect(!mobile.coverage.notApplicableRuleIDs.contains(998))
            #expect(mobile.coverage.unresolvedReferenceIDs.contains(318))
            if panel {
                #expect(!mobile.coverage.notApplicableRuleIDs.contains(1292))
                #expect(mobile.coverage.unresolvedReferenceIDs.contains(151))
                #expect(written.object?["component"]?.array?.count == 2)
            } else {
                #expect(mobile.coverage.verifiedRuleIDs.contains(772))
                let typed = try #require(report.heartRate)
                #expect(typed.observationSHA256 == Data(SHA256.hash(data: written.canonicalBytes())))
                #expect(typed.profiles.first?.findings[.statusBinding]?.passed == true)
            }
            let provenance = try #require(evidence.provenances.first?.activeCoverage)
            let target = fixture.owners[1] == "healthkit-observation" ? 3430 : 4618
            #expect(provenance.unresolvedReferenceIDs.contains(target))
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    private func checkObservationApplications(
        _ report: BundleRuleEvidence.ObservationEvidence, original: LosslessJSONValue, copies: [BundleRuleEvidence.Profile]
    ) throws {
        var conditional = 0
        for application in report.applications {
            let (structure, coverage) = (application.structure, application.coverage)
            let identity = structure.identity
            #expect(structure == StructuralRuleEvaluator.evaluate(original, profileIdentity: identity))
            #expect(application.requiredBindings == RequiredBindingEvaluator.evaluate(original, profileIdentity: identity))
            let categories = [
                coverage.verifiedRuleIDs, coverage.failedRuleIDs, coverage.notApplicableRuleIDs,
                coverage.unresolvedRuleIDs, coverage.annotationRuleIDs, coverage.actorPolicyRuleIDs
            ]
            let ids = categories.flatMap { $0 }
            #expect(ids.count == structure.effectiveRuleCount && Set(ids).count == ids.count)
            #expect(coverage.failedRuleIDs.isEmpty && !coverage.unresolvedRuleIDs.isEmpty)
            let copy = copies.first { $0.identity == identity }
            let references = try #require(GeneratedProfileValidation.wearableObservationScopes[identity]?.references)
            let verified = Set(copy?.verifiedReferences.map(\.id) ?? [])
            let groups = try #require(GeneratedProfileValidation.observationReferenceAbsenceGroups[identity])
            let expected = groups
                .filter { $0.member != "component" || report.heartRate != nil }
                .flatMap(\.references)
                .sorted { $0.id < $1.id }
            #expect(application.inapplicableReferences == expected)
            #expect(expected.count == (report.heartRate == nil ? 38 : 46))
            let absent = Set(expected.map(\.id))
            #expect(verified.isDisjoint(with: absent))
            #expect(coverage.unresolvedReferenceIDs == references.filter { !verified.contains($0) && !absent.contains($0) })
            #expect(Set([159, 161, 297]).isSubset(of: coverage.unresolvedReferenceIDs))
            let occurrences = try conditionalOccurrenceEvidenceIDs(structure, excluding: [])
            let accounted = Set(coverage.verifiedRuleIDs + coverage.notApplicableRuleIDs)
            conditional += occurrences.intersection(accounted).count
        }
        #expect(conditional > 100)
    }

    @Test
    func observationEvidenceRejectsSplicedAndUninspectedEntries() throws {
        let graph = try ExchangeGraph(validating: ExchangeRecordFixtures.record().json, kind: .active)
        let entries = try #require(graph.bundle.entry)
        let root = try #require(LosslessJSONValue(parsing: graph.json).object)
        let raw = try #require(root["entry"]?.array)
        let index = try #require(raw.firstIndex { $0.object?["resource"]?.object?["resourceType"]?.string == "Observation" })
        let proofs = GraphTargetProfileProofs(
            graph: graph, rawEntries: raw, requiredCodeSets: [:], references: .init(entries: entries), recordingTargets: true
        )
        #expect(BundleRuleEvidence.observations(in: root, indices: [index], proofs: proofs).isEmpty)
        let result = try #require(proofs.result(at: index))
        let original = try #require(BundleRuleEvidence.observations(in: root, indices: [index], proofs: proofs).first)
        #expect(original.scopedValidation == result)
        #expect(original.applications.count == 3)
        var header = root
        header["type"] = .string("transaction")
        #expect(BundleRuleEvidence.observations(in: header, indices: [index], proofs: proofs).isEmpty)
        header = root
        header["language"] = .string("fr")
        #expect(BundleRuleEvidence.observations(in: header, indices: [index], proofs: proofs).isEmpty)
        header = root
        header["modifierExtension"] = .array([.object(["url": .string("https://example.org/modifier")])])
        #expect(BundleRuleEvidence.observations(in: header, indices: [index], proofs: proofs).isEmpty)
        let sibling = try #require(raw.indices.first { $0 != index })
        var differentTarget = raw
        differentTarget[sibling] = .null
        var other = root
        other["entry"] = .array(differentTarget)
        #expect(BundleRuleEvidence.observations(in: other, indices: [index], proofs: proofs).isEmpty)
        var entry = try #require(raw[index].object)
        var resource = try #require(entry["resource"]?.object)
        resource["status"] = .string("entered-in-error")
        entry["resource"] = .object(resource)
        var altered = raw
        altered[index] = .object(entry)
        var foreign = root
        foreign["entry"] = .array(altered)
        #expect(BundleRuleEvidence.observations(in: foreign, indices: [index], proofs: proofs).isEmpty)
        let spliced = GraphTargetProfileProofs(
            graph: graph, rawEntries: altered, requiredCodeSets: [:], references: .init(entries: entries), recordingTargets: true
        )
        _ = spliced.result(at: index)
        #expect(BundleRuleEvidence.observations(in: foreign, indices: [index], proofs: spliced).isEmpty)
    }

    @Test
    func cancelledCompositionDiscardsInspectedObservation() async throws {
        try await _Concurrency.Task {
            let graph = try ExchangeGraph(validating: ExchangeRecordFixtures.record().json, kind: .active)
            let entries = try #require(graph.bundle.entry)
            let root = try #require(LosslessJSONValue(parsing: graph.json).object)
            let raw = try #require(root["entry"]?.array)
            let index = try #require(raw.firstIndex { $0.object?["resource"]?.object?["resourceType"]?.string == "Observation" })
            let proofs = GraphTargetProfileProofs(
                graph: graph, rawEntries: raw, requiredCodeSets: [:], references: .init(entries: entries), recordingTargets: true
            )
            _ = try #require(proofs.result(at: index))
            try #require(BundleRuleEvidence.observations(in: root, indices: [index], proofs: proofs).count == 1)
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(BundleRuleEvidence.observations(in: root, indices: [index], proofs: proofs).isEmpty)
        }.value
    }
}


extension ObservationSourceOutputCopyTests {
    @Test
    func referenceGroupsMatchOriginalSnapshotFingerprints() throws {
        // SHA-256 of member:id:fingerprint lines from the pinned inventory, ordered by member and reference ID.
        let digests = [
            "grove-mobile-heart-rate": "f645fc2d1714105ac846950d5c1082e083e4efef3cc97c494c35f79226c8f4b7",
            "grove-mobile-blood-pressure": "e760720596e13f959b876a686de7806b211431beaf68c425554c96a0341bccee",
            "healthkit-observation": "8063eb21a1bbc8dafa6f70c3c6a93eab8bec0eb980a9418e18ec2ad037896cbe",
            "withings-observation": "1cfc62b313e0b25499e8a4c022e54d6e9f5ee116f6535effb057594a9f380880",
            "bp": "102beddde0d865f731a95e13af395e94b3034cefa6aff8964e87b4fe8d14bfc3",
            "heartrate": "f15fcbe0cba2f4cf9f4815bdb36dce7bbd72aa6f6f18c5c43049579659847a88",
            "vitalsigns": "205835778f899a9ce4f584374983518a63c08226ac8df15a228f029a5556c607"
        ]
        let owners = GeneratedProfileValidation.observationReferenceAbsenceGroups
        #expect(owners.count == digests.count)
        for (identity, groups) in owners {
            let name = try #require(identity[1].split(separator: "/").last)
            let expected = try #require(digests[String(name)])
            let rows = groups.flatMap { group in
                group.references.map { "\(group.member):\($0.id):\($0.fingerprint)" }
            }
            let hash = SHA256.hash(data: Data(rows.joined(separator: "\n").utf8))
            #expect(hash.map { String(format: "%02x", $0) }.joined() == expected)
        }
    }

    @Test
    func populatedObservationBranchesKeepTheirOriginalReferences() throws {
        let record = try ExchangeRecordFixtures.record()
        let original = try inspectedObservation(record.json)
        let reference: [String: Any] = [
            "type": "Observation", "identifier": ["system": "https://study.example.org/records", "value": "one"]
        ]
        let linked = try inspectedObservation(ExchangeRecordFixtures.json(of: record, changing: "Observation") {
            $0["performer"] = [["display": "Practitioner"]]
            $0["derivedFrom"] = [reference]
        })
        for application in linked.applications {
            let groups = try #require(GeneratedProfileValidation.observationReferenceAbsenceGroups[application.structure.identity])
            let retained = groups.filter { $0.member == "performer" || $0.member == "derivedFrom" }
            let ids = Set(retained.flatMap(\.references).map(\.id))
            #expect(ids.count == 14 && ids.isSubset(of: application.coverage.unresolvedReferenceIDs))
            #expect(application.inapplicableReferences.count == 32)
        }
        let populated = try ExchangeRecordFixtures.json(of: record, changing: "Observation") { observation in
            observation["performer"] = [["display": "Practitioner"]]
            observation["derivedFrom"] = [reference]
            observation["basedOn"] = [["display": "Order"]]
            observation["partOf"] = [["display": "Procedure"]]
            let component: [String: Any] = ["code": ["text": "Context"], "referenceRange": [["text": "Range"]]]
            observation["component"] = [component]
        }
        let present = try inspectedObservation(populated)
        let direct = try inspectedObservation(ExchangeRecordFixtures.json(of: record, changing: "Observation") {
            $0["referenceRange"] = [["text": "Range"]]
        })
        for application in original.applications {
            let identity = application.structure.identity
            let groups = try #require(GeneratedProfileValidation.observationReferenceAbsenceGroups[identity])
            let all = Set(groups.flatMap(\.references).map(\.id))
            #expect(all.count == 46 && all == Set(application.inapplicableReferences.map(\.id)))
            let reached = try #require(present.applications.first { $0.structure.identity == identity })
            #expect(reached.inapplicableReferences.isEmpty)
            #expect(all.isSubset(of: reached.coverage.unresolvedReferenceIDs))
            let ranges = try #require(groups.first { $0.member == "referenceRange" })
            let root = try #require(direct.applications.first { $0.structure.identity == identity })
            #expect(Set(ranges.references.map(\.id)).isSubset(of: root.coverage.unresolvedReferenceIDs))
            #expect(root.inapplicableReferences.count == 36)
        }
    }

    private func inspectedObservation(_ bytes: Data) throws -> BundleRuleEvidence.ObservationEvidence {
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspection.evidence)
        #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
        #expect(inspection.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(evidence.bundleSHA256 == Data(SHA256.hash(data: bytes)))
        #expect(!evidence.complete && !WearableProfileValidator.admissionQualified)
        return try #require(evidence.observations.first)
    }

    @Test
    func malformedMembersCannotSupplyObservationAbsence() throws {
        let record = try ExchangeRecordFixtures.record()
        let original = try inspectedObservation(record.json)
        let application = try #require(original.applications.first)
        let groups = try #require(GeneratedProfileValidation.observationReferenceAbsenceGroups[application.structure.identity])
        let entries = try #require(LosslessJSONValue(parsing: record.json).object?["entry"]?.array)
        let root = try #require(entries[original.entryIndex].object?["resource"]?.object)
        for group in groups {
            #expect(group.isAbsent(in: root))
            for key in [group.member, "_" + group.member] {
                var altered = root
                altered[key] = .null
                #expect(!group.isAbsent(in: altered))
                let bytes = try ExchangeRecordFixtures.json(of: record, changing: "Observation") { $0[key] = NSNull() }
                #expect(throws: ExchangeGraphError.self) { try ExchangeGraph(validating: bytes, kind: .active) }
            }
        }
        let range = try #require(groups.first { $0.member == "referenceRange" })
        #expect(!range.isAbsent(in: ["component": .array([.object(["_referenceRange": .null])])]))
        #expect(!range.isAbsent(in: ["_component": .null]))
    }

    @Test
    func originalComponentModifierWithholdsObservationEvidence() throws {
        let bytes = try ExchangeRecordFixtures.json(of: ExchangeRecordFixtures.record(), changing: "Observation") {
            let modifier: [String: Any] = ["url": "https://example.org/unknown", "valueBoolean": true]
            let component: [String: Any] = ["code": ["text": "Context"], "modifierExtension": [modifier]]
            $0["component"] = [component]
        }
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        #expect(inspection.evidence?.observations.isEmpty == true)
        #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
        #expect(!WearableProfileValidator.admissionQualified)
    }
}
