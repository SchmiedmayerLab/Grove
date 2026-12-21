//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing

@testable import GroveFHIRContract

struct RetractionProfileInspectionTests {
    private static let corpus = [
        ("retraction-bundle.json", "02eef355417fcca1d8c0d6ed5def2f6349bae7fc8cf0625e7414b5c17461152b", false),
        ("source-record-target-retraction-bundle.json", "bea24e01e77c180c8f7c69cb9fc90bfc5cddba375d949ca7646ae4929b3cafd3", true)
    ]

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil),
        arguments: RetractionProfileInspectionTests.corpus
    )
    func originalRetractionGraph(name: String, digest: String, sourceRecord: Bool) throws {
        let bytes = try fixture(name, digest: digest)
        _ = try ExchangeGraph(validating: bytes, kind: .retraction)
        #expect(throws: ExchangeGraph.ReceivedJSONFailure.self) {
            _ = try ExchangeGraph.inspectReceivedActiveConversionProfiles(json: bytes)
        }
        let (result, recorded) = try ExchangeGraph.inspectReceivedRetractionProfiles(json: bytes)
        let evidence = try #require(recorded)
        #expect(result.outcome == .indeterminate && !evidence.complete)
        #expect(evidence.bundleSHA256 == Data(SHA256.hash(data: bytes)))
        #expect(evidence.bundle.effectiveRuleCount == 329 && evidence.bundle.effectiveReferenceCount == 58)
        #expect(evidence.bundle.findings.map(\.rule.id).sorted() == [17119, 17120, 17121, 17122, 17123])
        #expect(evidence.bundle.findings.allSatisfy { $0.status == .verified })
        #expect(evidence.provenances.map(\.entryIndex) == [0, 1])
        for provenance in evidence.provenances {
            let profile = try #require(provenance.profile)
            #expect(profile.effectiveRuleCount == 420 && profile.effectiveReferenceCount == 109)
            #expect(provenance.scopedValidation == .indeterminate && !provenance.supportsTargetInspection && provenance.targets.isEmpty)
            let expected = sourceRecord ? [17124, 17125, 17126, 17128, 17129] : [17124, 17125, 17126, 17129]
            #expect(profile.findings.map(\.rule.id).sorted() == expected)
            #expect(profile.findings.allSatisfy { $0.status == .verified && $0.entryIndices == [provenance.entryIndex] })
            #expect(provenance.referenceObligations.map(\.references.count) == [7, 1, 1])
            #expect(provenance.referenceObligations.allSatisfy { !$0.complete })
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil),
        arguments: RetractionProfileInspectionTests.corpus
    )
    func requiredRecordedStillFailsWhenTheModelCannotDecode(name: String, digest: String, sourceRecord _: Bool) throws {
        let bytes = try fixture(name, digest: digest)
        var bundle = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var entries = try #require(bundle["entry"] as? [[String: Any]])
        var first = try #require(entries.first?["resource"] as? [String: Any])
        let recorded = first.removeValue(forKey: "recorded")
        _ = try #require(recorded)
        entries[0]["resource"] = first
        bundle["entry"] = entries
        let invalid = WearableProfileValidator.validate(
            graphJSON: try JSONSerialization.data(withJSONObject: bundle), kind: .retraction
        )
        #expect(invalid.outcome == .invalid)
        #expect(invalid.diagnostics.contains {
            $0.code == "profile.generated-structural" && $0.location == "Bundle.entry[0].resource.recorded"
        })
        #expect(invalid.diagnostics.contains { $0.code == "profile.graph-model-decode" })

        bundle["implicitRules"] = "https://example.org/unsupported"
        let deferred = WearableProfileValidator.validate(
            graphJSON: try JSONSerialization.data(withJSONObject: bundle), kind: .retraction
        )
        #expect(deferred.outcome == .indeterminate)
        #expect(deferred.diagnostics.map(\.code) == ["profile.graph-model-decode"])
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil),
        arguments: RetractionProfileInspectionTests.corpus
    )
    func graphPolicyStillRejectsLogicalTargetMutations(name: String, digest: String, sourceRecord: Bool) throws {
        let bytes = try fixture(name, digest: digest)
        let rule: ExchangeGraphRule = sourceRecord ? .mobileRetractionSourceRecordTarget : .mobileRetractionLogicalTarget
        let changed = try mutateTarget(bytes) { target in
            if sourceRecord {
                target["type"] = "Observation"
            } else {
                target["reference"] = "urn:uuid:00000000-0000-5000-8000-000000000001"
            }
        }
        do {
            _ = try ExchangeGraph.inspectReceivedRetractionProfiles(json: changed)
            Issue.record("The checked retraction receiver must refuse the changed target")
        } catch let failure as ExchangeGraph.ReceivedJSONFailure {
            #expect(failure.graphError.diagnostic.code == rule.rawValue)
            do {
                _ = try ExchangeGraph(validating: changed, kind: .retraction)
                Issue.record("Ordinary receiver accepted the invalid target")
            } catch {
                #expect(error == failure.graphError)
            }
        }
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil),
        arguments: RetractionProfileInspectionTests.corpus
    )
    func duplicatedTargetExtensionsRemainGraphRefusals(name: String, digest: String, sourceRecord _: Bool) throws {
        let bytes = try fixture(name, digest: digest)
        for native in [false, true] {
            for decorated in [false, true] {
                let changed = try mutateTarget(bytes) { target in
                    guard var extensions = target["extension"] as? [[String: Any]],
                          var duplicate = extensions.first(where: { native ? $0["valueIdentifier"] != nil : $0["valueCode"] != nil }) else {
                        Issue.record("Expected exact target extension")
                        return
                    }
                    if decorated {
                        duplicate["_url"] = ["id": "duplicate-url"]
                    }
                    extensions.append(duplicate)
                    target["extension"] = extensions
                }
                let expected: ExchangeGraphRule = native ? .mobileRetractionNativeRecordIdentifier : .mobileRetractionTargetRole
                do {
                    _ = try ExchangeGraph.inspectReceivedRetractionProfiles(json: changed)
                    Issue.record("Expected an existing target extension refusal")
                } catch let failure as ExchangeGraph.ReceivedJSONFailure {
                    #expect(failure.graphError.diagnostic.code == expected.rawValue)
                    do {
                        _ = try ExchangeGraph(validating: changed, kind: .retraction)
                        Issue.record("Ordinary receiver accepted the duplicate target extension")
                    } catch {
                        #expect(error == failure.graphError)
                    }
                }
            }
        }
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil),
        arguments: RetractionProfileInspectionTests.corpus
    )
    func annotatedRoleURLRetainsItsIdentity(name: String, digest: String, sourceRecord _: Bool) throws {
        let bytes = try fixture(name, digest: digest)
        let changed = try mutateTarget(bytes) { target in
            guard var extensions = target["extension"] as? [[String: Any]],
                  let role = extensions.firstIndex(where: { $0["valueCode"] != nil }) else {
                Issue.record("Expected exact role extension")
                return
            }
            extensions[role]["_url"] = ["id": "role-url"]
            target["extension"] = extensions
        }
        _ = try ExchangeGraph(validating: changed, kind: .retraction)
        let (_, recorded) = try ExchangeGraph.inspectReceivedRetractionProfiles(json: changed)
        let evidence = try #require(recorded)
        let profile = try #require(evidence.provenances.first?.profile)
        #expect(profile.findings.contains { $0.rule.id == 17124 && $0.status == .verified })
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil),
        arguments: RetractionProfileInspectionTests.corpus
    )
    func unsupportedBundleContextDoesNotInspectEntries(name: String, digest: String, sourceRecord _: Bool) throws {
        let bytes = try fixture(name, digest: digest)
        var bundle = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        bundle["implicitRules"] = "https://example.invalid/other-rules"
        let changed = try JSONSerialization.data(withJSONObject: bundle)
        _ = try ExchangeGraph(validating: changed, kind: .retraction)
        let (result, recorded) = try ExchangeGraph.inspectReceivedRetractionProfiles(json: changed)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.map(\.code) == ["profile.unsupported-claim"])
        #expect(recorded == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil))
    func mappedFailuresDoNotCreditUnreadGraphRules() throws {
        let (name, digest, _) = Self.corpus[0]
        let bytes = try fixture(name, digest: digest)
        var bundle = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        bundle.removeValue(forKey: "timestamp")
        let missing = try RetractionProfileInspection.inspect(
            LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: bundle)), type: "Bundle"
        )
        #expect(missing.result.outcome == .invalid && missing.failedRuleIDs.contains(16793))
        let evidence = try #require(missing.evidence(verified: [], entryIndices: []))
        #expect(evidence.findings.contains { $0.rule.id == 16793 && $0.status == .failed })
        #expect(evidence.findings.allSatisfy { $0.status == .failed })
        bundle["meta"] = [
            "profile": [
                "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-retraction-bundle",
                "https://example.invalid/other"
            ]
        ]
        let unsupported = try RetractionProfileInspection.inspect(
            LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: bundle)), type: "Bundle"
        )
        #expect(unsupported.result.outcome == .indeterminate && unsupported.catalog == nil)
        #expect(unsupported.failedRuleIDs.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"] != nil))
    func originalProvenanceCommonFailureAndUnsupportedContext() throws {
        let (name, digest, _) = Self.corpus[0]
        let bytes = try fixture(name, digest: digest)
        let bundle = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let entries = try #require(bundle["entry"] as? [[String: Any]])
        var resource = try #require(entries[0]["resource"] as? [String: Any])
        resource.removeValue(forKey: "target")
        let missing = try RetractionProfileInspection.inspect(
            LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource)), type: "Provenance"
        )
        #expect(missing.result.outcome == .invalid && missing.failedRuleIDs.contains(1538))
        let evidence = try #require(missing.evidence(verified: [], entryIndices: [0]))
        #expect(evidence.findings.contains { $0.rule.id == 1538 && $0.status == .failed && $0.entryIndices == [0] })
        #expect(evidence.findings.allSatisfy { $0.status == .failed })
        resource["modifierExtension"] = [["url": "https://example.invalid/modifier", "valueBoolean": true]]
        let deferred = try RetractionProfileInspection.inspect(
            LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: resource)), type: "Provenance"
        )
        #expect(deferred.result.outcome == .indeterminate && deferred.catalog == nil && deferred.failedRuleIDs.isEmpty)
    }

    private func fixture(_ name: String, digest: String) throws -> Data {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_RETRACTION_PROFILE_CORPUS_DIR"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(name))
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
        return bytes
    }

    private func mutateTarget(_ bytes: Data, mutation: (inout [String: Any]) -> Void) throws -> Data {
        var bundle = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var entries = try #require(bundle["entry"] as? [[String: Any]])
        var resource = try #require(entries[0]["resource"] as? [String: Any])
        var targets = try #require(resource["target"] as? [[String: Any]])
        mutation(&targets[0])
        resource["target"] = targets
        entries[0]["resource"] = resource
        bundle["entry"] = entries
        return try JSONSerialization.data(withJSONObject: bundle)
    }
}
