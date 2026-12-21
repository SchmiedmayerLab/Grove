//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct PlanActionCodeBindingTests {
    private typealias Field = RequiredBindingEvaluator.Field
    private typealias Plan = RequiredBindingEvaluator.PlanActionCode
    private typealias Table = RequiredBindingEvaluator.Table
    private let priority = Table(system: "http://hl7.org/fhir/request-priority", versions: ["4.0.1"], allowsImplicitVersion: true, codes: ["asap", "routine", "stat", "urgent"])
    private let relationship = Table(
        system: "http://hl7.org/fhir/action-relationship-type",
        versions: ["4.0.1"],
        allowsImplicitVersion: true,
        codes: ["after", "after-end", "after-start", "before", "before-end", "before-start", "concurrent", "concurrent-with-end", "concurrent-with-start"]
    )
    private let participant = Table(system: "http://hl7.org/fhir/action-participant-type", versions: ["4.0.1"], allowsImplicitVersion: true, codes: ["device", "patient", "practitioner", "related-person"])

    private func parsed(_ json: String) throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data(json.utf8))
    }

    private func evidence(
        _ value: LosslessJSONValue, field: Field, plan: Plan, table: Table, budget: Int = 4096
    ) throws -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        let root = try #require(value.object)
        var remaining = budget
        let result = field.planActionCodeEvidence(in: root, plan: plan, table: table, remaining: &remaining)
        var compact: [RequiredBindingEvaluator.Occurrence] = []
        var compactRemaining = budget
        let unresolved = try field.inspectPlanActionCodes(in: root, plan: plan, table: table, remaining: &compactRemaining) { compact.append($0) }
        #expect(compact == result.values)
        #expect(unresolved == result.unresolved)
        #expect(compactRemaining == remaining)
        return result
    }

    @Test
    func recursiveLiteralActionCodesRetainEveryPhysicalParentPath() throws {
        let field = Field(name: "priority", kind: .code, repeating: false, table: 3, ruleID: 24885, planActionCode: .action, canonicalRule: "{}")
        let value = try parsed("""
            {"resourceType":"PlanDefinition","action":[
              {"priority":"routine","action":[{"priority":"Urgent","action":[{"priority":"stat"}]}]},
              {"id":"without-priority"},{"priority":"asap"}
            ]}
            """)
        let result = try evidence(value, field: field, plan: .action, table: priority)
        #expect(field.diagnosticPath == "action.priority")
        #expect(result.values.map(\.index) == [0, 0, 0, 2])
        #expect(result.values.map(\.parentIndices) == [[], [0], [0, 0], []])
        #expect(result.values.map(\.membership) == [.member, .nonmember, .member, .member])
        #expect(!result.unresolved)
    }

    @Test
    func recursiveSecondaryBackbonesPreserveSeparateIndicesAndRequiredValue() throws {
        let field = Field(name: "relationship", kind: .code, repeating: false, table: 0, ruleID: 24993, planActionCode: .relatedAction, canonicalRule: "{}")
        let value = try parsed("""
            {"resourceType":"PlanDefinition","action":[{"action":[
              {"relatedAction":[{"actionId":"missing"},{"relationship":"after-end"},{"relationship":"After"}]},
              {"relatedAction":[{"relationship":"concurrent"}]}
            ]}]}
            """)
        let result = try evidence(value, field: field, plan: .relatedAction, table: relationship)
        #expect(field.diagnosticPath == "action.relatedAction.relationship")
        #expect(result.values.map(\.index) == [1, 2, 0])
        #expect(result.values.map(\.parentIndices) == [[0, 0], [0, 0], [0, 1]])
        #expect(result.values.map(\.membership) == [.member, .nonmember, .member])
        #expect(result.unresolved)
        let participantField = Field(name: "type", kind: .code, repeating: false, table: 0, ruleID: 25031, planActionCode: .participant, canonicalRule: "{}")
        let people = try parsed(#"{"resourceType":"PlanDefinition","action":[{"action":[{"participant":[{"type":"patient"},{"type":"Practitioner"}]}]}]}"#)
        let participants = try evidence(people, field: participantField, plan: .participant, table: participant)
        #expect(participants.values.map(\.parentIndices) == [[0, 0], [0, 0]])
        #expect(participants.values.map(\.index) == [0, 1])
        #expect(participants.values.map(\.membership) == [.member, .nonmember])
        #expect(!participants.unresolved)
    }

    @Test
    func basePlanActionConditionsUseThePinnedBindingAndOriginalIndices() throws {
        let identity = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/PlanDefinition", "4.0.1"]
        let shapeIndex = try #require(GeneratedProfileValidation.requiredBindingProfiles[identity])
        let shape = GeneratedProfileValidation.requiredBindingProfileShapes[shapeIndex]
        let field = try #require(shape.fields.map { GeneratedProfileValidation.requiredBindingFields[$0] }.first { $0.ruleID == 24945 })
        let plan = try #require(field.planActionCode)
        #expect(plan == .condition)
        let originalTable = GeneratedProfileValidation.requiredBindingTables[field.table]
        let active = try parsed(#"""
            {"resourceType":"PlanDefinition","action":[{"condition":[{"kind":"applicability"}],"action":[
                {"condition":[{"kind":"start"},{"kind":"Start"},{"id":"without-kind"}]}
            ]}]}
            """#)
        let result = try evidence(active, field: field, plan: plan, table: originalTable)
        #expect(field.diagnosticPath == "action.condition.kind")
        #expect(result.values.map(\.parentIndices) == [[0], [0, 0], [0, 0]])
        #expect(result.values.map(\.index) == [0, 0, 1])
        #expect(result.values.map(\.membership) == [.member, .member, .nonmember])
        #expect(result.unresolved)
        let absent = try parsed(#"{"resourceType":"PlanDefinition"}"#)
        let bindings = try #require(RequiredBindingEvaluator.evaluate(absent, profileIdentity: identity))
        #expect(bindings.notApplicableRuleIDs.contains(field.ruleID))
    }

    @Test
    func unsupportedRecursiveEdgeAndExtensionCannotProveAbsence() throws {
        let field = Field(name: "priority", kind: .code, repeating: false, table: 3, ruleID: 24885, planActionCode: .action, canonicalRule: "{}")
        for malformed in [
            #"{"action":{"priority":"Urgent"}}"#,
            #"{"_action":{"id":"metadata"}}"#,
            #"{"extension":[{"url":"http://example.org/unknown"}],"action":[{"priority":"Urgent"}]}"#,
            #"{"modifierExtension":[{"url":"http://example.org/unknown"}],"action":[{"priority":"Urgent"}]}"#,
            #"{"priority":"stat","_priority":{"id":"metadata"}}"#
        ] {
            let root = try parsed("""
                {"resourceType":"PlanDefinition","action":[\(malformed),{"priority":"routine"}]}
                """)
            let result = try evidence(root, field: field, plan: .action, table: priority)
            #expect(result.values.map(\.index) == [1])
            #expect(result.values.map(\.membership) == [.member])
            #expect(result.unresolved)
        }
        let unrelated = try parsed(#"{"resourceType":"PlanDefinition","other":{"action":[{"priority":"Urgent"}]},"action":[{"id":"without-priority"}]}"#)
        let noWildcard = try evidence(unrelated, field: field, plan: .action, table: priority)
        #expect(noWildcard.values.isEmpty)
        #expect(!noWildcard.unresolved)
        let bounded = try evidence(try parsed(#"{"resourceType":"PlanDefinition","action":[{"priority":"routine"}]}"#), field: field, plan: .action, table: priority, budget: 1)
        #expect(bounded.values.isEmpty)
        #expect(bounded.unresolved)
    }

    @Test
    func cancellationBetweenRecursiveActionsDiscardsBufferedNonmember() async throws {
        let field = Field(name: "priority", kind: .code, repeating: false, table: 3, ruleID: 24885, planActionCode: .action, canonicalRule: "{}")
        let root = try #require(parsed(#"{"resourceType":"PlanDefinition","action":[{"priority":"Routine","action":[{"priority":"stat"}]}]}"#).object)
        // Seven checkpoints reach the second action, after the first primitive and child edge were consumed.
        try await assertCancelled(root: root, field: field, plan: .action, table: priority, expecting: (7, 4093))
    }

    @Test
    func cancellationBetweenSecondaryOccurrencesDiscardsBufferedNonmember() async throws {
        let field = Field(name: "relationship", kind: .code, repeating: false, table: 0, ruleID: 24993, planActionCode: .relatedAction, canonicalRule: "{}")
        let root = try #require(parsed(#"{"resourceType":"PlanDefinition","action":[{"relatedAction":[{"relationship":"After"},{"relationship":"after"}]}]}"#).object)
        // Nine checkpoints reach the second relationship, after both parents and the first primitive were consumed.
        try await assertCancelled(root: root, field: field, plan: .relatedAction, table: relationship, expecting: (9, 4092))
    }

    private func assertCancelled(
        root: RequiredBindingEvaluator.Object,
        field: Field,
        plan: Plan,
        table: Table,
        expecting expected: (checkpoint: Int, remaining: Int)
    ) async throws {
        let task = Task {
            var remaining = 4096
            var checkpoints = 0
            var recorded: [RequiredBindingEvaluator.Occurrence] = []
            do {
                _ = try field.inspectPlanActionCodes(
                    in: root,
                    plan: plan,
                    table: table,
                    remaining: &remaining,
                    checkCancellation: {
                        checkpoints += 1
                        if checkpoints == expected.checkpoint {
                            withUnsafeCurrentTask { $0?.cancel() }
                        }
                        try Task.checkCancellation()
                    }
                ) { recorded.append($0) }
                Issue.record("Cancelled traversal returned")
            } catch is CancellationError {
                #expect(checkpoints == expected.checkpoint)
                #expect(remaining == expected.remaining)
                #expect(recorded.isEmpty)
                throw CancellationError()
            }
        }
        do {
            try await task.value
            Issue.record("Cancellation did not propagate to the caller")
        } catch is CancellationError {
            // The throwing caller never obtains the partial diagnostics.
        }
    }

    @Test
    func depthLimitKeepsUnvisitedOccurrencesUnresolved() throws {
        let field = Field(name: "priority", kind: .code, repeating: false, table: 3, ruleID: 24885, planActionCode: .action, canonicalRule: "{}")
        var action: LosslessJSONValue = .object(["priority": .string("routine")])
        for _ in 0..<31 {
            action = .object(["action": .array([action])])
        }
        let withinLimit = try evidence(.object(["resourceType": .string("PlanDefinition"), "action": .array([action])]), field: field, plan: .action, table: priority)
        #expect(withinLimit.values.map(\.parentIndices) == [Array(repeating: 0, count: 31)])
        #expect(withinLimit.values.map(\.membership) == [.member])
        #expect(!withinLimit.unresolved)
        let located = try #require(withinLimit.values.first)
        #expect(field.planActionFailureLocation(located, plan: .action) == "PlanDefinition" + String(repeating: ".action[0]", count: 32) + ".priority")
        let deeper = try evidence(
            .object(["resourceType": .string("PlanDefinition"), "action": .array([.object(["action": .array([action])])])]),
            field: field,
            plan: .action,
            table: priority
        )
        #expect(deeper.values.isEmpty)
        #expect(deeper.unresolved)
    }
}
