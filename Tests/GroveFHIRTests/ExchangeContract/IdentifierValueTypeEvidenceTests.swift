//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct IdentifierValueTypeEvidenceTests {
    private let profile = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]
    private let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
    private let typeIDs: Set<Int> = [778, 831, 884, 937]

    private func identifier(_ role: String, members: String) -> String {
        "{\"type\":{\"coding\":[{\"system\":\"\(system)\",\"code\":\"\(role)\"}]}\(members)}"
    }

    private func written(_ identifiers: String, extra: String = "") throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data("{\"resourceType\":\"Observation\",\"identifier\":\(identifiers)\(extra)}".utf8))
    }

    private func detailed(_ value: LosslessJSONValue) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: profile))
    }

    private func types(_ evidence: StructuralProfileEvidence) -> [StructuralProfileEvidence.Finding] {
        evidence.findings.filter { typeIDs.contains($0.rule.id) }
    }

    @Test
    func presentTypesFollowPhysicalAndNamedOccurrences() throws {
        let identifiers = [
            identifier("source-record", members: #", "value":"r1""#),
            identifier("source-output", members: #", "value":"o""#),
            identifier("source-record", members: #", "value":"r2""#)
        ]
        let result = try detailed(written("[\(identifiers.joined(separator: ","))]"))
        let findings = types(result)
        #expect(Set(findings.map(\.rule.id)) == [778, 831, 884])
        #expect(findings.count == 3)
        #expect(findings.first { $0.rule.id == 778 }?.occurrenceCount == 3)
        #expect(findings.first { $0.rule.id == 831 }?.occurrenceCount == 2)
        #expect(findings.first { $0.rule.id == 884 }?.occurrenceCount == 1)
        let allPassed = findings.allSatisfy(\.passed)
        #expect(allPassed)
        #expect(result.invariantFindings.filter { $0.rule.id == 773 }.map(\.occurrenceIndices) == [[0, 0], [1, 0], [2, 0]])
        #expect(Set(findings.map(\.rule.id)).isDisjoint(with: result.notApplicableRuleIDs))
        #expect(!result.complete)
    }

    @Test
    func emptyTypeKeepsExistingAbsenceOwnership() throws {
        let absent = identifier("source-record", members: "")
        let present = identifier("source-output", members: #", "value":"o""#)
        let result = try detailed(written("[\(absent),\(present)]"))
        #expect(!types(result).contains { $0.rule.id == 831 })
        #expect(result.notApplicableRuleIDs.filter { $0 == 831 }.count == 1)
        #expect(types(result).filter { $0.rule.id == 884 }.count == 1)
        let noIdentifiers = try LosslessJSONValue(parsing: Data(#"{"resourceType":"Observation"}"#.utf8))
        #expect(try types(detailed(noIdentifiers)).isEmpty)
    }

    @Test
    func companionsAndFailedLexicalReadsNeverProvePresentType() throws {
        for members in [
            #", "value":"literal", "_value":{"id":"annotation"}"#,
            #", "_value":{"extension":[{"url":"https://example.org/e","valueString":"x"}]}"#,
            #", "value":"literal", "_value":null"#,
            #", "value":"literal", "_value":{}"#,
            #", "value":false"#, #", "value":12"#, #", "value":[]"#, #", "value":null"#,
            #", "value":"""#, #", "value":"\u0000""#, #", "value":"\u00a0""#
        ] {
            let item = identifier("source-record", members: members)
            let result = try detailed(written("[\(item)]"))
            #expect(types(result).isEmpty)
        }
        let extensionOnly = identifier("source-record", members: #", "_value":{"extension":[{"url":"https://example.org/e","valueString":"x"}]}"#)
        let extensionEvidence = try detailed(written("[\(extensionOnly)]"))
        #expect(extensionEvidence.invariantFindings.first { $0.rule.id == 773 }?.passed == true)
        #expect(types(extensionEvidence).isEmpty)
        let oversized = identifier("source-record", members: ",\"value\":\"\(String(repeating: "a", count: 4097))\"")
        #expect(try types(detailed(written("[\(oversized)]"))).isEmpty)
        let literal = identifier("source-record", members: #", "value":"a""#)
        let companion = identifier("source-record", members: #", "value":"b", "_value":{"id":"annotation"}"#)
        #expect(try types(detailed(written("[\(literal),\(companion)]"))).isEmpty)
    }

    @Test
    func malformedCollectionAndModifierContextDefer() throws {
        let literal = identifier("source-record", members: #", "value":"a""#)
        for malformed in ["null", "{}", "[null]", "[\(literal),false]"] {
            #expect(try types(detailed(written(malformed))).isEmpty)
        }
        let modifier = try written("[\(literal)]", extra: #", "meta":{"modifierExtension":null}"#)
        #expect(try types(detailed(modifier)).isEmpty)
        let topLevel = try written("[\(literal)]", extra: #", "modifierExtension":null"#)
        #expect(StructuralRuleEvaluator.evaluate(topLevel, profileIdentity: profile) == nil)
        let ambiguous = #"{"type":{"coding":[{"system":"https://example.org","code":"r"},{"system":"https://example.org","code":"s"}]},"value":"b"}"#
        let findings = try types(detailed(written("[\(literal),\(ambiguous)]")))
        #expect(findings.map(\.rule.id) == [778])
        #expect(findings.first?.occurrenceCount == 2)
    }

    @Test
    func cancelledDetailedInspectionDefersPresentTypes() async throws {
        let literal = identifier("source-record", members: #", "value":"a""#)
        let value = try written("[\(literal)]")
        let identity = profile
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: identity))
        }
        let result = try await task.value
        #expect(types(result).isEmpty)
    }

    @Test
    func budgetAndFailureOnlyTraversalRetainExistingOutcomes() throws {
        let literal = identifier("source-record", members: #", "value":"a""#)
        let value = try written("[\(literal)]")
        let root = try #require(value.object)
        let typeRules = try #require(GeneratedProfileValidation.identifierValueTypeProfiles[profile])
        let fields = typeRules.filter { $0.value == 778 }.keys
        try #require(fields.count == 1)
        let field = try #require(fields.first)
        let inherited = InheritedInvariantEvaluator.Profile(fields: [field], effectiveRuleCount: 2, unmappedRuleCount: 1)
        let canonical = try #require(GeneratedProfileValidation.structuralProfiles[profile]?.canonicalIdentity)
        var budget = 2
        let exhausted = InheritedInvariantEvaluator.evaluate(
            root,
            profile: inherited,
            canonicalIdentity: canonical,
            remaining: &budget,
            identifierValueTypes: [field: 778]
        )
        #expect(budget == 0)
        #expect(exhausted.presentTypeFindings.isEmpty)
        #expect(exhausted.findings.count == 1)
        budget = 3
        let proved = InheritedInvariantEvaluator.evaluate(
            root,
            profile: inherited,
            canonicalIdentity: canonical,
            remaining: &budget,
            identifierValueTypes: [field: 778]
        )
        #expect(budget == 1)
        #expect(proved.presentTypeFindings.map(\.rule.id) == [778])
        #expect(proved.findings == exhausted.findings)
        var failures: [AdmissionFailure] = []
        budget = 3
        InheritedInvariantEvaluator.collectFailures(root, fields: [field], opaque: [:], remaining: &budget, into: &failures)
        #expect(failures.isEmpty)
        #expect(budget == 1)
    }
}
