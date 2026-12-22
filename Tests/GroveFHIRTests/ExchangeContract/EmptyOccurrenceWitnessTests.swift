//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
import Testing

struct EmptyOccurrenceWitnessTests {
    private func evaluate(_ body: String, profile: String) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(
            LosslessJSONValue(parsing: Data(body.utf8)),
            profileIdentity: [
                "org.grovealliance.fhir.mobile#0.10.0",
                "https://grovealliance.org/fhir/mobile/StructureDefinition/" + profile,
                "0.10.0"
            ]
        ))
    }

    @Test
    func populatedDeviceBoundsReuseExactEmptyRuleIdentities() throws {
        let ids: Set<Int> = [2933, 2934]
        let missing = try evaluate(#"{"resourceType":"Device"}"#, profile: "grove-host-device")
        let populated = try evaluate(
            #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one"},{"deviceIdentifier":"two"}]}"#,
            profile: "grove-host-device"
        )
        let bounds = populated.findings.filter { ids.contains($0.rule.id) }
        #expect(Set(bounds.map(\.rule.id)) == ids)
        #expect(bounds.map(\.rule) == missing.findings.filter { ids.contains($0.rule.id) }.map(\.rule))
        #expect(bounds.allSatisfy { $0.passed && $0.occurrenceCount == 2 && $0.parentIndices.isEmpty })
        #expect(ids.isDisjoint(with: populated.notApplicableRuleIDs + populated.unresolvedRuleIDs))
        #expect(populated.notApplicableRuleIDs.contains(2939))
        #expect(populated.unmappedRuleCount > 0)
    }

    @Test(arguments: [
        #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one"},null]}"#,
        #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one"},{}]}"#,
        #"{"resourceType":"Device","udiCarrier":{"deviceIdentifier":"one"}}"#,
        #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one"}],"_udiCarrier":{}}"#,
        #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one","modifierExtension":null}]}"#
    ])
    func ambiguousDeviceCollectionsSupplyNoBounds(_ body: String) throws {
        let evidence = try evaluate(body, profile: "grove-host-device")
        #expect(!evidence.findings.contains { [2933, 2934].contains($0.rule.id) })
        #expect(Set([2933, 2934]).isDisjoint(with: evidence.notApplicableRuleIDs))
    }

    @Test
    func populatedCountsRequireEveryParentAndPreservePhysicalIndices() throws {
        let identity = [
            "org.grovealliance.fhir.questionnaire#0.10.0",
            "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire", "0.10.0"
        ]
        let prefix = #"{"resourceType":"Questionnaire","item":[{"code":[{"code":"a"}]},"#
        let full = prefix + #"{"code":[{"code":"b"},{"code":"c"}]}]}"#
        let mixed = prefix + #"{"linkId":"second"}]}"#
        let fullEvidence = try #require(StructuralRuleEvaluator.evaluate(
            LosslessJSONValue(parsing: Data(full.utf8)), profileIdentity: identity
        ))
        let mixedEvidence = try #require(StructuralRuleEvaluator.evaluate(
            LosslessJSONValue(parsing: Data(mixed.utf8)), profileIdentity: identity
        ))
        for id in [19911, 19912] {
            let findings = fullEvidence.findings.filter { $0.rule.id == id }
            #expect(findings.map(\.parentIndices) == [[0], [1]])
            #expect(findings.map(\.occurrenceCount) == [1, 2])
            #expect(findings.allSatisfy { $0.passed })
            #expect(!mixedEvidence.findings.contains { $0.rule.id == id })
            #expect(!mixedEvidence.notApplicableRuleIDs.contains(id))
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
            var walker = StructuralRuleEvaluator.EmptyWalker(root: ["udiCarrier": .array(carriers)], remaining: 20)
            var counts: [Int] = []
            let result = walker.resolve(step, parent: 0) { counts = $0.map(\.count) }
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
        let written = try LosslessJSONValue(parsing: Data(
            #"{"udiCarrier":[{"deviceIdentifier":"one"}]}"#.utf8
        ))
        let root = try #require(written.object)
        var remaining = StructuralRuleEvaluator.occurrenceBudget
        let evidence = StructuralRuleEvaluator.conditionalEvidence(
            root: root,
            identity: identity,
            canonicalProfile: profile.canonicalIdentity,
            priorIDs: [2933],
            remaining: &remaining
        )
        #expect(!evidence.findings.contains { $0.rule.id == 2933 })
        #expect(evidence.findings.filter { $0.rule.id == 2934 }.map(\.occurrenceCount) == [1])
        #expect(evidence.notApplicable.contains(2939))
        #expect(Set(evidence.findings.map(\.rule.id)).union(evidence.notApplicable).count == evidence.mappedCount)
    }

    @Test
    func reachedBoundsPreserveRepeatedParentIndices() throws {
        let evidence = try evaluate(
            #"{"resourceType":"Bundle","entry":[{"fullUrl":"urn:one"},{"fullUrl":"urn:two"}]}"#,
            profile: "grove-mobile-exchange-bundle"
        )
        for id in [16866, 16867, 16923] {
            let findings = evidence.findings.filter { $0.rule.id == id }
            #expect(findings.map(\.parentIndices) == [[0], [1]])
            #expect(findings.allSatisfy { $0.passed && $0.occurrenceCount == 0 })
        }
        #expect(Set([16864, 16868, 16924]).isSubset(of: evidence.notApplicableRuleIDs))
        let accounted = Set(
            evidence.findings.map(\.rule.id) + evidence.invariantFindings.map(\.rule.id)
                + evidence.unresolvedRuleIDs + evidence.notApplicableRuleIDs
        )
        #expect(evidence.notApplicableRuleIDs.count == Set(evidence.notApplicableRuleIDs).count)
        #expect(accounted.count + evidence.unmappedRuleCount == evidence.effectiveRuleCount)
        #expect(!GeneratedProfileValidation.nativeAdmissionQualified)
    }

    @Test(arguments: [
        #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one","id":"present"},{"deviceIdentifier":"two"}]}"#,
        #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one","id":null}]}"#,
        #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one","_id":{"id":"companion"}}]}"#,
        #"{"resourceType":"Device","udiCarrier":[{}]}"#,
        #"{"resourceType":"Device","udiCarrier":[]}"#
    ])
    func uncertainOrMixedParentDoesNotProveAttributeAbsence(_ body: String) throws {
        let evidence = try evaluate(body, profile: "grove-host-device")
        #expect(!evidence.notApplicableRuleIDs.contains(2939))
    }

    @Test
    func exactAttributeAbsenceAndUnknownModifierContext() throws {
        let missing = try evaluate(#"{"resourceType":"Device"}"#, profile: "grove-host-device")
        #expect(missing.notApplicableRuleIDs.contains(2939))
        #expect(missing.notApplicableRuleIDs.contains(2950))
        #expect(!missing.notApplicableRuleIDs.contains(2773))
        let reached = try evaluate(
            #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one"}]}"#, profile: "grove-host-device"
        )
        #expect(reached.notApplicableRuleIDs.contains(2939))
        let modifier = try evaluate(
            #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one","_modifierExtension":null}]}"#,
            profile: "grove-host-device"
        )
        #expect(Set([2939, 2948, 2950, 2951]).isDisjoint(with: modifier.notApplicableRuleIDs))
        #expect(!modifier.findings.contains { [2782, 2783, 2950, 2951].contains($0.rule.id) })
    }

    @Test
    func absentExtensionSliceCanDischargeRequiredURLType() throws {
        let missing = try evaluate(#"{"resourceType":"Observation"}"#, profile: "grove-mobile-heart-rate")
        #expect(missing.notApplicableRuleIDs.contains(715))
        for extensionBody in [#"{"id":"no-url"}"#, #"{"_url":{"id":"companion"}}"#] {
            let uncertain = try evaluate(
                "{\"resourceType\":\"Observation\",\"extension\":[" + extensionBody + "]}",
                profile: "grove-mobile-heart-rate"
            )
            #expect(!uncertain.notApplicableRuleIDs.contains(715))
        }
    }

    @Test
    func cancelledAndOversizedInputsSupplyNoConditionalEvidence() async throws {
        let task = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            return try evaluate(#"{"resourceType":"Device"}"#, profile: "grove-host-device")
        }
        task.cancel()
        let cancelled = try await task.value
        #expect(!cancelled.notApplicableRuleIDs.contains(2939))
        let overBudget = Array(repeating: #"{"deviceIdentifier":"one"}"#, count: 4097).joined(separator: ",")
        let oversized = try evaluate(
            "{\"resourceType\":\"Device\",\"udiCarrier\":[" + overBudget + "]}", profile: "grove-host-device"
        )
        #expect(!oversized.notApplicableRuleIDs.contains(2939))
    }
}
