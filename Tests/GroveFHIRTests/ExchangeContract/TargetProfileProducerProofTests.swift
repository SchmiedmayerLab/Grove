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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_HEART_RATE_CONTAINMENT_CORPUS"] != nil))
    func matchesOfficialHeartRateContainmentControls() throws {
        struct Manifest: Decodable {
            struct Case: Decodable {
                let file: String
                let sha256: String
                let observationFile: String
                let observationSHA256: String
                let entryIndex: Int
                let officialAccepted: Bool
                let ruleID: Int?
            }

            let guideRevision: String
            let cases: [Case]
        }

        let corpus = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["GROVE_HEART_RATE_CONTAINMENT_CORPUS"]))
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: corpus.appendingPathComponent("oracle.json")))
        try #require(manifest.guideRevision == GeneratedProfileValidation.guideRevision)
        try #require(manifest.cases.count == 4)
        #expect(Set(manifest.cases.compactMap { $0.ruleID }) == [620, 622, 623])
        #expect(!WearableProfileValidator.admissionQualified)
        for fixture in manifest.cases {
            let bytes = try Data(contentsOf: corpus.appendingPathComponent(fixture.file))
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            try #require(digest == fixture.sha256)
            let observation = try Data(contentsOf: corpus.appendingPathComponent(fixture.observationFile))
            let observationDigest = SHA256.hash(data: observation).map { String(format: "%02x", $0) }.joined()
            try #require(observationDigest == fixture.observationSHA256)
            let scalar = WearableProfileValidator.validate(observationJSON: observation)
            let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
            if let rule = fixture.ruleID {
                #expect(!fixture.officialAccepted)
                #expect(result.outcome == .invalid)
                let expected = ExchangeGraphRule.mobileExchangeContainedResourceProhibited.diagnostic(
                    at: "Bundle.entry[\(fixture.entryIndex)].resource.contained"
                )
                #expect(result.diagnostics == [expected], "\(fixture.file): \(result.diagnostics)")
                let model = try JSONDecoder().decode(ModelsR4.Bundle.self, from: bytes)
                #expect(throws: ExchangeGraphError.contractViolation(expected)) {
                    try ExchangeGraph(kind: .active, bundle: model)
                }
                #expect(scalar.outcome == .invalid)
                #expect(scalar.diagnostics.contains {
                    $0.code == "profile.generated-inherited" && $0.location == "Observation"
                        && $0.reason.contains("rule \(rule) failed")
                }, "\(fixture.observationFile): \(scalar.diagnostics)")
            } else {
                #expect(fixture.officialAccepted)
                #expect(result.outcome == .indeterminate)
                #expect(result.diagnostics.map { $0.code } == ["profile.graph-coverage"])
                #expect(scalar.outcome != .invalid)
            }
        }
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
        #expect(evidence.bundle.unmappedRuleCount == 175)
        #expect(evidence.bundle.findings.count == 164)
        let conversion = try #require(evidence.provenances.first)
        #expect(conversion.entryIndex == provenanceIndex)
        let profile = try #require(conversion.profile)
        #expect(profile.findings.map(\.rule.id).sorted() == [1478, 1479, 1652, 1694, 1700, 1770])
        #expect(profile.findings.allSatisfy { $0.status == .verified })
        let assembler = try #require(profile.findings.first { $0.rule.id == 1652 })
        let entityRole = try #require(profile.findings.first { $0.rule.id == 1700 })
        let withings = adapter == Profile.withingsObservation
        let assemblerFingerprint = withings
            ? "80a7bd0e1c1660178a675de0d846820324b8df4566824a7b47f65960ff6a64d2"
            : "447d3adbe0b89fd2ea10739323ba7265eacdc6b1df52275cada275fd699632fa"
        let roleFingerprint = withings
            ? "e14735fd8a89814b9fd2c8d64fd9c117b72bc77de4ffd36f70025ef435fe8773"
            : "570e2e9a4afa20ac24d8d320660086b034d80a051617e7d43e5d511aabf75604"
        #expect(assembler.rule.fingerprint == assemblerFingerprint)
        #expect(entityRole.rule.fingerprint == roleFingerprint)
        #expect(assembler.entryIndices == [provenanceIndex] && assembler.resourceLocation == "Provenance.agent[0].type")
        #expect(entityRole.entryIndices == [provenanceIndex] && entityRole.resourceLocation == "Provenance.entity[0].role")
        let identity = profile.identity
        let structure = try #require(conversion.structure)
        let bindings = try #require(conversion.requiredBindings)
        #expect(structure.identity == identity && structure.inventorySHA256 == evidence.inventorySHA256)
        #expect(bindings.identity == identity && bindings.inventorySHA256 == evidence.inventorySHA256)
        #expect(structure.findings.contains { $0.passed })
        if adapter == Profile.withingsObservation {
            #expect(bindings.findings.contains { $0.ruleID == 1694 && $0.occurrences.contains { $0.membership == .member } })
        } else {
            // The retained HealthKit source entity includes an extension outside this binding reader.
            #expect(bindings.unresolvedRuleIDs.contains(1694))
        }
        #expect(!structure.complete && !bindings.complete)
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

extension TargetProfileProducerProofTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_WITHINGS_PROVENANCE_ORACLE"] != nil))
    func exactWithingsProvenanceControlsPreserveGraphPolicy() throws {
        struct Manifest: Decodable {
            struct Case: Decodable {
                let fixture: String
                let inputSHA256: String
                let officialAccepts: Bool
                let graphDiagnostic: String?
            }

            let guideRevision: String
            let cases: [Case]
        }
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_WITHINGS_PROVENANCE_ORACLE"])
        let corpus = URL(fileURLWithPath: directory)
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: corpus.appendingPathComponent("oracle.json")))
        try #require(manifest.guideRevision == GeneratedProfileValidation.guideRevision)
        try #require(manifest.cases.count == 8)
        #expect(manifest.cases.filter(\.officialAccepts).count == 4)
        for fixture in manifest.cases {
            let bytes = try Data(contentsOf: corpus.appendingPathComponent(fixture.fixture))
            try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == fixture.inputSHA256)
            let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
            if let code = fixture.graphDiagnostic {
                #expect(result.outcome == .invalid, "\(fixture.fixture)")
                #expect(result.diagnostics.contains { $0.code == code }, "\(fixture.fixture): \(result.diagnostics)")
            } else {
                #expect(result.outcome == .indeterminate, "\(fixture.fixture)")
                #expect(result.diagnostics.map(\.code) == ["profile.graph-coverage"])
            }
        }
    }
}
