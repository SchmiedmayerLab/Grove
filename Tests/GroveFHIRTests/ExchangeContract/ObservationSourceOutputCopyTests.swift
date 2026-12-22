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
