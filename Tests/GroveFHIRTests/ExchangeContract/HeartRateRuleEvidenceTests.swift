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

struct HeartRateRuleEvidenceTests {
    private let facts = GeneratedProfileValidation.heartRate
    private func validate(_ text: String) -> (result: ProfileValidationResult, evidence: HeartRateRuleEvidence?) {
        WearableProfileValidator.validateWithHeartRateRuleEvidence(observationJSON: Data(text.utf8), requiredCodeSets: [:])
    }

    private func findings(_ evidence: HeartRateRuleEvidence, profile: String) throws -> [HeartRateRuleEvidence.Check: HeartRateRuleEvidence.Finding] {
        try #require(evidence.profiles.first { $0.identity[1] == profile }).findings
    }

    @Test
    func ordinaryClaimsHaveOnlyApplicableMappedEvidence() throws {
        for (text, adapter) in [
            (WearableProfileValidatorTests.mobile, nil),
            (WearableProfileValidatorTests.healthKit, facts.healthKitProfile),
            (WearableProfileValidatorTests.withings, facts.withingsProfile)
        ] {
            let result = validate(text)
            let evidence = try #require(result.evidence)
            let expected = [facts.mobileProfile] + facts.imposedProfiles + facts.inheritedProfiles + [adapter].compactMap { $0 }
            #expect(Set(evidence.profiles.map { $0.identity[1] }) == Set(expected))
            #expect(evidence.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
            for profile in evidence.profiles {
                let mapping = try #require(GeneratedProfileValidation.heartRateRuleMappings.first { $0.identity == profile.identity })
                #expect(profile.findings.mapValues(\.rule) == mapping.rules)
                #expect(profile.findings.values.allSatisfy { $0.passed })
                #expect(profile.outcome == .indeterminate)
                #expect(!profile.complete)
            }
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func exactWireBytesAndOptIn() throws {
        let text = WearableProfileValidatorTests.mobile
        let original = try #require(validate(text).evidence)
        let differentlySpaced = try #require(validate(text + "\n").evidence)
        #expect(original.observationSHA256 == Data(SHA256.hash(data: Data(text.utf8))))
        #expect(differentlySpaced.observationSHA256 == Data(SHA256.hash(data: Data((text + "\n").utf8))))
        #expect(original.observationSHA256 != differentlySpaced.observationSHA256)
        #expect(original.profiles == differentlySpaced.profiles)
        #expect(WearableProfileValidator.validate(observationJSON: Data(text.utf8)) == validate(text).result)
        #expect(validate(text.replacingOccurrences(of: "grove-mobile-heart-rate", with: "grove-mobile-body-weight")).evidence == nil)
        let missingStatus = validate(text.replacingOccurrences(of: #""status": "final","#, with: ""))
        #expect(missingStatus.result.outcome == .invalid)
        #expect(missingStatus.evidence == nil)
        let unknownStatus = validate(text.replacingOccurrences(of: #""status": "final""#, with: #""status": "unrecognized""#))
        #expect(unknownStatus.result.outcome == .invalid)
        #expect(unknownStatus.evidence == nil)
    }

    @Test
    func countsEachSliceOccurrenceAndDoesNotInferAbsentFixedFields() throws {
        let text = WearableProfileValidatorTests.mobile
        let repeated = text.replacingOccurrences(
            of: #"{"system": "http://loinc.org", "code": "8867-4"}"#,
            with: #"{"system": "http://loinc.org", "code": "8867-4"}, {"system": "http://loinc.org", "code": "8867-4"}"#
        )
        let duplicate = try #require(validate(repeated).evidence)
        let imposed = try #require(facts.imposedProfiles.first)
        let duplicateRules = try findings(duplicate, profile: imposed)
        #expect(duplicateRules[.sliceMinimum]?.passed == true)
        #expect(duplicateRules[.sliceMaximum]?.passed == false)
        #expect(duplicateRules[.sliceCode]?.passed == true)
        #expect(duplicateRules[.sliceSystem]?.matchingSourceIndices == [0, 1])
        #expect(duplicateRules[.sliceCode]?.matchingSourceIndices == [0, 1])
        #expect(try findings(duplicate, profile: facts.mobileProfile)[.primaryPattern]?.passed == true)

        let absent = try #require(validate(text.replacingOccurrences(of: "8867-4", with: "1234-5")).evidence)
        let absentRules = try findings(absent, profile: imposed)
        #expect(absentRules[.sliceMinimum]?.passed == false)
        #expect(absentRules[.sliceMaximum]?.passed == true)
        #expect(absentRules[.sliceMinimum]?.matchingSourceIndices.isEmpty == true)
        #expect(absentRules[.sliceCode] == nil)
        #expect(absentRules[.sliceSystem] == nil)
        #expect(try findings(absent, profile: facts.mobileProfile)[.primaryPattern]?.passed == false)
    }

    @Test
    func codingEvidenceUsesExactSourceIndicesAndDefersAmbiguousOccurrences() throws {
        let text = WearableProfileValidatorTests.mobile
        let original = #"{"system": "http://loinc.org", "code": "8867-4"}"#
        let other = #"{"system": "http://loinc.org", "code": "1234-5"}"#
        let mixed = text.replacingOccurrences(of: original, with: other + ", " + original)
        let evidence = try #require(validate(mixed).evidence)
        let imposed = try #require(facts.imposedProfiles.first)
        let rules = try findings(evidence, profile: imposed)
        #expect(rules[.sliceMaximum]?.passed == true)
        #expect(rules[.sliceSystem]?.matchingSourceIndices == [1])
        #expect(rules[.sliceCode]?.matchingSourceIndices == [1])
        for unsupported in [
            #"{"system":"http://loinc.org"}"#,
            #"{"system":"http://loinc.org","code":"1234-5","_code":{"extension":[{"url":"https://example.org/extension","valueString":"x"}]}}"#
        ] {
            let candidate = text.replacingOccurrences(of: original, with: original + ", " + unsupported)
            let unresolved = try #require(validate(candidate).evidence)
            let outcomes = try findings(unresolved, profile: imposed)
            #expect(outcomes[.sliceMinimum] == nil)
            #expect(outcomes[.sliceMaximum] == nil)
            #expect(outcomes[.sliceCode] == nil)
            #expect(outcomes[.sliceSystem] == nil)
        }
    }

    @Test
    func optionalResultAndRequiredResultAreSeparateRules() throws {
        let text = WearableProfileValidatorTests.mobile
        let quantity = #",\n  "valueQuantity": {"value": 72, "unit": "beats/minute", "system": "http://unitsofmeasure.org", "code": "/min"}"#
        let absent = text.replacingOccurrences(of: quantity.replacingOccurrences(of: #"\n"#, with: "\n"), with: "")
        #expect(absent != text)
        let checked = validate(absent)
        let ordinary = WearableProfileValidator.validate(observationJSON: Data(absent.utf8))
        #expect(ordinary == checked.result)
        #expect(!ordinary.diagnostics.contains { $0.code == "vs-2" })
        let evidence = try #require(checked.evidence)
        let mobile = try findings(evidence, profile: facts.mobileProfile)
        #expect(mobile[.obs6]?.passed == true)
        #expect(mobile[.mobileResult]?.passed == false)
        let imposed = try #require(facts.imposedProfiles.first)
        #expect(try findings(evidence, profile: imposed)[.vs2]?.passed == false)

        let reason = #""dataAbsentReason": {"coding": [{"system": "http://terminology.hl7.org/CodeSystem/data-absent-reason", "code": "unknown"}]},"#
        let reasonOnly = absent.replacingOccurrences(of: #""status": "final","#, with: reason + #""status": "final","#)
        let reasonEvidence = try #require(validate(reasonOnly).evidence)
        let reasonRules = try findings(reasonEvidence, profile: facts.mobileProfile)
        #expect(reasonRules[.obs6]?.passed == true)
        #expect(reasonRules[.mobileResult]?.passed == true)
        #expect(try findings(reasonEvidence, profile: imposed)[.vs2]?.passed == true)

        let both = text.replacingOccurrences(of: #""status": "final","#, with: reason + #""status": "final","#)
        let bothEvidence = try #require(validate(both).evidence)
        #expect(try findings(bothEvidence, profile: facts.mobileProfile)[.obs6]?.passed == false)
    }

    @Test
    func unsupportedOccurrenceShapeDoesNotClaimExecution() throws {
        let text = WearableProfileValidatorTests.mobile.replacingOccurrences(
            of: #""status": "final","#,
            with: #""status": "final", "component": [{"code":{"text":"other"}},{"code":{"text":"another"}}],"#
        )
        let evidence = try #require(validate(text).evidence)
        let mobile = try findings(evidence, profile: facts.mobileProfile)
        #expect(mobile[.mobileResult] == nil)
        #expect(mobile[.obs6] == nil)
        let imposed = try #require(facts.imposedProfiles.first)
        #expect(try findings(evidence, profile: imposed)[.vs2] == nil)
    }
}
