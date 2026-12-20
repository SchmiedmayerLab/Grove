//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct ModifierMetadataDispositionTests {
    private static let host = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device",
        "0.10.0"
    ]
    private static let metadata: Set<Int> = [3180, 16132, 16138]

    private func written(_ fields: String = "") throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data(("{\"resourceType\":\"Device\"" + fields + "}").utf8))
    }

    private func instanceIDs(_ evidence: StructuralProfileEvidence) -> Set<Int> {
        Set(evidence.findings.map(\.rule.id) + evidence.invariantFindings.map(\.rule.id)
            + evidence.unresolvedRuleIDs + evidence.notApplicableRuleIDs)
    }

    @Test
    func exactDefinitionEvidenceIsSeparateFromPresentAndAbsentInstances() throws {
        for fields in ["", #","version":[{"value":"one"}],"identifier":[{"value":"two"}]"#] {
            let value = try written(fields)
            let evidence = try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: Self.host))
            #expect(Set(evidence.sourceModifierMetadataRuleIDs) == Self.metadata)
            #expect(Self.metadata.isDisjoint(with: instanceIDs(evidence)))
            #expect(instanceIDs(evidence).count + evidence.sourceModifierMetadataRuleIDs.count + evidence.unmappedRuleCount == evidence.effectiveRuleCount)
            #expect(!evidence.complete)
            #expect(!WearableProfileValidator.admissionQualified)
        }
    }

    @Test
    func unknownModifierContextAndExhaustedScanDeferSourceDisposition() throws {
        let nested = [
            #","meta":{"modifierExtension":null}"#,
            #","identifier":[{"value":"one","_modifierExtension":{"id":"x"}}]"#,
            #","version":[{"value":"one","implicitRules":"https://example.org/rules"}]"#
        ]
        for fields in nested {
            let value = try written(fields)
            let evidence = try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: Self.host))
            #expect(evidence.sourceModifierMetadataRuleIDs.isEmpty)
        }
        let root = try written(#","modifierExtension":null"#)
        #expect(StructuralRuleEvaluator.evaluate(root, profileIdentity: Self.host) == nil)
        let values = Array(repeating: #"{"value":"one"}"#, count: 4097).joined(separator: ",")
        let oversized = try written(",\"identifier\":[\(values)]")
        let evidence = try #require(StructuralRuleEvaluator.evaluate(oversized, profileIdentity: Self.host))
        #expect(evidence.sourceModifierMetadataRuleIDs.isEmpty)
    }

    @Test
    func earlierOutcomeAndRepeatedRecordingArePreserved() {
        var evidence = StructuralProfileEvidence(
            identity: Self.host,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: [],
            invariantFindings: [],
            unresolvedRuleIDs: [3180],
            notApplicableRuleIDs: [],
            effectiveRuleCount: 4,
            unmappedRuleCount: 3,
            unresolvedReferenceCount: 0,
            requiredImposedProfiles: [],
            unresolvedProfileReferenceIDs: []
        )
        evidence.recordModifierMetadata(knownModifierContext: false)
        #expect(evidence.sourceModifierMetadataRuleIDs.isEmpty)
        #expect(evidence.unmappedRuleCount == 3)
        evidence.recordModifierMetadata(knownModifierContext: true)
        #expect(evidence.sourceModifierMetadataRuleIDs == [16132, 16138])
        #expect(evidence.unresolvedRuleIDs == [3180])
        #expect(evidence.executedRuleCount == 0)
        #expect(evidence.unmappedRuleCount == 1)
        evidence.recordModifierMetadata(knownModifierContext: true)
        #expect(evidence.unmappedRuleCount == 1)
    }

    @Test
    func canceledInspectionDoesNotRecordMetadata() async throws {
        let value = try written()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return StructuralRuleEvaluator.evaluate(value, profileIdentity: Self.host)
        }
        if let evidence = await task.value {
            #expect(evidence.sourceModifierMetadataRuleIDs.isEmpty)
        }
    }
}
