//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct PresentNodeCardinalityTests {
    private let profile = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device", "0.10.0"
    ]
    private let pattern = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-application-version-type"

    private func version(_ code: String) -> String {
        "{\"type\":{\"coding\":[{\"system\":\"\(pattern)\",\"code\":\"\(code)\"}]},\"value\":\"1\"}"
    }

    private func raw(_ versions: String, extra: String = "") throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data("{\"resourceType\":\"Device\",\"version\":\(versions)\(extra)}".utf8))
    }

    private func evidence(
        _ value: LosslessJSONValue, enabled: Bool, accounted: Set<Int> = [], corrupted: Bool = false
    ) throws -> StructuralRuleEvaluator.EmptyEvidence {
        let prior = try #require(GeneratedProfileValidation.emptyOccurrenceProfiles[profile])
        let generated = try #require(GeneratedProfileValidation.presentNodeCardinalityProfiles[profile])
        let canonical = try #require(GeneratedProfileValidation.structuralProfiles[profile]?.canonicalIdentity)
        var ids = accounted
        return StructuralRuleEvaluator.emptyOccurrenceEvidence(
            root: try #require(value.object),
            encoded: prior,
            canonicalProfile: canonical,
            knownModifierContext: StructuralRuleEvaluator.modifierContextIsKnown(value),
            accounted: &ids,
            presentPlan: enabled ? (corrupted ? "bad!" : generated) : nil
        )
    }

    @Test
    func aggregateAndSliceBoundsReusePopulatedNodeAndKeepPriorOutcomes() throws {
        let value = try raw("[\(version("os-version"))]")
        let prior = try evidence(value, enabled: false)
        let actual = try evidence(value, enabled: true)
        #expect(Array(actual.findings.prefix(prior.findings.count)) == prior.findings)
        #expect(actual.notApplicable == prior.notApplicable)
        let ids = [3148, 16244, 16247, 16248]
        #expect(actual.findings.filter { ids.contains($0.rule.id) }.count == ids.count)
        let allCounts = actual.findings.filter { ids.contains($0.rule.id) }.allSatisfy {
            $0.passed && $0.occurrenceCount == 1 && $0.parentIndices.isEmpty
        }
        #expect(allCounts)
        let integrated = try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: profile))
        let integratedBounds = ids.allSatisfy { id in integrated.findings.contains { $0.rule.id == id && $0.passed } }
        #expect(integratedBounds)
        #expect(!integrated.complete)
        let deduped = try evidence(value, enabled: true, accounted: [3148])
        #expect(!deduped.findings.contains { $0.rule.id == 3148 })
        let invalidPlan = try evidence(value, enabled: true, corrupted: true)
        #expect(invalidPlan.findings == prior.findings && invalidPlan.notApplicable == prior.notApplicable)
    }

    @Test
    func selectedUpperBoundAndMixedParentsDeferWithoutNewFailure() throws {
        let repeated = try raw("[\(version("os-version")),\(version("os-version"))]")
        let exceeded = try evidence(repeated, enabled: true)
        #expect(!exceeded.findings.contains { [16247, 16248].contains($0.rule.id) })
        let allPassed = exceeded.findings.allSatisfy { $0.passed }
        #expect(allPassed)
        let types = [3171, 3172]
        let normal = try raw("[\(version("os-version")),\(version("os-build"))]")
        let complete = try evidence(normal, enabled: true)
        for id in types {
            let findings = complete.findings.filter { $0.rule.id == id }
            #expect(findings.map(\.parentIndices) == [[0], [1]])
            let allPassed = findings.allSatisfy { $0.occurrenceCount == 1 && $0.passed }
            #expect(allPassed)
        }
        let mixed = try raw("[\(version("os-version")),{\"value\":\"unknown\"}]")
        let uncertain = try evidence(mixed, enabled: true)
        #expect(!uncertain.findings.contains { types.contains($0.rule.id) })
        let malformed = try raw("[\(version("os-version")),null]")
        #expect(try !evidence(malformed, enabled: true).findings.contains { [3148, 16244, 16247, 16248].contains($0.rule.id) })
        let modifier = try raw("[\(version("os-version"))]", extra: #", "meta":{"modifierExtension":null}"#)
        let withheld = try evidence(modifier, enabled: true)
        #expect(withheld.findings.isEmpty && withheld.notApplicable.isEmpty)
    }

    @Test
    func populatedBoundsAndIdentifierLiteralTypesRetainDisjointAccounting() throws {
        let identity = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate", "0.10.0"
        ]
        let written = try LosslessJSONValue(parsing: Data("""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},
               "system":"https://example.org/record","value":"a"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]},
               "system":"https://example.org/output","value":"b"}]}
            """.utf8))
        let result = try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: identity))
        let typeIDs: Set<Int> = [778, 831, 884]
        let boundIDs: Set<Int> = [764, 765, 824, 877]
        for id in typeIDs {
            let findings = result.findings.filter { $0.rule.id == id }
            #expect(findings.count == 1 && findings.first?.passed == true)
        }
        for id in boundIDs {
            let findings = result.findings.filter { $0.rule.id == id }
            let expectedParents = (id == 764 || id == 765) ? [[0], [1]] : (id == 824 ? [[0]] : [[1]])
            #expect(findings.map(\.parentIndices) == expectedParents)
            let allPassed = findings.allSatisfy { $0.passed && $0.occurrenceCount == 1 }
            #expect(allPassed)
        }
        let newIDs = typeIDs.union(boundIDs)
        let executed = Set(result.findings.map(\.rule.id))
        #expect(newIDs.isSubset(of: executed))
        #expect(newIDs.isDisjoint(with: result.unresolvedRuleIDs))
        #expect(newIDs.isDisjoint(with: result.notApplicableRuleIDs))
        #expect(!result.complete)
    }

    @Test
    func budgetAndCompanionCountsUseSameTraversal() throws {
        let member = try #require(GeneratedProfileValidation.emptyOccurrenceMembers.firstIndex {
            $0.logical == "goalId" && $0.arms.first?.member.repeating == true
        })
        let bounds = GeneratedProfileValidation.Cardinality(minimum: 0, maximum: nil)
        let step = StructuralRuleEvaluator.EmptyStep(
            member: member, aggregate: bounds, selected: bounds, partition: nil, slice: nil, backingValue: false
        )
        let root: [String: LosslessJSONValue] = [
            "goalId": .array([.string("first"), .null]),
            "_goalId": .array([.null, .object(["id": .string("second")])])
        ]
        var walker = StructuralRuleEvaluator.EmptyWalker(root: root)
        var counts: [Int] = []
        guard case .present(let located) = walker.resolve(step, parent: 0, onPresent: { _, count in counts.append(count) }) else {
            Issue.record("Expected aligned primitive occurrences")
            return
        }
        #expect(located.count == 2 && counts == [2])
        var previous = StructuralRuleEvaluator.EmptyWalker(root: root)
        _ = previous.resolve(step, parent: 0)
        #expect(walker.remaining == previous.remaining)
        var exhausted = StructuralRuleEvaluator.EmptyWalker(root: root)
        exhausted.remaining = 1
        var called = false
        guard case .unresolved = exhausted.resolve(step, parent: 0, onPresent: { _, _ in called = true }) else {
            Issue.record("Exhausted read was accepted")
            return
        }
        #expect(!called)
    }
}
