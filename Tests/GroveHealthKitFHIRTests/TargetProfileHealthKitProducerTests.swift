//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
import GroveFHIRContract
import ModelsR4
import Testing

struct TargetProfileHealthKitProducerTests {
    // Use the actual producer bytes for the conformance vector and the pinned exporter case.
    static func inspectCanonical(_ bytes: Data, expectsGateway: Bool) throws {
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let entries = try #require(graph.bundle.entry)
        #expect(entries.count == 5)
        let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
        #expect(result == WearableProfileValidator.validate(graph: graph))
        #expect(graph.json == bytes)
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!result.diagnostics.contains { $0.code == "profile.device-parent-coverage" })
        #expect(result.diagnostics.contains { $0.code == "profile.recording-device-target-coverage" })
        #expect(result.diagnostics.contains { $0.code == "profile.gateway-application-target-coverage" } == expectsGateway)
        #expect(result.diagnostics.contains { $0.code == "profile.provenance-assembler-target" })
        #expect(result.diagnostics.contains { $0.code == "profile.provenance-target-coverage" })
        let attributed = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        #expect(attributed.result == result)
        let evidence = try #require(attributed.evidence)
        #expect(!evidence.complete)
        let provenance = try #require(evidence.provenances.first)
        #expect(evidence.provenances.count == 1)
        #expect(provenance.profile?.findings.map(\.rule.id) == [1478, 1479, 1694, 1770])
        #expect(provenance.targets.contains { $0.status == .unresolved && $0.location.hasPrefix("Provenance.target") })
        #expect(provenance.targets.contains { $0.status == .unresolved && $0.location.hasPrefix("Provenance.agent") })
        #expect(provenance.referenceObligations.allSatisfy { !$0.complete })
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func freshCanonicalAppleWatchExporterTargetProof() async throws {
        let fixture = try #require(GoldenCase.exporter.first { $0.name == "exporter-default-apple-watch-heart-rate" })
        let record = try await fixture.output().record
        let repeated = try await fixture.output().record
        #expect(record.json == repeated.json)
        try Self.inspectCanonical(record.json, expectsGateway: false)
    }
}

#endif
