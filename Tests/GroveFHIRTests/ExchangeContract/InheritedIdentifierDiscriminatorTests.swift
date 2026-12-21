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

struct InheritedIdentifierDiscriminatorTests {
    private typealias Evaluator = InheritedInvariantEvaluator

    private enum SelectionSnapshot<Element: Equatable>: Equatable {
        case known([Element])
        case unresolved
    }

    private struct LocatedSnapshot: Equatable {
        let indices: [Int]
        let members: [String: LosslessJSONValue]
        let hasValue: Bool
        let representation: Evaluator.Representation
        let shape: Int?
        let typeCode: String?
    }

    private let roleSystem = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"

    private func identifier(_ code: String, system: String? = nil, extra: [String: LosslessJSONValue] = [:]) -> LosslessJSONValue {
        .object(extra.merging([
            "type": .object(["coding": .array([.object(["system": .string(system ?? roleSystem), "code": .string(code)])])])
        ]) { _, literal in literal })
    }

    private func occurrences(_ values: [LosslessJSONValue]) throws -> [Evaluator.Occurrence] {
        try values.enumerated().map { index, value in
            .init(index: index, members: try #require(value.object), hasValue: false, representation: .object, shape: nil, typeCode: "Identifier")
        }
    }

    private func indices(_ result: Evaluator.ReadResult) -> SelectionSnapshot<Int> {
        guard case .known(let selected) = result else {
            return .unresolved
        }
        return .known(selected.map(\.index))
    }

    @Test
    func independentRolesKeepPhysicalIndicesAndLiteralByteEquality() throws {
        let values = try occurrences([
            identifier("writer-record"), identifier("source-output"), identifier("source-record"),
            identifier("source-record", extra: ["_use": .object(["id": .string("metadata")])]),
            identifier("Source-record"), identifier("source-record", system: "urn:iso:std:iso:11073:10101"),
            identifier("e\u{301}"), identifier("é")
        ])
        var discriminators = Evaluator.IdentifierDiscriminators()
        for (code, expected) in [("source-record", [2, 3]), ("source-output", [1]), ("writer-record", [0]), ("source-record", [2, 3])] {
            let selector = RequiredBindingEvaluator.IdentifierSlice(name: code, system: roleSystem, code: code)
            #expect(indices(discriminators.select(values, memberIndex: 0, selector: selector)) == .known(expected))
        }
        let unicode = RequiredBindingEvaluator.IdentifierSlice(name: "unicode", system: roleSystem, code: "é")
        #expect(indices(discriminators.select(values, memberIndex: 0, selector: unicode)) == .known([7]))
        let urn = RequiredBindingEvaluator.IdentifierSlice(name: "urn", system: "urn:iso:std:iso:11073:10101", code: "source-record")
        #expect(indices(discriminators.select(values, memberIndex: 0, selector: urn)) == .known([5]))
    }

    @Test
    func ambiguousAndNonliteralDiscriminatorsRemainUnresolvedForEveryRole() throws {
        let valid = identifier("source-record")
        let coding: LosslessJSONValue = .object(["system": .string(roleSystem), "code": .string("source-output")])
        let annotated: LosslessJSONValue = .object([
            "system": .string(roleSystem), "code": .string("source-output"), "_code": .object(["id": .string("metadata")])
        ])
        let invalid: [LosslessJSONValue] = [
            .object(["value": .string("missing-type")]),
            .object(["type": .object(["coding": .array([coding, coding])])]),
            .object(["type": .object(["coding": .array([coding, valid])])]),
            .object(["type": .object(["coding": .array([annotated])])]),
            .object(["type": .object(["coding": .array([coding]), "_text": .object(["id": .string("metadata")])])]),
            identifier("source-record", system: "https://-bad.example"),
            identifier("source-record", system: "https://example.org/a%20b"),
            identifier("source-record", system: "https://example.org/" + String(repeating: "a", count: 1024)),
            identifier("source  record"), identifier("source-record", extra: ["_system": .object(["id": .string("metadata")])]),
            identifier("source-record", extra: ["extension": .array([.object(["url": .string("https://example.org/a")])])])
        ]
        for bad in invalid {
            let values = try occurrences([valid, bad])
            var discriminators = Evaluator.IdentifierDiscriminators()
            for code in ["source-record", "source-output", "writer-record", "source-record"] {
                let selector = RequiredBindingEvaluator.IdentifierSlice(name: code, system: roleSystem, code: code)
                #expect(indices(discriminators.select(values, memberIndex: 0, selector: selector)) == .unresolved)
            }
        }
    }

    private func snapshot(_ result: Evaluator.LocatedResult) -> SelectionSnapshot<LocatedSnapshot> {
        guard case .known(let values) = result else {
            return .unresolved
        }
        return .known(values.map {
            LocatedSnapshot(
                indices: $0.indices.indices,
                members: $0.occurrence.members,
                hasValue: $0.occurrence.hasValue,
                representation: $0.occurrence.representation,
                shape: $0.occurrence.shape,
                typeCode: $0.occurrence.typeCode
            )
        })
    }

    @Test
    func generatedTraversalRetainsBudgetAndExtensionSelection() throws {
        let roleRules: Set<Int> = [806, 859, 912]
        let bindingFields = GeneratedProfileValidation.requiredBindingFields
        let bindingIndices = Set(bindingFields.indices.filter { roleRules.contains(bindingFields[$0].ruleID) })
        try #require(bindingIndices.count == roleRules.count)
        let sourceRecord = try #require(bindingIndices.first { bindingFields[$0].ruleID == 806 })
        let fields = GeneratedProfileValidation.inheritedInvariantFields.filter {
            $0.identifierSliceBindingField.map(bindingIndices.contains) == true
        }
        #expect(Set(fields.compactMap(\.identifierSliceBindingField)) == bindingIndices)
        #expect(fields.contains { $0.identifierExtensionSlice })
        let extensionValue: LosslessJSONValue = .array([.object(["url": .string("https://example.org/a"), "valueCode": .string("yes")])])
        let roots: [[String: LosslessJSONValue]] = [
            [:], ["identifier": .array([])], ["identifier": .null],
            [
                "identifier": .array([
                    identifier("source-output", extra: ["system": .string("https://example.org/output"), "value": .string("one")]),
                    identifier("source-record", extra: ["_use": .object(["id": .string("only")]), "period": .object(["id": .string("only")])]),
                    identifier("writer-record", extra: ["use": .string("official")])
                ])
            ],
            ["identifier": .array([identifier("source-record", extra: ["extension": extensionValue]), identifier("source-output")])],
            ["identifier": .array([identifier("source-record"), .object([:])])]
        ]
        for root in roots {
            for budget in [0, 1, 2, 3, 8, 16, 33, 128, 4096] {
                var shared = Evaluator.IdentifierDiscriminators()
                var sharedRemaining = budget
                var freshRemaining = budget
                for field in fields {
                    var fresh = Evaluator.IdentifierDiscriminators()
                    let cached = Evaluator.locate(field, root: root, identifierDiscriminators: &shared, remaining: &sharedRemaining)
                    let uncached = Evaluator.locate(field, root: root, identifierDiscriminators: &fresh, remaining: &freshRemaining)
                    #expect(snapshot(cached) == snapshot(uncached))
                    #expect(sharedRemaining == freshRemaining)
                }
            }
        }
        let extended = ["identifier": LosslessJSONValue.array([identifier("source-record", extra: ["extension": extensionValue])])]
        let preserved = try #require(fields.first { $0.identifierSliceBindingField == sourceRecord && $0.identifierExtensionSlice })
        let plain = try #require(fields.first { $0.identifierSliceBindingField == sourceRecord && !$0.identifierExtensionSlice && $0.parents.isEmpty })
        var shared = Evaluator.IdentifierDiscriminators()
        var remaining = 4096
        #expect(snapshot(Evaluator.locate(plain, root: extended, identifierDiscriminators: &shared, remaining: &remaining)) == .unresolved)
        let preservedResult = snapshot(Evaluator.locate(preserved, root: extended, identifierDiscriminators: &shared, remaining: &remaining))
        if case .known(let snapshots) = preservedResult {
            #expect(snapshots.map(\.indices) == [[0, 0]])
        } else {
            Issue.record("Expected the extension occurrence to be resolved")
        }
        #expect(snapshot(Evaluator.locate(plain, root: extended, identifierDiscriminators: &shared, remaining: &remaining)) == .unresolved)
    }
}
