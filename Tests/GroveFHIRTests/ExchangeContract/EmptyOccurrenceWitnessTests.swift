//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
import Testing


struct EmptyOccurrenceWitnessTests {
    private static let bundle = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle", "0.10.0"
    ]
    private static let observation = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate", "0.10.0"
    ]

    private func evidence(_ raw: String, profile: [String]) throws -> StructuralRuleEvaluator.EmptyEvidence {
        let written = try LosslessJSONValue(parsing: Data(raw.utf8))
        let root = try #require(written.object)
        let definition = try #require(GeneratedProfileValidation.structuralProfiles[profile])
        let encoded = try #require(GeneratedProfileValidation.emptyOccurrenceProfiles[profile])
        var accounted: Set<Int> = []
        return StructuralRuleEvaluator.emptyOccurrenceEvidence(
            root: root,
            encoded: encoded,
            canonicalProfile: definition.canonicalIdentity,
            knownModifierContext: StructuralRuleEvaluator.modifierContextIsKnown(written),
            accounted: &accounted
        )
    }

    @Test
    func reachedZeroAndDescendantAbsenceRetainParentIndices() throws {
        let raw = #"{"resourceType":"Bundle","entry":[{"fullUrl":"urn:one"},{"fullUrl":"urn:two"}]}"#
        let result = try evidence(raw, profile: Self.bundle)
        let findings = result.findings.filter { $0.rule.id == 16923 }
        #expect(findings.map(\.parentIndices) == [[0], [1]])
        #expect(findings.allSatisfy { $0.passed && $0.occurrenceCount == 0 })
        #expect(result.notApplicable.contains(16920))
        #expect(result.notApplicable.contains(16925))
        #expect(result.notApplicable.contains(16908))
        #expect(result.notApplicable.contains(16942))
        let uniqueIDs = Set(result.findings.map(\.rule.id) + result.notApplicable)
        #expect(result.mappedCount == uniqueIDs.count)
        let integrated = try #require(StructuralRuleEvaluator.evaluate(
            LosslessJSONValue(parsing: Data(raw.utf8)), profileIdentity: Self.bundle
        ))
        #expect(integrated.findings.contains { $0.rule.id == 16923 && $0.passed })
        #expect(!integrated.complete)
    }

    @Test
    func mixedParentsAndMissingRequiredAncestorNeverProveBlanketAbsence() throws {
        let parents = [#"{"fullUrl":"urn:one"}"#, #"{"request":{"method":"GET"}}"#]
        for entries in [parents, Array(parents.reversed())] {
            let raw = #"{"resourceType":"Bundle","entry":["# + entries.joined(separator: ",") + "]}"
            let result = try evidence(raw, profile: Self.bundle)
            #expect(!result.findings.contains { $0.rule.id == 16923 })
            #expect(!result.notApplicable.contains(16920))
            #expect(!result.notApplicable.contains(16942))
            #expect(result.notApplicable.contains(16908))
        }
        let missing = try evidence(#"{"resourceType":"Bundle"}"#, profile: Self.bundle)
        #expect(!missing.findings.contains { $0.rule.id == 16923 })
        #expect(!missing.notApplicable.contains(16920))
    }

    @Test
    func choiceAndPrimitiveBackingValue() throws {
        let actual = try evidence(
            #"{"resourceType":"Observation","effectiveDateTime":"2026-12-19T12:00:00Z"}"#, profile: Self.observation
        )
        #expect(actual.findings.contains { $0.rule.id == 1007 })
        #expect(actual.findings.contains { $0.rule.id == 1008 })
        #expect(!actual.notApplicable.contains(1108))
        #expect(!actual.findings.contains { $0.rule.id == 1110 })
        let annotated = try evidence(
            #"{"resourceType":"Observation","_effectiveDateTime":{"id":"visible"}}"#, profile: Self.observation
        )
        #expect(annotated.findings.contains { $0.rule.id == 1007 })
        #expect(annotated.findings.contains { $0.rule.id == 1110 })
        for raw in [
            #"{"resourceType":"Observation"}"#,
            #"{"resourceType":"Observation","effectiveDateTime":"2026-12-19T12:00:00Z","effectivePeriod":{"start":"2026-12-19"}}"#,
            #"{"resourceType":"Observation","effectiveMystery":"x"}"#,
            #"{"resourceType":"Observation","effectiveDateTime":null}"#
        ] {
            let rejected = try evidence(raw, profile: Self.observation)
            #expect(!rejected.findings.contains { $0.rule.id == 1007 || $0.rule.id == 1008 })
        }
    }

    @Test
    func primitiveArrayCompanionsProhibitedMaximumAndBudget() throws {
        let members = GeneratedProfileValidation.emptyOccurrenceMembers
        let index = try #require(members.firstIndex { $0.logical == "goalId" && $0.arms.first?.member.repeating == true })
        let optional = GeneratedProfileValidation.Cardinality(minimum: 0, maximum: nil)
        let prohibited = GeneratedProfileValidation.Cardinality(minimum: 0, maximum: 0)
        let step = StructuralRuleEvaluator.EmptyStep(
            member: index, aggregate: optional, selected: optional, partition: nil, slice: nil, backingValue: false
        )
        let forbidden = StructuralRuleEvaluator.EmptyStep(
            member: index, aggregate: prohibited, selected: prohibited, partition: nil, slice: nil, backingValue: false
        )
        let root: [String: LosslessJSONValue] = [
            "goalId": .array([.string("first"), .null]),
            "_goalId": .array([.null, .object(["id": .string("second")])])
        ]
        var walker = StructuralRuleEvaluator.EmptyWalker(root: root)
        guard case .present(let values) = walker.resolve(step, parent: 0) else {
            Issue.record("Expected the two aligned primitive occurrences")
            return
        }
        #expect(values.map { $0.indices.indices } == [[0], [1]])
        guard case .unresolved = walker.resolve(forbidden, parent: 0) else {
            Issue.record("A prohibited present field cannot provide empty evidence")
            return
        }
        let goalIDs = try #require(root["goalId"])
        var malformed = StructuralRuleEvaluator.EmptyWalker(root: ["goalId": goalIDs, "_goalId": .array([.null])])
        guard case .unresolved = malformed.resolve(step, parent: 0) else {
            Issue.record("Mismatched primitive companions supplied evidence")
            return
        }
        var exhausted = StructuralRuleEvaluator.EmptyWalker(root: root)
        exhausted.remaining = 1
        guard case .unresolved = exhausted.resolve(step, parent: 0) else {
            Issue.record("Exhausted traversal supplied evidence")
            return
        }
        var empty = StructuralRuleEvaluator.EmptyWalker(root: [:])
        guard case .empty = empty.resolve(forbidden, parent: 0) else {
            Issue.record("Completely absent max-zero field did not supply a witness")
            return
        }
    }

    @Test
    func failedBoundDoesNotPublishPartialCounts() throws {
        let member = try #require(GeneratedProfileValidation.emptyOccurrenceMembers.firstIndex { $0.logical == "udiCarrier" })
        let finite = GeneratedProfileValidation.Cardinality(minimum: 1, maximum: 1)
        let step = StructuralRuleEvaluator.EmptyStep(
            member: member, aggregate: finite, selected: finite, partition: nil, slice: nil, backingValue: false
        )
        let carrier = LosslessJSONValue.object(["deviceIdentifier": .string("one")])
        for carriers in [[carrier], [carrier, carrier]] {
            var walker = StructuralRuleEvaluator.EmptyWalker(root: ["udiCarrier": .array(carriers)])
            walker.remaining = 20
            var counts: [Int] = []
            let result = walker.resolve(step, parent: 0, onPresent: { _, count in counts.append(count) })
            if carriers.count == 1, case .present = result {
                #expect(counts == [1])
            } else if carriers.count == 2, case .unresolved = result {
                #expect(counts.isEmpty)
            } else {
                Issue.record("Unexpected bounded collection state")
            }
        }
    }

    @Test
    func priorOutcomesRetainPrecedenceOverPopulatedEvidence() throws {
        let identity = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device", "0.10.0"
        ]
        let profile = try #require(GeneratedProfileValidation.structuralProfiles[identity])
        let encoded = try #require(GeneratedProfileValidation.emptyOccurrenceProfiles[identity])
        let present = try #require(GeneratedProfileValidation.presentNodeCardinalityProfiles[identity])
        let written = try LosslessJSONValue(parsing: Data(
            #"{"udiCarrier":[{"deviceIdentifier":"one"}]}"#.utf8
        ))
        let root = try #require(written.object)
        var accounted: Set<Int> = [2933]
        let evidence = StructuralRuleEvaluator.emptyOccurrenceEvidence(
            root: root,
            encoded: encoded,
            canonicalProfile: profile.canonicalIdentity,
            knownModifierContext: true,
            accounted: &accounted,
            presentPlan: present
        )
        #expect(!evidence.findings.contains { $0.rule.id == 2933 })
        #expect(accounted.contains(2933))
        #expect(accounted.contains(2934))
        #expect(evidence.findings.filter { $0.rule.id == 2934 }.map(\.occurrenceCount) == [1])
        #expect(evidence.notApplicable.contains(2939))
        #expect(Set(evidence.findings.map(\.rule.id)).union(evidence.notApplicable).count == evidence.mappedCount)
    }

    @Test
    func literalSlicePartitionAndUnknownModifier() throws {
        let selector = StructuralRuleEvaluator.EmptySelector.extensionURL("https://example.test/known")
        let occurrence = InheritedInvariantEvaluator.Occurrence(
            index: 0,
            members: ["url": .string("https://example.test/open")],
            hasValue: false,
            representation: .object,
            shape: nil,
            typeCode: "Extension"
        )
        var remaining = 10
        let open = StructuralRuleEvaluator.EmptyPartition(closed: false, selectors: [selector])
        guard case .known(let outside) = open.classify([occurrence], remaining: &remaining) else {
            Issue.record("An unambiguous open unmatched slice was refused")
            return
        }
        #expect(outside == [nil])
        let closed = StructuralRuleEvaluator.EmptyPartition(closed: true, selectors: [selector])
        guard case .unresolved = closed.classify([occurrence], remaining: &remaining) else {
            Issue.record("An unmatched closed slice was accepted")
            return
        }
        let duplicate = StructuralRuleEvaluator.EmptySelector.extensionURL("https://example.test/open")
        let ambiguous = StructuralRuleEvaluator.EmptyPartition(closed: false, selectors: [duplicate, duplicate])
        guard case .unresolved = ambiguous.classify([occurrence], remaining: &remaining) else {
            Issue.record("Ambiguous slice selection supplied evidence")
            return
        }
        let modified = try evidence(
            #"{"resourceType":"Bundle","entry":[{"fullUrl":"urn:test","resource":{"modifierExtension":[]}}]}"#,
            profile: Self.bundle
        )
        #expect(modified.findings.isEmpty && modified.notApplicable.isEmpty)
    }

    @Test
    func exhaustedModifierScanAndUnrecognizedProfileCannotSupplyEvidence() throws {
        let filler = Array(repeating: #"{"fullUrl":"urn:test"}"#, count: 4097).joined(separator: ",")
        let raw = #"{"resourceType":"Bundle","entry":["# + filler + "]}"
        let exhausted = try evidence(raw, profile: Self.bundle)
        #expect(exhausted.findings.isEmpty && exhausted.notApplicable.isEmpty)
        let written = try LosslessJSONValue(parsing: Data(#"{"resourceType":"Bundle"}"#.utf8))
        let differentVersion = [Self.bundle[0], Self.bundle[1], "unrecognized"]
        #expect(StructuralRuleEvaluator.evaluate(written, profileIdentity: differentVersion) == nil)
        let truncated = Data([1, 0, 0]).base64EncodedString()
        guard case .unresolved = StructuralRuleEvaluator.emptyPlan(truncated) else {
            Issue.record("Truncated plan was accepted")
            return
        }
    }
}


/// Accounting tests subtract observed conditional evidence rule IDs, counting root bounds even when they fail.
/// Earlier accounting stages and duplicate routes are excluded.
func conditionalOccurrenceEvidenceIDs(_ evidence: StructuralProfileEvidence, excluding prior: Set<Int>) throws -> Set<Int> {
    let encoded = try #require(GeneratedProfileValidation.emptyOccurrenceProfiles[evidence.identity])
    guard case .known(let nodes) = StructuralRuleEvaluator.emptyPlan(encoded) else {
        Issue.record("Generated empty witness plan did not decode")
        return []
    }
    let present = StructuralRuleEvaluator.presentNodePlan(GeneratedProfileValidation.presentNodeCardinalityProfiles[evidence.identity], nodes: nodes)
    let valueTypes = GeneratedProfileValidation.identifierValueTypeProfiles[evidence.identity] ?? [:]
    let eligible = Set(nodes.flatMap { $0.passed + $0.absent } + present.values.flatMap { $0 } + Array(valueTypes.values))
    let observed = Set(evidence.findings.filter(\.passed).map(\.rule.id) + evidence.notApplicableRuleIDs)
    let rootBounds = Set((GeneratedProfileValidation.identifierRootBoundsProfiles[evidence.identity] ?? [:]).values.flatMap { $0 })
    let observedRootBounds = Set(evidence.findings.map(\.rule.id)).intersection(rootBounds)
    let devicePlans = GeneratedProfileValidation.deviceLiteralProfiles[evidence.identity] ?? [:]
    let deviceIDs = Set(devicePlans.values.flatMap { $0.checks.map(\.id) })
    let deviceInvariants = evidence.invariantFindings.filter(\.passed).map(\.rule.id)
    let deviceTypes = evidence.findings.filter(\.passed).map(\.rule.id)
    let observedDevice = Set(deviceTypes + deviceInvariants).intersection(deviceIDs)
    return eligible.intersection(observed).union(observedRootBounds).union(observedDevice).subtracting(prior)
}
