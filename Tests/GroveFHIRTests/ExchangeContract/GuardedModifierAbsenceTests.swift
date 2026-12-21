//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
import Testing


struct GuardedModifierAbsenceTests {
    private static let bundle = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle", "0.10.0"
    ]
    private static let host = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device", "0.10.0"
    ]
    private static let observation = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate", "0.10.0"
    ]

    private func evaluate(_ raw: String, profile: [String]) throws -> StructuralProfileEvidence {
        let value = try LosslessJSONValue(parsing: Data(raw.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: profile))
    }

    private func accounted(_ evidence: StructuralProfileEvidence) -> Set<Int> {
        Set(evidence.findings.map(\.rule.id) + evidence.invariantFindings.map(\.rule.id) + evidence.notApplicableRuleIDs)
    }

    @Test
    func absentLiteralModifiersProveZeroBoundsAndAbsentOccurrences() throws {
        let evidence = try evaluate(
            #"{"resourceType":"Bundle","entry":[{"fullUrl":"urn:one"},{"fullUrl":"urn:two"}]}"#, profile: Self.bundle
        )
        for id in [16725, 16726] {
            let findings = evidence.findings.filter { $0.rule.id == id }
            #expect(findings.count == 1)
            #expect(findings.first?.passed == true)
            #expect(findings.first?.occurrenceCount == 0)
            #expect(findings.first?.parentIndices.isEmpty == true)
        }
        for id in [16866, 16867] {
            let findings = evidence.findings.filter { $0.rule.id == id }
            #expect(findings.map(\.parentIndices) == [[0], [1]])
            #expect(findings.allSatisfy { $0.passed && $0.occurrenceCount == 0 })
        }
        #expect(Set([16722, 16723, 16727, 16862, 16863, 16864, 16868]).isSubset(of: evidence.notApplicableRuleIDs))
        #expect(evidence.notApplicableRuleIDs.count == Set(evidence.notApplicableRuleIDs).count)
        #expect(!evidence.complete)
        #expect(!GeneratedProfileValidation.nativeAdmissionQualified)
    }

    @Test
    func absentAncestorVersusReachedModifierField() throws {
        let absent = try evaluate(#"{"resourceType":"Device"}"#, profile: Self.host)
        let ids: Set<Int> = [2946, 2947, 2948, 2950, 2951, 2952]
        #expect(ids.isSubset(of: absent.notApplicableRuleIDs))
        #expect(absent.notApplicableRuleIDs.contains(2980))
        #expect(absent.findings.allSatisfy { !ids.contains($0.rule.id) })
        let reached = try evaluate(
            #"{"resourceType":"Device","udiCarrier":[{"deviceIdentifier":"one"},{"deviceIdentifier":"two"}]}"#,
            profile: Self.host
        )
        for id in [2950, 2951] {
            let findings = reached.findings.filter { $0.rule.id == id }
            #expect(findings.map(\.parentIndices) == [[0], [1]])
            #expect(findings.allSatisfy { $0.passed && $0.occurrenceCount == 0 })
        }
        #expect(Set([2946, 2947, 2948, 2952]).isSubset(of: reached.notApplicableRuleIDs))
        #expect(Set([2950, 2951]).isDisjoint(with: reached.notApplicableRuleIDs))
    }

    @Test(arguments: [
        #""udiCarrier":null"#,
        #""udiCarrier":[]"#,
        #""udiCarrier":[{}]"#,
        #""udiCarrier":[null]"#,
        #""udiCarrier":{"deviceIdentifier":"x"}"#,
        #""_udiCarrier":[{"id":"unknown"}]"#
    ])
    func malformedAncestorSuppliesNoGuardedAbsence(field: String) throws {
        let evidence = try evaluate("{\"resourceType\":\"Device\",\(field)}", profile: Self.host)
        #expect(Set([2946, 2947, 2948, 2950, 2951, 2952]).isDisjoint(with: accounted(evidence)))
    }

    @Test(arguments: [
        #""implicitRules":"https://example.test/rules""#,
        #""implicitRules":null"#,
        #""_implicitRules":{"id":"companion"}"#,
        #""modifierExtension":[{"url":"https://example.test/modifier"}]"#,
        #""modifierExtension":[],"id":"x""#,
        #""modifierExtension":null"#,
        #""_modifierExtension":{"id":"unknown"}"#
    ])
    func rootModifierTreatmentRemainsUnchanged(field: String) throws {
        let value = try LosslessJSONValue(parsing: Data("{\"resourceType\":\"Device\",\(field)}".utf8))
        #expect(StructuralRuleEvaluator.evaluate(value, profileIdentity: Self.host) == nil)
    }

    @Test(arguments: [
        #"{"deviceIdentifier":"two","modifierExtension":[{"url":"https://example.test/modifier"}]}"#,
        #"{"deviceIdentifier":"two","modifierExtension":null}"#,
        #"{"deviceIdentifier":"two","_modifierExtension":{"id":"unknown"}}"#,
        #"{"deviceIdentifier":"two","implicitRules":"https://example.test/rules"}"#
    ])
    func uncertainNestedContextSuppressesAllNewWitnesses(carrier: String) throws {
        let first = #"{"deviceIdentifier":"one"}"#
        for group in [[first, carrier], [carrier, first]] {
            let raw = #"{"resourceType":"Device","udiCarrier":["# + group.joined(separator: ",") + "]}"
            let evidence = try evaluate(raw, profile: Self.host)
            let guarded: Set<Int> = [2779, 2780, 2782, 2783, 2808, 2810, 2811, 2946, 2947, 2948, 2950, 2951, 2952]
            #expect(guarded.isDisjoint(with: accounted(evidence)))
        }
    }

    @Test
    func unrelatedTrueModifierAndBudgetNeverAcquireAbsenceCredit() throws {
        let device = try evaluate(#"{"resourceType":"Device","status":"active"}"#, profile: Self.host)
        #expect(!accounted(device).contains(2986))
        #expect(!accounted(device).contains(16120))
        let observation = try evaluate(#"{"resourceType":"Observation","status":"final","valueQuantity":{"value":70}}"#, profile: Self.observation)
        #expect(!accounted(observation).contains(961))
        #expect(!accounted(observation).contains(1149))
        let filler = Array(repeating: #"{"deviceIdentifier":"x"}"#, count: 4097).joined(separator: ",")
        let exhausted = try evaluate("{\"resourceType\":\"Device\",\"udiCarrier\":[\(filler)]}", profile: Self.host)
        #expect(Set([2779, 2780, 2782, 2783, 2808, 2810, 2811, 2948, 2950, 2951]).isDisjoint(with: accounted(exhausted)))
        #expect(!exhausted.complete)
    }
}
