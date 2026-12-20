//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct PlanActionCodeBridgeCancellationTests {
    private static let identity = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/PlanDefinition", "4.0.1"]

    private func field(_ rule: Int) throws -> Int {
        try #require(GeneratedProfileValidation.requiredBindingFields.firstIndex { $0.ruleID == rule })
    }

    private func plan(_ bindings: [Int]) -> ProfileAdmissionEvaluator.Plan {
        .init(
            resourceType: "PlanDefinition",
            identities: [Self.identity],
            direct: [],
            nested: .init(ordinary: [], identifierGroups: []),
            inherited: [],
            opaqueFields: [:],
            identifierBounds: [:],
            presenceLayouts: [],
            bindings: bindings,
            sourceTypePlans: [],
            staticRuleIDs: [],
            explicitClaims: [],
            typedFallback: []
        )
    }

    @Test
    func cancellationDuringRecursiveAndSecondaryTraversalRollsBackBridgeFindings() async throws {
        let recursive = try LosslessJSONValue(parsing: Data("""
            {"resourceType":"PlanDefinition","status":"Active","action":[{"priority":"Routine","action":[{"priority":"stat"}]}]}
            """.utf8))
        let secondary = try LosslessJSONValue(parsing: Data("""
            {"resourceType":"PlanDefinition","status":"Active","action":[{"relatedAction":[{"relationship":"After"},{"relationship":"after"}]}]}
            """.utf8))
        try await verifyCancellation(recursive, fields: [field(29127), field(24885)], traversalCheckpoint: 7, expectedRemaining: 4092)
        try await verifyCancellation(secondary, fields: [field(29127), field(24993)], traversalCheckpoint: 9, expectedRemaining: 4091)
    }

    private func verifyCancellation(
        _ value: LosslessJSONValue, fields: [Int], traversalCheckpoint: Int, expectedRemaining: Int
    ) async throws {
        let root = try #require(value.object)
        let collectorTask = Task {
            let prior = AdmissionFailure(ruleID: -1, location: "prior", kind: .binding)
            var failures = [prior]
            var remaining = 4096
            var checkpoints = 0
            do {
                try RequiredBindingEvaluator.collectFailuresThrowing(
                    root, fields: fields, skipping: [], remaining: &remaining, into: &failures, checkCancellation: {
                        checkpoints += 1
                        if checkpoints == traversalCheckpoint + 3 {
                            withUnsafeCurrentTask { $0?.cancel() }
                        }
                        try Task.checkCancellation()
                    }
                )
                Issue.record("Collector returned after cancellation")
            } catch is CancellationError {
                #expect(checkpoints == traversalCheckpoint + 3)
                #expect(remaining == expectedRemaining)
                #expect(failures == [prior])
                throw CancellationError()
            }
        }
        do {
            try await collectorTask.value
            Issue.record("Collector did not propagate cancellation")
        } catch is CancellationError {}
        let selected = plan(fields)
        let boundaryTask = Task {
            var checkpoints = 0
            do {
                _ = try ProfileAdmissionEvaluator.failures(
                    written: value, identity: Self.identity, plans: [Self.identity: selected], checkCancellation: {
                        checkpoints += 1
                        if checkpoints == traversalCheckpoint + 5 {
                            withUnsafeCurrentTask { $0?.cancel() }
                        }
                        try Task.checkCancellation()
                    }
                )
                Issue.record("Throwing profile returned partial diagnostics")
            } catch is CancellationError {
                #expect(checkpoints == traversalCheckpoint + 5)
                throw CancellationError()
            }
        }
        do {
            try await boundaryTask.value
            Issue.record("Throwing profile did not propagate cancellation")
        } catch is CancellationError {}
    }

    @Test
    func throwingBridgeRetainsDepthFiveSecondaryLocation() throws {
        var action: LosslessJSONValue = .object(["relatedAction": .array([.object(["relationship": .string("After")])])])
        for _ in 0..<4 {
            action = .object(["action": .array([action])])
        }
        let value = LosslessJSONValue.object(["resourceType": .string("PlanDefinition"), "action": .array([action])])
        let selected = try plan([field(24993)])
        let findings = try ProfileAdmissionEvaluator.failures(written: value, identity: Self.identity, plans: [Self.identity: selected])
        #expect(findings.count == 1)
        #expect(findings.first?.location == "PlanDefinition" + String(repeating: ".action[0]", count: 5) + ".relatedAction[0].relationship")
    }
}
