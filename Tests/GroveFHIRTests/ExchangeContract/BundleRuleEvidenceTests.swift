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

struct BundleRuleEvidenceTests {
    private typealias Fixtures = ExchangeRecordFixtures

    private func record() throws -> ExchangeRecord {
        let assembler = try Fixtures.assembler()
        var draft = try Fixtures.draft(assembler: assembler)
        guard case .observation(var observation) = draft.outputs[0].resource else {
            throw ExchangeAssemblyError.noOutputs
        }
        observation.category = [
            CodeableConcept(coding: [Coding(code: "vital-signs", system: "http://terminology.hl7.org/CodeSystem/observation-category")])
        ]
        draft.outputs[0].resource = .observation(observation)
        return try assembler.assemble(draft).record
    }

    private func mutate(_ bytes: Data, _ transform: (inout [String: Any]) throws -> Void) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        try transform(&root)
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    @Test(arguments: [false, true])
    func attributesOriginalOccurrencesAndPreservesFallback(reverse: Bool) throws {
        let record = try record()
        let input = try mutate(record.json) { root in
            if reverse {
                let entries = try #require(root["entry"] as? [[String: Any]])
                root["entry"] = Array(entries.reversed())
            }
        }
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspected.evidence)
        let entries = try #require(graph.bundle.entry)
        let provenance = try #require(entries.firstIndex {
            if case .provenance? = $0.resource {
                return true
            }
            return false
        })
        #expect(inspected.result == WearableProfileValidator.validate(graph: graph))
        #expect(graph.json == input)
        #expect(evidence.bundleSHA256 == Data(SHA256.hash(data: input)))
        #expect(evidence.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
        #expect(evidence.bundle.identity == [
            "org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle", "0.10.0"
        ])
        #expect(evidence.bundle.findings.map(\.rule.id) == Array(16686...16709) + [16834, 16835])
        #expect(evidence.bundle.effectiveRuleCount == 339)
        #expect(evidence.bundle.unmappedRuleCount == 313)
        #expect(evidence.bundle.effectiveReferenceCount == 58)
        #expect(evidence.bundle.unverifiedReferenceCount == 58)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16697 }?.entryIndices == [provenance])
        #expect(evidence.bundle.findings.first { $0.rule.id == 16691 }?.status == .notApplicable)
        let conversion = try #require(evidence.provenances.first)
        #expect(conversion.entryIndex == provenance)
        #expect(conversion.profile?.findings.allSatisfy { $0.status == .verified && $0.entryIndices == [provenance] } == true)
        #expect(conversion.referenceObligations.allSatisfy { !$0.complete })
        #expect(!evidence.complete)
        #expect(inspected.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func totalAndExtraClaimDoNotAcquireUnprovedEvidence() throws {
        let record = try record()
        let total = try mutate(record.json) { $0["total"] = 1 }
        let graph = try ExchangeGraph(validating: total, kind: .active)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspection.evidence)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16686 }?.status == .unresolved)
        #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
        let extraClaim = try mutate(record.json) { root in
            var meta = try #require(root["meta"] as? [String: Any])
            var claims = try #require(meta["profile"] as? [String])
            claims.append("https://example.org/unsupported-bundle")
            meta["profile"] = claims
            root["meta"] = meta
        }
        let extra = try ExchangeGraph(validating: extraClaim, kind: .active)
        let result = WearableProfileValidator.validateWithBundleRuleEvidence(graph: extra)
        #expect(result.evidence == nil)
        #expect(result.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
    }

    @Test
    func extensionOnlyProfileOccurrenceCannotEstablishExactHostClaim() throws {
        let record = try record()
        let input = try mutate(record.json) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            let index = try #require(entries.firstIndex { entry in
                let resource = entry["resource"] as? [String: Any]
                let meta = resource?["meta"] as? [String: Any]
                return (meta?["profile"] as? [String]) == ["https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device"]
            })
            var host = try #require(entries[index]["resource"] as? [String: Any])
            var meta = try #require(host["meta"] as? [String: Any])
            let claim = try #require((meta["profile"] as? [String])?.first)
            meta["profile"] = [claim, NSNull()] as [Any]
            meta["_profile"] = [
                NSNull(), ["extension": [["url": "https://example.org/fhir/StructureDefinition/extra-profile", "valueString": "additional"]]]
            ] as [Any]
            host["meta"] = meta
            entries[index]["resource"] = host
            root["entry"] = entries
        }
        // Compacting typed primitive values still exposes one canonical, while two written occurrences exist.
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let evaluated = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(evaluated.evidence)
        let finding = try #require(evidence.bundle.findings.first { $0.rule.id == 16706 })
        #expect(finding.status == .unresolved)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16708 }?.status == .verified)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16696 }?.status == .verified)
        #expect(evaluated.result == WearableProfileValidator.validate(graph: graph))
        #expect(evaluated.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!evidence.complete)
    }

    @Test(arguments: ["Provenance", "Device"])
    func urlMetadataCannotHideDuplicateWrittenEntryKeys(resourceType: String) throws {
        let record = try record()
        let input = try mutate(record.json) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            let index = try #require(entries.firstIndex {
                ($0["resource"] as? [String: Any])?["resourceType"] as? String == resourceType
            })
            var extensions = try #require(entries[index]["extension"] as? [[String: Any]])
            let original = try #require(extensions.first {
                $0["url"] as? String == "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
            })
            var duplicate = original
            duplicate["_url"] = ["id": "duplicate-key-url"]
            extensions.append(duplicate)
            entries[index]["extension"] = extensions
            root["entry"] = entries
        }
        // The typed URL primitive has different metadata; FHIRPath selects the same URL value twice.
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let evaluated = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(evaluated.evidence)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16696 }?.status == .unresolved)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16700 }?.status == (resourceType == "Provenance" ? .unresolved : .verified))
        #expect(evidence.bundle.findings.first { $0.rule.id == 16695 }?.status == .verified)
        #expect(evaluated.result == WearableProfileValidator.validate(graph: graph))
        #expect(evaluated.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!evidence.complete)
    }

    @Test
    func graphRejectionCannotAcquireBundleProof() throws {
        let record = try record()
        let invalid = try Fixtures.json(of: record, changing: "Provenance") { resource in
            resource["target"] = [["reference": "urn:uuid:00000000-0000-5000-8000-000000000000"]]
        }
        #expect(throws: ExchangeGraphError.self) {
            try ExchangeGraph(validating: invalid, kind: .active)
        }
        let retraction = try ExchangeGraph(validating: Fixtures.retraction().json, kind: .retraction)
        let result = WearableProfileValidator.validateWithBundleRuleEvidence(graph: retraction)
        #expect(result.evidence == nil)
        #expect(result.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
    }

    @Test
    func admittedBodyHeightOutputRemainsUnsupportedForTargetProof() throws {
        let assembler = try Fixtures.assembler()
        var observation = Observation(
            code: CodeableConcept(coding: [Coding(code: "8302-2", system: "http://loinc.org")]),
            status: FHIRPrimitive(.final)
        )
        observation.meta = Meta(profile: [Profile.groveMobileBodyHeight])
        observation.effective = .dateTime(FHIRPrimitive(DateTime("2026-08-20T08:30:00Z")))
        observation.category = [
            CodeableConcept(coding: [Coding(code: "vital-signs", system: "http://terminology.hl7.org/CodeSystem/observation-category")])
        ]
        observation.value = .quantity(Quantity(code: "cm", system: Canonicals.ucum, unit: "cm", value: FHIRPrimitive(FHIRDecimal(170))))
        let draft = ExchangeRecordDraft(
            instant: Fixtures.instant,
            sourceRecord: try assembler.envelope.scope.sourceRecord(sourceType: "body-height", nativeRecordID: "height-1"),
            outputs: [ExchangeOutputDraft(role: "primary", resource: .observation(observation))]
        )
        let bytes = try assembler.assemble(draft).record.json
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let result = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(result.evidence)
        #expect(result.result.outcome == .indeterminate)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16704 }?.status == .verified)
        let conversion = try #require(evidence.provenances.first)
        #expect(conversion.targets.contains { $0.location == "Provenance.target[0]" && $0.status == .unsupported && $0.entryIndex != nil })
        #expect(result.result.diagnostics.contains { $0.code == "profile.unsupported-claim" })
        #expect(result.result.diagnostics.contains { $0.code == "profile.provenance-target-coverage" })
        #expect(!evidence.complete)
    }

    @Test(arguments: [false, true])
    func targetStatusesUseExactOriginalEntries(unsupportedNote: Bool) throws {
        let record = try unsupportedNote ? self.record() : Fixtures.record()
        let input = try Fixtures.json(of: record, changing: "Observation") { resource in
            if unsupportedNote {
                resource["note"] = [["text": "Additional annotation"]]
            }
        }
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let entries = try #require(graph.bundle.entry)
        let original = try LosslessJSONValue(parsing: input)
        guard case .object(let root) = original, case .array(let raw)? = root["entry"] else {
            Issue.record("Expected the exact entry array")
            return
        }
        let references = ExchangeGraph.ReferenceResolutionContext(entries: entries)
        let proofs = GraphTargetProfileProofs(graph: graph, rawEntries: raw, requiredCodeSets: [:], references: references)
        let observation = try #require(entries.firstIndex {
            if case .observation? = $0.resource {
                return true
            }
            return false
        })
        let device = try #require(entries.firstIndex {
            if case .device? = $0.resource {
                return true
            }
            return false
        })
        let observationURL = try #require(entries[observation].fullUrl?.value?.url.absoluteString)
        let deviceURL = try #require(entries[device].fullUrl?.value?.url.absoluteString)
        let absent = "urn:uuid:00000000-0000-5000-8000-000000000000"
        let expected = ["http://hl7.org/fhir/StructureDefinition/Observation"]
        func target(_ literal: String, written: String) -> BundleRuleEvidence.Target {
            proofs.target(literal: literal, written: written, type: .observation, profiles: expected, location: "Provenance.target[0]")
        }
        #expect(target(absent, written: absent).status == .missing)
        #expect(target(observationURL, written: deviceURL).status == .mismatched)
        let unsupported = target(deviceURL, written: deviceURL)
        #expect(unsupported.status == .unsupported)
        #expect(unsupported.entryIndex == device)
        let actual = target(observationURL, written: observationURL)
        #expect(actual.status == (unsupportedNote ? .unresolved : .invalid))
        #expect(actual.entryIndex == observation)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspection.evidence)
        #expect(evidence.provenances.count == 1)
        #expect(evidence.provenances.first?.targets.contains(actual) == true)
    }
}
