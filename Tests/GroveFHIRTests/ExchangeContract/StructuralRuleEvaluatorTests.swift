//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing

@testable import GroveFHIRContract

struct StructuralRuleEvaluatorTests {
    private let questionnaire = [
        "org.grovealliance.fhir.questionnaire#0.10.0",
        "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire",
        "0.10.0"
    ]

    private func evaluate(_ json: String, profile: [String]) throws -> StructuralProfileEvidence {
        let written = try LosslessJSONValue(parsing: Data(json.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: profile))
    }

    private func identity(
        _ field: String, predicate: StructuralRuleEvaluator.Predicate, profile: [String]
    ) throws -> Int {
        let definition = try #require(GeneratedProfileValidation.structuralProfiles[profile])
        let fields = definition.fields.map { GeneratedProfileValidation.structuralFields[$0] }
        let selected = try #require(fields.first { $0.name == field })
        return try #require(selected.checks.first { $0.predicate == predicate }).id
    }

    @Test
    func repeatedPrimitiveCardinalityAndFixedCodeUseEveryOccurrence() throws {
        let min = try identity("subjectType", predicate: .minimum(1), profile: questionnaire)
        let max = try identity("subjectType", predicate: .maximum(1), profile: questionnaire)
        let fixed = try identity("subjectType", predicate: .literalCode("Patient"), profile: questionnaire)
        let valid = try evaluate(#"{"resourceType":"Questionnaire","subjectType":["Patient"]}"#, profile: questionnaire)
        let validRules = Dictionary(uniqueKeysWithValues: valid.findings.map { ($0.rule.id, $0) })
        #expect(validRules[min]?.passed == true)
        #expect(validRules[max]?.passed == true)
        #expect(validRules[fixed]?.passed == true)
        #expect(validRules[fixed]?.occurrenceCount == 1)

        let mixed = try evaluate(#"{"resourceType":"Questionnaire","subjectType":["Patient","Group"]}"#, profile: questionnaire)
        let mixedRules = Dictionary(uniqueKeysWithValues: mixed.findings.map { ($0.rule.id, $0) })
        #expect(mixedRules[min]?.passed == true)
        #expect(mixedRules[max]?.passed == false)
        #expect(mixedRules[fixed]?.passed == false)
        #expect(mixedRules[fixed]?.occurrenceCount == 2)
        #expect(mixedRules[fixed]?.failedOccurrenceIndices == [1])

        let duplicate = try evaluate(#"{"resourceType":"Questionnaire","subjectType":["Patient","Patient"]}"#, profile: questionnaire)
        let duplicateRules = Dictionary(uniqueKeysWithValues: duplicate.findings.map { ($0.rule.id, $0) })
        #expect(duplicateRules[max]?.passed == false)
        #expect(duplicateRules[fixed]?.passed == true)
        #expect(duplicateRules[fixed]?.occurrenceCount == 2)
        #expect(!duplicate.complete)
    }

    @Test
    func missingAndUncertainWireShapesAreDifferent() throws {
        let min = try identity("subjectType", predicate: .minimum(1), profile: questionnaire)
        let max = try identity("subjectType", predicate: .maximum(1), profile: questionnaire)
        let fixed = try identity("subjectType", predicate: .literalCode("Patient"), profile: questionnaire)
        let missing = try evaluate(#"{"resourceType":"Questionnaire"}"#, profile: questionnaire)
        #expect(missing.findings.first { $0.rule.id == min }?.passed == false)
        #expect(missing.findings.first { $0.rule.id == min }?.occurrenceCount == 0)
        #expect(missing.findings.first { $0.rule.id == max }?.passed == true)
        #expect(missing.unresolvedRuleIDs.contains(fixed))
        for json in [
            #"{"resourceType":"Questionnaire","subjectType":"Patient"}"#,
            #"{"resourceType":"Questionnaire","subjectType":[]}"#,
            #"{"resourceType":"Questionnaire","subjectType":["Patient",null]}"#,
            #"{"resourceType":"Questionnaire","subjectType":["Patient"],"_subjectType":[{"id":"extra"}]}"#
        ] {
            let result = try evaluate(json, profile: questionnaire)
            #expect(Set([min, max, fixed]).isSubset(of: Set(result.unresolvedRuleIDs)))
            #expect(!result.findings.contains { [min, max, fixed].contains($0.rule.id) })
        }
    }

    @Test
    func booleanPredicatesAndBudgetDeferUnprovedOccurrences() throws {
        let boolean = try identity("experimental", predicate: .booleanType, profile: questionnaire)
        let positive = try evaluate(#"{"resourceType":"Questionnaire","experimental":true}"#, profile: questionnaire)
        #expect(positive.findings.first { $0.rule.id == boolean }?.passed == true)
        let negative = try evaluate(#"{"resourceType":"Questionnaire","experimental":"true"}"#, profile: questionnaire)
        #expect(negative.findings.first { $0.rule.id == boolean }?.passed == false)
        #expect(negative.findings.first { $0.rule.id == boolean }?.failedOccurrenceIndices == [0])
        let absent = try evaluate(#"{"resourceType":"Questionnaire"}"#, profile: questionnaire)
        #expect(absent.unresolvedRuleIDs.contains(boolean))
        let values = Array(repeating: #""Patient""#, count: 4097).joined(separator: ",")
        let oversized = try evaluate("{\"resourceType\":\"Questionnaire\",\"subjectType\":[\(values)]}", profile: questionnaire)
        let fixed = try identity("subjectType", predicate: .literalCode("Patient"), profile: questionnaire)
        #expect(oversized.unresolvedRuleIDs.contains(fixed))
    }

    @Test
    func directProfilePatternAndUnsupportedResourceShape() throws {
        let bundle = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle",
            "0.10.0"
        ]
        let pattern = try identity("type", predicate: .literalCode("collection"), profile: bundle)
        let valid = try evaluate(#"{"resourceType":"Bundle","type":"collection"}"#, profile: bundle)
        #expect(valid.findings.first { $0.rule.id == pattern }?.passed == true)
        let wrong = try evaluate(#"{"resourceType":"Bundle","type":"transaction"}"#, profile: bundle)
        #expect(wrong.findings.first { $0.rule.id == pattern }?.passed == false)
        #expect(wrong.findings.first { $0.rule.id == pattern }?.failedOccurrenceIndices == [0])
        for text in [
            #"{"resourceType":"Bundle","type":"collection","modifierExtension":[{"url":"https://example.org/modifier"}]}"#,
            #"{"resourceType":"Bundle","type":"collection","implicitRules":"https://example.org/rules"}"#
        ] {
            let resource = try LosslessJSONValue(parsing: Data(text.utf8))
            #expect(StructuralRuleEvaluator.evaluate(resource, profileIdentity: bundle) == nil)
        }
    }

    @Test
    func evidenceLeavesWrittenTemporalAndTimezoneDiagnosticsIntact() {
        let text = WearableProfileValidatorTests.mobile
        let invalidPeriod = text.replacingOccurrences(
            of: #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#,
            with: #""effectivePeriod":{"start":"2026-08-19T10:30:00.251-07:00","end":"2026-08-19T24:00:00Z"}"#
        )
        let metadata = #"{"extension":[{"url":"http://hl7.org/fhir/StructureDefinition/timezone","valueCode":"America/Los_Angeles"}]}"#
        let wrongZone = text.replacingOccurrences(of: #""status": "final","#, with: #""_effectiveDateTime":\#(metadata), "status": "final","#)
            .replacingOccurrences(of: "251-07:00", with: "251-06:00")
        for (input, expected) in [(invalidPeriod, "profile.period-precision"), (wrongZone, "profile.timezone-offset")] {
            let original = Data(input.utf8)
            let ordinary = WearableProfileValidator.validate(observationJSON: original)
            let structural = WearableProfileValidator.validateWithStructuralRuleEvidence(observationJSON: original, requiredCodeSets: [:])
            let typed = WearableProfileValidator.validateWithHeartRateRuleEvidence(observationJSON: original, requiredCodeSets: [:])
            #expect(ordinary.outcome == .invalid)
            #expect(ordinary.diagnostics.contains { $0.code == expected })
            #expect(structural.result == ordinary)
            #expect(typed.result == ordinary)
            #expect(structural.evidence?.observationSHA256 == Data(SHA256.hash(data: original)))
        }
    }

    @Test
    func exactProfileAndExistingWearableEntryPoint() throws {
        let text = WearableProfileValidatorTests.healthKit
        let original = Data(text.utf8)
        let general = WearableProfileValidator.validateWithStructuralRuleEvidence(observationJSON: original, requiredCodeSets: [:])
        let specialized = WearableProfileValidator.validateWithHeartRateRuleEvidence(observationJSON: original, requiredCodeSets: [:])
        #expect(general.result == specialized.result)
        #expect(general.result == WearableProfileValidator.validate(observationJSON: original))
        let structural = try #require(general.evidence)
        let typed = try #require(specialized.evidence)
        #expect(structural.observationSHA256 == Data(SHA256.hash(data: original)))
        #expect(Set(structural.profiles.map(\.identity)) == Set(typed.profiles.map(\.identity)))
        for profile in structural.profiles {
            let typedProfile = try #require(typed.profiles.first { $0.identity == profile.identity })
            let status = try #require(typedProfile.findings[.statusMinimum])
            let derived = try #require(profile.findings.first { $0.rule.id == status.rule.id })
            #expect(derived.rule == status.rule)
            #expect(derived.passed == status.passed)
            #expect(!profile.complete)
        }
        let missingText = text.replacingOccurrences(of: #""status": "final","#, with: "")
        let missing = WearableProfileValidator.validateWithStructuralRuleEvidence(
            observationJSON: Data(missingText.utf8), requiredCodeSets: [:]
        )
        #expect(missing.result.outcome == .invalid)
        let missingEvidence = try #require(missing.evidence)
        let first = try #require(missingEvidence.profiles.first)
        let status = try identity("status", predicate: .minimum(1), profile: first.identity)
        #expect(first.findings.first { $0.rule.id == status }?.passed == false)

        let resource = try LosslessJSONValue(parsing: original)
        #expect(StructuralRuleEvaluator.evaluate(resource, profileIdentity: questionnaire) == nil)
        #expect(StructuralRuleEvaluator.evaluate(resource, profileIdentity: ["unknown", questionnaire[1], "0.10.0"]) == nil)
        let metaCompanion = text.replacingOccurrences(of: #""meta": {"profile":"#, with: #""meta": {"_profile":[{"id":"extra"}],"profile":"#)
        #expect(metaCompanion != text)
        #expect(WearableProfileValidator.validateWithStructuralRuleEvidence(
            observationJSON: Data(metaCompanion.utf8), requiredCodeSets: [:]
        ).evidence == nil)
        #expect(!WearableProfileValidator.admissionQualified)
    }
}
