//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct OrdinaryParentAbsenceTests {
    private let host = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device",
        "0.10.0"
    ]

    private func received(_ json: String) throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data(json.utf8))
    }

    private func evaluate(_ json: String, profile: [String]) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(received(json), profileIdentity: profile))
    }

    @Test
    func absentDeviceParentsDischargeOnlyResidualRules() throws {
        let written = try received(#"{"resourceType":"Device"}"#)
        let evidence = try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: host))
        let absent = Set(evidence.notApplicableRuleIDs)
        #expect([2980, 2981, 2982, 3289, 3290, 3291, 3292].allSatisfy(absent.contains))
        #expect(!absent.contains(2978))
        let binding = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: host))
        #expect(!binding.unresolvedRuleIDs.contains(2978))
        #expect(binding.notApplicableRuleIDs.contains(2978))
        let executed = Set(evidence.findings.map(\.rule.id) + evidence.invariantFindings.map(\.rule.id))
        let unresolved = Set(evidence.unresolvedRuleIDs)
        #expect(executed.isDisjoint(with: absent))
        #expect(unresolved.isDisjoint(with: absent))
        #expect(executed.isDisjoint(with: unresolved))
        #expect(absent.count == evidence.notApplicableRuleIDs.count)
        let metadata = Set(evidence.sourceModifierMetadataRuleIDs)
        #expect(metadata == [3180, 16132, 16138])
        #expect(metadata.isDisjoint(with: executed.union(unresolved).union(absent)))
        #expect(executed.count + unresolved.count + absent.count + metadata.count + evidence.unmappedRuleCount == evidence.effectiveRuleCount)
        #expect(!evidence.complete)
        #expect(!binding.complete)
        #expect(!WearableProfileValidator.admissionQualified)
        #expect(!AdmissionSummary().complete)
    }

    @Test
    func reachedPropertyPreservesFailuresAtOriginalIndices() throws {
        for (json, expected) in [
            (#"{"resourceType":"Device","property":[{"valueCode":[{"text":"value"}]}]}"#, [0]),
            (#"{"resourceType":"Device","property":[{"type":{"text":"type"}},{"valueCode":[{"text":"value"}]}]}"#, [1])
        ] {
            let evidence = try evaluate(json, profile: host)
            let failures = evidence.findings.filter { $0.rule.id == 3291 && !$0.passed }
            #expect(failures.map(\.parentIndices) == [expected])
            #expect(failures.map(\.occurrenceCount) == [0])
            #expect(Set([3289, 3292]).isDisjoint(with: evidence.notApplicableRuleIDs))
            #expect(evidence.outcome == .invalid)
        }
    }

    @Test(arguments: [
        #""property":null"#,
        #""property":[]"#,
        #""property":[{}]"#,
        #""property":{"valueCode":[{"text":"value"}]}"#,
        #""property":[null]"#,
        #""property":[[{"valueCode":[{"text":"value"}]}]]"#,
        #""_property":[{"id":"companion"}]"#,
        #""property":[{"valueCode":[{"text":"value"}]}],"_property":[{"id":"companion"}]"#,
        #""property":[{"valueCode":[{"text":"value"}]},{"_modifierExtension":{"id":"unknown"}}]"#,
        #""property":[{"valueCode":[{"text":"value"}]},{"modifierExtension":[{"url":"https://example.org/x"}]}]"#,
        #""property":[{"valueCode":[{"text":"value"}]},{"implicitRules":"https://example.org/r"}]"#
    ])
    func malformedOrAmbiguousPropertyDoesNotProveAbsence(field: String) throws {
        let evidence = try evaluate("{\"resourceType\":\"Device\",\(field)}", profile: host)
        #expect(Set([3289, 3292]).isDisjoint(with: evidence.notApplicableRuleIDs))
    }

    @Test(arguments: [
        #""udiCarrier":null"#,
        #""udiCarrier":[]"#,
        #""udiCarrier":[{}]"#,
        #""_udiCarrier":[{"id":"companion"}]"#
    ])
    func malformedUDIParentDoesNotProveAbsence(field: String) throws {
        let evidence = try evaluate("{\"resourceType\":\"Device\",\(field)}", profile: host)
        #expect(Set([2980, 2982]).isDisjoint(with: evidence.notApplicableRuleIDs))
    }

    @Test
    func reachedUDIParentProvesOnlyAbsentOptionalLeaf() throws {
        let evidence = try evaluate(#"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"identifier"}]}"#, profile: host)
        #expect(evidence.notApplicableRuleIDs.contains(2980))
        #expect(!evidence.notApplicableRuleIDs.contains(2982))
        #expect(evidence.findings.contains { $0.rule.id == 2982 && $0.passed && $0.occurrenceCount == 0 && $0.parentIndices == [0] })
    }

    @Test(arguments: [
        #""modifierExtension":[{"url":"https://example.org/modifier"}]"#,
        #""_modifierExtension":{"id":"unknown"}"#,
        #""implicitRules":"https://example.org/rules""#,
        #""_implicitRules":{"id":"unknown"}"#
    ])
    func rootModifierContextDoesNotProveAbsence(field: String) throws {
        let written = try received("{\"resourceType\":\"Device\",\(field)}")
        #expect(StructuralRuleEvaluator.evaluate(written, profileIdentity: host) == nil)
    }

    @Test
    func otherModifierContextAndTraversalBudgetPreventNewEvidence() throws {
        let modified = try evaluate(
            #"{"resourceType":"Device","deviceName":[{"name":"a","_modifierExtension":{"id":"unknown"}}]}"#,
            profile: host
        )
        #expect(Set([2980, 2982, 3289, 3292]).isDisjoint(with: modified.notApplicableRuleIDs))
        let values = Array(repeating: #"{"valueCode":[{"text":"value"}]}"#, count: 4097).joined(separator: ",")
        let oversized = try evaluate("{\"resourceType\":\"Device\",\"property\":[\(values)]}", profile: host)
        #expect(Set([2980, 2982, 3289, 3292]).isDisjoint(with: oversized.notApplicableRuleIDs))
    }

    @Test
    func requiredAncestorAndParentCardinalityRemainObligations() throws {
        let vision = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/VisionPrescription", "4.0.1"]
        let missing = try evaluate(#"{"resourceType":"VisionPrescription"}"#, profile: vision)
        #expect(Set([15981, 15987]).isDisjoint(with: missing.notApplicableRuleIDs))
        #expect(missing.outcome == .invalid)
        let reached = try evaluate(#"{"resourceType":"VisionPrescription","lensSpecification":[{"eye":"right"}]}"#, profile: vision)
        #expect([15981, 15987].allSatisfy(reached.notApplicableRuleIDs.contains))

        let basal = [
            "org.grovealliance.fhir.health-connect#0.10.0",
            "https://grovealliance.org/fhir/health-connect/StructureDefinition/health-connect-basal-metabolic-rate",
            "0.10.0"
        ]
        let noNote = try evaluate(#"{"resourceType":"Observation"}"#, profile: basal)
        #expect(noNote.notApplicableRuleIDs.contains(1463))
        let tooMany = try evaluate(#"{"resourceType":"Observation","note":[{"text":"a"},{"text":"b"}]}"#, profile: basal)
        #expect(!tooMany.notApplicableRuleIDs.contains(1463))
        #expect(tooMany.outcome == .invalid)
    }

    @Test
    func mixedQuestionnaireParentsDoNotProveGlobalAbsence() throws {
        let questionnaire = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/Questionnaire", "4.0.1"]
        let missing = #"{"linkId":"a","type":"choice"}"#
        let present = #"{"linkId":"b","type":"choice","answerOption":[{"valueString":"x"}]}"#
        let rules = Set([20161, 20164])
        let allAbsent = try evaluate("{\"resourceType\":\"Questionnaire\",\"item\":[\(missing)]}", profile: questionnaire)
        #expect(rules.isSubset(of: allAbsent.notApplicableRuleIDs))
        for items in [[missing, present], [present, missing]] {
            let content = items.joined(separator: ",")
            let mixed = try evaluate("{\"resourceType\":\"Questionnaire\",\"item\":[\(content)]}", profile: questionnaire)
            #expect(rules.isDisjoint(with: mixed.notApplicableRuleIDs))
        }
    }

    @Test
    func profileIdentityMustBeExact() throws {
        let written = try received(#"{"resourceType":"Device"}"#)
        for identity in [[host[0], host[1], "0.10.1"], ["other#0.10.0", host[1], host[2]]] {
            #expect(StructuralRuleEvaluator.evaluate(written, profileIdentity: identity) == nil)
        }
    }
}
