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

struct StaticMobileInvariantEvaluatorTests {
    private typealias Generated = GeneratedStaticMobileObservationInvariants

    private enum Expected {
        case passed, failed, unresolved
    }

    private func check(
        _ json: String, field: String, expected: Expected, budget: Int = 4_096, profile: [String] = Generated.profile
    ) throws {
        let written = try LosslessJSONValue(parsing: Data(json.utf8))
        let root = try #require(written.object)
        let rule = try #require(Generated.rules.first { $0.field == field })
        var remaining = budget
        let evidence = StaticMobileInvariantEvaluator.evaluate(
            root, profileIdentity: profile, remaining: &remaining
        )
        let findings = evidence.findings.filter { $0.rule.id == rule.id }
        if expected != .unresolved {
            #expect(findings.count == 1)
            #expect(findings.first?.passed == (expected == .passed))
            #expect(findings.first?.occurrenceIndices.isEmpty == true)
            #expect(!evidence.unresolved.contains(rule.id))
        } else {
            #expect(findings.isEmpty)
            #expect(evidence.unresolved.contains(rule.id) == (profile == Generated.profile))
        }
    }

    @Test
    func presentAndAbsentConcepts() throws {
        try check(#"{"resourceType":"Observation","code":{"coding":[{"system":"http://loinc.org"}]}}"#, field: "code", expected: .passed)
        try check(#"{"resourceType":"Observation","code":{"text":"uncoded"}}"#, field: "code", expected: .failed)
        try check(#"{"resourceType":"Observation"}"#, field: "bodySite", expected: .passed)
        try check(#"{"resourceType":"Observation","bodySite":{"text":"arm"}}"#, field: "bodySite", expected: .failed)
        try check(
            #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"http://snomed.info/sct"}]}}"#,
            field: "bodySite",
            expected: .passed
        )
        try check(
            #"{"resourceType":"Observation","method":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/source"}]}}"#,
            field: "method",
            expected: .passed
        )
        try check(
            #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"http://snomed.info/sct","_system":{"id":"system"}}]}}"#,
            field: "bodySite",
            expected: .passed
        )
        try check(
            #"{"resourceType":"Observation","code":{"coding":[{"system":"urn:iso:std:iso:11073:10101"}]}}"#,
            field: "code",
            expected: .passed
        )
    }

    @Test
    func everyCodingAndExactSystemTextMatter() throws {
        try check(
            #"{"resourceType":"Observation","code":{"coding":[{"system":"http://loinc.org"},{"system":"http://example.org/code"}]}}"#,
            field: "code",
            expected: .failed
        )
        try check(
            #"{"resourceType":"Observation","method":{"coding":[{"system":"http://SNOMED.info/sct"}]}}"#,
            field: "method",
            expected: .failed
        )
        try check(
            #"{"resourceType":"Observation","method":{"coding":[{"code":"unknown"}]}}"#, field: "method", expected: .failed
        )
    }

    @Test(arguments: [
        #"{"resourceType":"Observation","bodySite":{"coding":[]}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[null]}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[{"system":["http://snomed.info/sct"]}]}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[{"_system":{"id":"missing"}}]}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"urn:example:site"}]}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"http://snomed.info/sct","modifierExtension":[{}]}]}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"http://snomed.info/sct","_implicitRules":{"id":"x"}}]}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"http://snomed.info/sct"}],"_modifierExtension":{}}}"#,
        #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"https://é.example"}]}}"#
    ]) func uncertainProjectionDefers(_ json: String) throws {
        try check(json, field: "bodySite", expected: .unresolved)
    }

    @Test(arguments: ["modifierExtension", "_modifierExtension", "implicitRules", "_implicitRules"])
    func nestedPrimitiveModifierContextDefers(_ field: String) throws {
        let json = #"""
            {"resourceType":"Observation","bodySite":{"coding":[{
                "system":"http://snomed.info/sct","_system":{"extension":[{"\#(field)":null}]}
            }]}}
            """#
        try check(json, field: "bodySite", expected: .unresolved)
    }

    @Test
    func profileAndOccurrenceBudgetAreEnforced() throws {
        try check(
            #"{"resourceType":"Observation","bodySite":{"coding":[{"system":"http://snomed.info/sct"}]}}"#,
            field: "bodySite",
            expected: .unresolved,
            budget: 0
        )
        try check(#"{"resourceType":"Observation"}"#, field: "bodySite", expected: .unresolved, profile: ["unselected"])
        try check(#"{"resourceType":"Observation","modifierExtension":[{}]}"#, field: "bodySite", expected: .unresolved)
        try check(#"{"resourceType":"Observation","_implicitRules":{"id":"x"}}"#, field: "bodySite", expected: .unresolved)
    }

    @Test
    func structuralEvidenceReportsEachPlanOnce() throws {
        let json = #"{"resourceType":"Observation","code":{"coding":[{"system":"http://loinc.org"}]}}"#
        let value = try LosslessJSONValue(parsing: Data(json.utf8))
        let evidence = try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: Generated.profile))
        for rule in Generated.rules {
            let findings = evidence.invariantFindings.filter { $0.rule.id == rule.id }
            #expect(findings.count == 1)
            #expect(findings.first?.passed == true)
            #expect(!evidence.unresolvedRuleIDs.contains(rule.id))
            #expect(!evidence.notApplicableRuleIDs.contains(rule.id))
        }
    }
}
