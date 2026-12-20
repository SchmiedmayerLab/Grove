//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct OrdinaryTypeEvidenceTests {
    private let identity = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]
    private let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"

    private func identifier(_ code: String) -> String {
        """
        {"system":"https://example.org/source","value":"abc","type":{"coding":[{"system":"\(system)","code":"\(code)"}]}}
        """
    }

    private func raw(_ fields: String) throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data(("{\"resourceType\":\"Observation\"" + fields + "}").utf8))
    }

    private func evaluate(_ fields: String) throws -> StructuralProfileEvidence {
        let input = try raw(fields)
        return try #require(StructuralRuleEvaluator.evaluate(input, profileIdentity: identity))
    }

    private func positive(_ evidence: StructuralProfileEvidence, ids: Set<Int>) -> Set<Int> {
        Set(evidence.findings.filter { $0.passed && ids.contains($0.rule.id) }.map(\.rule.id))
    }

    @Test
    func identifiersUsePhysicalAggregateAndNamedIndices() throws {
        let result = try evaluate(",\"identifier\":[\(identifier("source-output")),\(identifier("source-record"))]")
        let ids: Set<Int> = [742, 766, 772, 794, 820, 825, 847, 873, 878]
        #expect(positive(result, ids: ids) == ids)
        #expect(result.findings.first { $0.rule.id == 742 }?.occurrenceCount == 2)
        #expect(result.findings.first { $0.rule.id == 794 }?.selectedOccurrenceIndices == [1])
        #expect(result.findings.first { $0.rule.id == 847 }?.selectedOccurrenceIndices == [0])
        #expect(result.findings.filter { $0.rule.id == 766 }.map(\.parentIndices) == [[0], [1]])
        #expect(result.findings.first { $0.rule.id == 825 }?.parentIndices == [1])
        #expect(result.findings.first { $0.rule.id == 878 }?.parentIndices == [0])
        let conditional = try conditionalOccurrenceEvidenceIDs(result, excluding: [742])
        #expect(ids.subtracting([742]).isSubset(of: conditional))
        #expect(!conditional.contains(742))
    }

    @Test
    func malformedIdentifierOrCompanionDoesNotProveCompleteLiteral() throws {
        let valid = identifier("source-record")
        let controls = [
            "{}",
            valid.replacingOccurrences(of: #""value":"abc""#, with: #""value":false"#),
            valid.replacingOccurrences(of: #""value":"abc""#, with: #""value":"abc","_value":{"id":"x"}"#),
            valid.replacingOccurrences(of: #""value":"abc""#, with: #""value":"abc","use":"official""#),
            valid.replacingOccurrences(of: #""value":"abc""#, with: #""value":"abc","unknown":true"#),
            valid.replacingOccurrences(of: "https://example.org/source", with: "not a URI"),
            valid.replacingOccurrences(of: #""code":"source-record""#, with: #""code":"source-record","_code":{"id":"x"}"#),
            valid.replacingOccurrences(of: #""code":"source-record"}]"#, with: #""code":"source-record"},{"system":"\#(system)","code":"source-output"}]"#)
        ]
        let ids: Set<Int> = [742, 766, 772, 794, 820, 825, 847, 873, 878]
        for item in controls {
            let evidence = try evaluate(",\"identifier\":[\(item)]")
            #expect(positive(evidence, ids: ids).isEmpty)
        }
        for fields in ["", #","identifier":[] "#, #","identifier":{}"#, #","identifier":[null]"#] {
            let evidence = try evaluate(fields)
            #expect(positive(evidence, ids: ids).isEmpty)
        }
    }

    @Test
    func sameReadProvesMetaConceptDateTimeAndQuantityTypes() throws {
        let result = try evaluate("""
        ,"meta":{"profile":["https://example.org/profile#version"]},
        "category":[{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"vital-signs"}]}],
        "code":{"coding":[{"system":"http://loinc.org","code":"8867-4"}]},
        "effectiveDateTime":"2026-12-19T12:00:00Z",
        "valueQuantity":{"value":73,"unit":"beats/minute","system":"http://unitsofmeasure.org","code":"/min"}
        """)
        let ids: Set<Int> = [647, 973, 981, 1088, 1129, 1146, 1160, 1168, 1175]
        #expect(positive(result, ids: ids) == ids)
        #expect(result.findings.first { $0.rule.id == 1146 }?.parentIndices == [0])
    }

    @Test
    func otherLiteralTypesDeferMalformedCompanionsAndAmbiguousArms() throws {
        let invalid = [
            (647, #","meta":{"profile":["https://example.org/profile"],"_profile":[{"id":"x"}]}"#),
            (647, #","meta":{"profile":["https://["]}"#),
            (647, #","meta":{"profile":["https://example.org/profile#first#second"]}"#),
            (647, #","meta":{"profile":["https://example.org/profile","https://["]}"#),
            (981, #","code":{"coding":[{"system":"http://loinc.org","code":"8867-4","_code":{"id":"x"}}]}"#),
            (1088, #","effectiveDateTime":"2026-12-19T12:00:00Z","_effectiveDateTime":{"id":"x"}"#),
            (1088, #","effectiveDateTime":"2026-12-19T12:00:00Z","effectivePeriod":{"start":"2026-12-19T12:00:00Z"}"#),
            (1088, #","effectiveDateTime":"2026-02-30T12:00:00Z""#),
            (1129, #","valueQuantity":{"value":73,"unit":"beats/minute","system":"http://unitsofmeasure.org","code":"/min","comparator":"<"}"#)
        ]
        for (id, fields) in invalid {
            let evidence = try evaluate(fields)
            #expect(positive(evidence, ids: [id]).isEmpty)
        }
        let modified = try raw(",\"identifier\":[\(identifier("source-record"))],\"meta\":{\"modifierExtension\":null}")
        if let evidence = StructuralRuleEvaluator.evaluate(modified, profileIdentity: identity) {
            #expect(positive(evidence, ids: [742, 794]).isEmpty)
        }
    }

    @Test
    func physicalCacheAndIndependentBudget() throws {
        let input = try raw(",\"identifier\":[\(identifier("source-record"))]")
        let members = try #require(input.object?["identifier"]?.array?.first?.object)
        let path = try #require(AdmissionOccurrencePath().appending(0))
        let located = InheritedInvariantEvaluator.Located(
            indices: path, occurrence: .init(index: 0, members: members, hasValue: false, representation: .object, shape: nil, typeCode: "Identifier")
        )
        var cache = StructuralRuleEvaluator.OrdinaryTypeCache()
        let first = cache.proves(located, member: "identifier", kind: .identifier)
        let afterFirst = cache.remaining
        let second = cache.proves(located, member: "identifier", kind: .identifier)
        #expect(first && second && cache.remaining == afterFirst)
        let invalid = InheritedInvariantEvaluator.Located(
            indices: path, occurrence: .init(index: 0, members: [:], hasValue: false, representation: .object, shape: nil, typeCode: "Identifier")
        )
        let invalidResult = cache.proves(invalid, member: "other", kind: .identifier)
        #expect(!invalidResult)
        cache.remaining = 0
        let emptyBudgetResult = cache.proves(located, member: "identifier", kind: .identifier)
        #expect(!emptyBudgetResult)
        var exhausted = StructuralRuleEvaluator.OrdinaryTypeCache()
        exhausted.remaining = 1
        let exhaustedResult = exhausted.proves(located, member: "identifier", kind: .identifier)
        #expect(!exhaustedResult)
        #expect(exhausted.remaining == 0)
    }

    @Test
    func canceledEvaluationSuppliesNoOrdinaryEvidence() async throws {
        let input = try raw(",\"identifier\":[\(identifier("source-record"))]")
        let profile = identity
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return StructuralRuleEvaluator.evaluate(input, profileIdentity: profile)
        }
        if let evidence = await task.value {
            #expect(positive(evidence, ids: [742, 794]).isEmpty)
        }
    }
}
