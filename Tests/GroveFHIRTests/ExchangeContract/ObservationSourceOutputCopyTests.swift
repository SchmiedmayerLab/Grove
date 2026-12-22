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
            #expect(coverage.unresolvedReferenceIDs == references.filter { !verified.contains($0) })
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
