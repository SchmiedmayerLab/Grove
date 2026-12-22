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

struct TargetProfileProducerProofTests {
    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["GROVE_TARGET_PROOF_WITHINGS"] != nil
            || ProcessInfo.processInfo.environment["GROVE_TARGET_PROOF_PRODUCERS_REQUIRED"] == "1",
        "Requires the exact public Withings producer Bundle"
    ))
    func publicWithingsProducerTargetProof() throws {
        let bytes = try input("GROVE_TARGET_PROOF_WITHINGS", digest: "18ff702ba0a1909a9a2de0e8767e77afbe00886c08ecf079314de22ef3b1e51d")
        #expect(bytes.count == 7_244)
        try inspect(bytes, adapter: Profile.withingsObservation, count: 4)
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["GROVE_TARGET_PROOF_HEALTHKIT"] != nil,
        "Requires the retained canonical HealthKit exporter Bundle from guide 0.8.3"
    ))
    func retainedCanonicalHealthKitProducerTargetProof() throws {
        let bytes = try input("GROVE_TARGET_PROOF_HEALTHKIT", digest: "59491f853f98a616bfef7022907e30456cd9768badf46a1798b28936f1f56de8")
        #expect(bytes.count == 9_554)
        try inspect(bytes, adapter: Profile.healthkitObservation, count: 5)
    }

    private func input(_ name: String, digest: String) throws -> Data {
        let path = try #require(ProcessInfo.processInfo.environment[name])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
        return bytes
    }

    private func inspect(_ bytes: Data, adapter: FHIRPrimitive<Canonical>, count: Int) throws {
        let stable = try ExchangeGraph(validating: bytes, kind: .active)
        let entries = try #require(stable.bundle.entry)
        #expect(entries.count == count)
        let observationIndex = try #require(entries.firstIndex {
            if case .observation(let observation)? = $0.resource {
                return observation.meta?.profile?.contains(adapter) == true
            }
            return false
        })
        let applicationIndex = try #require(entries.firstIndex {
            if case .device(let device)? = $0.resource {
                return device.meta?.profile == [Profile.groveApplicationDevice]
                    || device.meta?.profile == [HealthKitContract.applicationDeviceProfile]
            }
            return false
        })
        let provenanceIndex = try #require(entries.firstIndex {
            if case .provenance? = $0.resource {
                return true
            }
            return false
        })
        let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
        #expect(result == WearableProfileValidator.validate(graph: stable))
        _ = try ExchangeGraph(validating: bytes, kind: .active) { checked, evaluate in
            #expect(checked.json == bytes)
            #expect(evaluate() == result)
        }
        #expect(stable.json == bytes)
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        // The original versionless application Coding has an exact display in the scoped Device catalog.
        #expect(!result.diagnostics.contains {
            $0.code == "profile.device-coding-display" && $0.location.hasPrefix("Bundle.entry[\(applicationIndex)].resource")
        })
        #expect(!result.diagnostics.contains {
            $0.code == "profile.provenance-assembler-target" && $0.location.hasPrefix("Bundle.entry[\(provenanceIndex)].resource.agent")
        })
        #expect(!result.diagnostics.contains { $0.code == "profile.device-parent-coverage" })
        #expect(!result.diagnostics.contains {
            $0.code == "profile.recording-device-target-coverage" && $0.location == "Bundle.entry[\(observationIndex)].resource.device"
        })
        #expect(!result.diagnostics.contains {
            $0.code == "profile.provenance-target-coverage" && $0.location.hasPrefix("Bundle.entry[\(provenanceIndex)].resource.target")
        })
        try checkBundleAttribution(
            stable, adapter: adapter, observationIndex: observationIndex, applicationIndex: applicationIndex, provenanceIndex: provenanceIndex
        )
        #expect(!WearableProfileValidator.admissionQualified)
    }

    private func checkBundleAttribution(
        _ stable: ExchangeGraph, adapter: FHIRPrimitive<Canonical>, observationIndex: Int, applicationIndex: Int, provenanceIndex: Int
    ) throws {
        let attributed = WearableProfileValidator.validateWithBundleRuleEvidence(graph: stable)
        #expect(attributed.result == WearableProfileValidator.validate(graph: stable))
        let evidence = try #require(attributed.evidence)
        #expect(evidence.bundleSHA256 == Data(SHA256.hash(data: stable.json)))
        #expect(evidence.bundle.effectiveRuleCount == 339)
        #expect(evidence.bundle.unmappedRuleCount == 182)
        #expect(evidence.bundle.findings.count == 157)
        let conversion = try #require(evidence.provenances.first)
        #expect(conversion.entryIndex == provenanceIndex)
        #expect(conversion.profile?.findings.map(\.rule.id) == [1478, 1479, 1694, 1770])
        #expect(conversion.profile?.findings.allSatisfy { $0.status == .verified } == true)
        #expect(conversion.targets.contains {
            $0.entryIndex == applicationIndex && $0.status == .verified && $0.location.hasPrefix("Provenance.agent")
        })
        let expectedObservation = try #require(adapter.value?.url.absoluteString)
        #expect(conversion.targets.contains {
            $0.entryIndex == observationIndex && $0.status == .verified
                && $0.location == "Provenance.target[0]" && $0.expectedProfiles == [expectedObservation]
        })
        #expect(conversion.referenceObligations.count == 2)
        #expect(conversion.referenceObligations.allSatisfy { !$0.complete })
        #expect(!evidence.complete)
        // The scoped adapter proof and the declared guide reference still have separate obligations.
        let declaredProfile = adapter == Profile.withingsObservation ? Profile.providersObservation : adapter
        let declaredCanonical = try #require(declaredProfile.value?.url.absoluteString)
        let target = try #require(conversion.referenceObligations.first { $0.element == "Provenance.target" })
        #expect(target.references.contains { $0.canonical == declaredCanonical })
        #expect(!target.complete)
    }
}
