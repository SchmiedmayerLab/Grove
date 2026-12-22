//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
import Testing


struct QuestionnaireOccurrenceWitnessTests {
    private static let profile = [
        "org.grovealliance.fhir.questionnaire#0.10.0",
        "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire",
        "0.10.0"
    ]
    private static let codeRuleIDs: Set<Int> = [19911, 19912]
    private static let items = #"{"resourceType":"Questionnaire","item":[{"code":[{"code":"a"}]},{"code":[{"code":"b"},{"code":"c"}]}]}"#

    private static func evaluate(_ raw: String) throws -> StructuralProfileEvidence {
        let value = try LosslessJSONValue(parsing: Data(raw.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: profile))
    }

    @Test
    func populatedCountsRequireEveryParentAndPreservePhysicalIndices() throws {
        let full = try Self.evaluate(Self.items)
        let mixedParents = [
            #"{"code":[{"code":"a"}]}"#,
            #"{"linkId":"without-code"}"#
        ]
        for id in Self.codeRuleIDs {
            let findings = full.findings.filter { $0.rule.id == id }
            #expect(findings.map(\.parentIndices) == [[0], [1]])
            #expect(findings.map(\.occurrenceCount) == [1, 2])
            #expect(findings.allSatisfy { $0.passed })
        }
        #expect(Self.codeRuleIDs.isDisjoint(with: full.notApplicableRuleIDs + full.unresolvedRuleIDs))
        let empty = try Self.evaluate(#"{"resourceType":"Questionnaire","item":[{"linkId":"one"},{"linkId":"two"}]}"#)
        for id in Self.codeRuleIDs {
            let findings = empty.findings.filter { $0.rule.id == id }
            #expect(findings.map(\.parentIndices) == [[0], [1]])
            #expect(findings.map(\.occurrenceCount) == [0, 0])
            #expect(findings.allSatisfy { $0.passed })
        }
        for parents in [mixedParents, Array(mixedParents.reversed())] {
            let raw = #"{"resourceType":"Questionnaire","item":["# + parents.joined(separator: ",") + "]}"
            let mixed = try Self.evaluate(raw)
            #expect(Self.codeRuleIDs.isDisjoint(with: mixed.findings.map(\.rule.id) + mixed.notApplicableRuleIDs))
        }
    }

    @Test
    func priorOutcomesRetainPrecedenceOverPopulatedEvidence() throws {
        let value = try LosslessJSONValue(parsing: Data(Self.items.utf8))
        let root = try #require(value.object)
        let definition = try #require(GeneratedProfileValidation.structuralProfiles[Self.profile])
        let encoded = try #require(GeneratedProfileValidation.emptyOccurrenceProfiles[Self.profile])
        let present = try #require(GeneratedProfileValidation.presentNodeCardinalityProfiles[Self.profile])
        var accounted: Set<Int> = [19911]
        let result = StructuralRuleEvaluator.emptyOccurrenceEvidence(
            root: root,
            encoded: encoded,
            canonicalProfile: definition.canonicalIdentity,
            knownModifierContext: true,
            accounted: &accounted,
            presentPlan: present
        )
        let reported = Set(result.findings.map(\.rule.id) + result.notApplicable)
        #expect(!reported.contains(19911))
        #expect(accounted == reported.union([19911]))
        #expect(reported.count == result.mappedCount)
        let findings = result.findings.filter { $0.rule.id == 19912 }
        #expect(findings.map(\.parentIndices) == [[0], [1]])
        #expect(findings.map(\.occurrenceCount) == [1, 2])
        #expect(findings.allSatisfy { $0.passed })
    }

    @Test
    func cancelledTaskSuppliesNoConditionalOccurrenceEvidence() async throws {
        try await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(Task.isCancelled)
            let result = try Self.evaluate(Self.items)
            #expect(Self.codeRuleIDs.isDisjoint(with: result.findings.map(\.rule.id) + result.notApplicableRuleIDs))
        }.value
    }

    @Test(arguments: [
        (19483, #""_title":{"extension":[EXTENSION]}"#),
        (19508, #""subjectType":["Patient",null],"_subjectType":[null,{"extension":[EXTENSION]}]"#),
        (19508, #""_subjectType":[{"id":"only"},{"extension":[EXTENSION]}]"#)
    ])
    func nestedPrimitiveExtensionModifiersDeferConditionalEvidence(inheritedRule: Int, companion: String) throws {
        let cleanExtension = #"{"url":"https://example.org/x","valueCode":"yes"}"#
        let modifiedExtension = #"{"url":"https://example.org/x","valueCode":"yes","modifierExtension":[{"url":"https://example.org/m"}]}"#
        let suffix = String(Self.items.dropLast())
        let clean = suffix + "," + companion.replacingOccurrences(of: "EXTENSION", with: cleanExtension) + "}"
        let modified = suffix + "," + companion.replacingOccurrences(of: "EXTENSION", with: modifiedExtension) + "}"
        let cleanValue = try LosslessJSONValue(parsing: Data(clean.utf8))
        let modifiedValue = try LosslessJSONValue(parsing: Data(modified.utf8))
        #expect(StructuralRuleEvaluator.modifierContextIsKnown(cleanValue))
        #expect(!StructuralRuleEvaluator.modifierContextIsKnown(modifiedValue))
        let control = try Self.evaluate(clean)
        #expect(Self.codeRuleIDs.isSubset(of: control.findings.filter(\.passed).map(\.rule.id)))
        #expect(control.invariantFindings.contains { $0.rule.id == inheritedRule && $0.passed })
        let deferred = try Self.evaluate(modified)
        #expect(deferred.unresolvedRuleIDs.filter { $0 == inheritedRule }.count == 1)
        #expect(!deferred.notApplicableRuleIDs.contains(inheritedRule))
        #expect(!deferred.invariantFindings.contains { $0.rule.id == inheritedRule })
        #expect(!deferred.findings.contains { $0.rule.id == inheritedRule })
        #expect(Self.codeRuleIDs.isDisjoint(with: deferred.findings.map(\.rule.id) + deferred.notApplicableRuleIDs))
    }
}
