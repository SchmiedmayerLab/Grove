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

struct InheritedInvariantEvaluatorTests {
    private let questionnaire = [
        "org.grovealliance.fhir.questionnaire#0.10.0",
        "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire",
        "0.10.0"
    ]
    private let heartRate = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]

    private func evaluate(_ json: String, profile: [String]) throws -> StructuralProfileEvidence {
        let received = try LosslessJSONValue(parsing: Data(json.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(received, profileIdentity: profile))
    }

    private func rule(
        _ path: [String], predicate: InheritedInvariantEvaluator.Predicate, profile: [String], sliceURL: String? = nil
    ) throws -> Int {
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[profile])
        let fields = definition.fields.map { GeneratedProfileValidation.inheritedInvariantFields[$0] }
        let members = GeneratedProfileValidation.inheritedInvariantMembers
        let field = try #require(fields.first {
            $0.sliceURL == sliceURL && ($0.parents + [$0.target]).map { members[$0].logical } == path
        })
        return try #require(field.checks.first { $0.predicate == predicate }).id
    }

    @Test
    func primitivePairOccurrencesDistinguishValueIDAndExtension() throws {
        let id = try rule(["subjectType"], predicate: .element, profile: questionnaire)
        let result = try evaluate(
            #"""
            {"resourceType":"Questionnaire","subjectType":["Patient",null,null],
             "_subjectType":[null,{"id":"only"},{"extension":[{"url":"https://example.org/extension","valueCode":"yes"}]}]}
            """#,
            profile: questionnaire
        )
        let findings = result.invariantFindings.filter { $0.rule.id == id }
        #expect(findings.map(\.occurrenceIndices) == [[0], [1], [2]])
        #expect(findings.map(\.passed) == [true, false, true])
        #expect(Set(findings.map(\.rule.fingerprint)).count == 1)

        let nested = try rule(["subjectType", "extension"], predicate: .extensionXOR, profile: questionnaire)
        let extensionFindings = result.invariantFindings.filter { $0.rule.id == nested }
        #expect(extensionFindings.map(\.occurrenceIndices) == [[2, 0]])
        #expect(extensionFindings.map(\.passed) == [true])

        for invalid in [
            #"{"resourceType":"Questionnaire","subjectType":["Patient",null],"_subjectType":[{"id":"one"}]}"#,
            #"{"resourceType":"Questionnaire","subjectType":["Patient",null],"_subjectType":[null,null]}"#,
            #"{"resourceType":"Questionnaire","subjectType":["Patient"],"_subjectType":[{"unknown":"x"}]}"#
        ] {
            let deferred = try evaluate(invalid, profile: questionnaire)
            #expect(deferred.unresolvedRuleIDs.contains(id))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == id })
        }
    }

    @Test
    func optionalPrimitiveAndComplexChoiceHaveActualElementOutcomes() throws {
        let title = try rule(["title"], predicate: .element, profile: questionnaire)
        let absent = try evaluate(#"{"resourceType":"Questionnaire"}"#, profile: questionnaire)
        #expect(absent.notApplicableRuleIDs.contains(title))
        #expect(!absent.invariantFindings.contains { $0.rule.id == title })
        let idOnly = try evaluate(#"{"resourceType":"Questionnaire","_title":{"id":"only"}}"#, profile: questionnaire)
        #expect(idOnly.invariantFindings.first { $0.rule.id == title }?.passed == false)

        let code = try rule(["code"], predicate: .element, profile: heartRate)
        let value = try rule(["value"], predicate: .element, profile: heartRate)
        let complex = try evaluate(#"{"resourceType":"Observation","code":{"id":"only"},"valueQuantity":{}}"#, profile: heartRate)
        #expect(complex.invariantFindings.first { $0.rule.id == code }?.passed == false)
        #expect(complex.invariantFindings.first { $0.rule.id == value }?.passed == false)
        let positive = try evaluate(#"{"resourceType":"Observation","code":{"text":"Heart rate"},"valueQuantity":{"value":72}}"#, profile: heartRate)
        #expect(positive.invariantFindings.first { $0.rule.id == code }?.passed == true)
        #expect(positive.invariantFindings.first { $0.rule.id == value }?.passed == true)
        let wrongChoice = try evaluate(#"{"resourceType":"Observation","valueString":"unsupported"}"#, profile: heartRate)
        #expect(wrongChoice.unresolvedRuleIDs.contains(value))
        #expect(!wrongChoice.invariantFindings.contains { $0.rule.id == value })
    }

    @Test
    func extensionXORUsesLogicalChoiceAndChildPresence() throws {
        let id = try rule(["extension"], predicate: .extensionXOR, profile: heartRate)
        let text = """
            {"resourceType":"Observation","extension":[
              {"url":"https://example.org/a","extension":[{"url":"https://example.org/child","valueCode":"yes"}]},
              {"url":"https://example.org/b","valueCode":"yes"},
              {"url":"https://example.org/c","extension":[{"url":"https://example.org/child","valueCode":"yes"}],"_valueCode":{"id":"only"}},
              {"url":"https://example.org/d"},
              {"url":"https://example.org/e","_valueCode":{"extension":[{"url":"https://example.org/child","valueCode":"yes"}]}}
            ]}
            """
        let result = try evaluate(text, profile: heartRate)
        let findings = result.invariantFindings.filter { $0.rule.id == id }
        #expect(findings.map(\.occurrenceIndices) == [[0], [1], [2], [3], [4]])
        #expect(findings.map(\.passed) == [true, true, false, false, true])
        for invalid in [
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueCode":"yes"},{"url":"https://example.org/b","valueCode":"x","valueString":"y"}]}"#,
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueCode":"yes","_valueCode":[{"id":"malformed"}]}]}"#,
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueUnknown":"x"}]}"#,
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","extension":[null]}]}"#
        ] {
            let deferred = try evaluate(invalid, profile: heartRate)
            #expect(deferred.unresolvedRuleIDs.contains(id))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == id })
        }
    }

    @Test
    func nestedExtensionsKeepDistinctParentIndices() throws {
        let id = try rule(["item", "extension"], predicate: .extensionXOR, profile: questionnaire)
        let result = try evaluate(
            #"""
            {"resourceType":"Questionnaire","item":[
              {"linkId":"a","extension":[{"url":"https://example.org/a","valueCode":"yes"}]},
              {"linkId":"b","extension":[{"url":"https://example.org/b"}]}]}
            """#,
            profile: questionnaire
        )
        let outcomes = result.invariantFindings.filter { $0.rule.id == id }
        #expect(outcomes.map(\.occurrenceIndices) == [[0, 0], [1, 0]])
        #expect(outcomes.map(\.passed) == [true, false])
        let missing = try evaluate(#"{"resourceType":"Questionnaire"}"#, profile: questionnaire)
        #expect(missing.notApplicableRuleIDs.contains(id))
        #expect(!missing.invariantFindings.contains { $0.rule.id == id })
    }

    @Test
    func extensionURLSliceKeepsPhysicalIndicesAndRefusesUncertainAttribution() throws {
        let url = "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden"
        let ruleID = try rule(["item", "extension"], predicate: .extensionXOR, profile: questionnaire, sliceURL: url)
        let result = try evaluate(
            #"""
            {"resourceType":"Questionnaire","item":[
              {"linkId":"a","extension":[{"url":"https://example.org/other","valueCode":"yes"},
                {"url":"http://hl7.org/fhir/StructureDefinition/questionnaire-hidden","valueBoolean":true}]},
              {"linkId":"b","extension":[{"url":"http://hl7.org/fhir/StructureDefinition/questionnaire-hidden"}]},
              {"linkId":"c","extension":[{"url":"http://hl7.org/fhir/StructureDefinition/Questionnaire-hidden","valueBoolean":true}]}
            ]}
            """#,
            profile: questionnaire
        )
        let findings = result.invariantFindings.filter { $0.rule.id == ruleID }
        #expect(findings.map(\.occurrenceIndices) == [[0, 1], [1, 0]])
        #expect(findings.map(\.passed) == [true, false])
        #expect(Set(findings.map(\.rule.fingerprint)).count == 1)

        let absent = try evaluate(
            #"""
            {"resourceType":"Questionnaire","item":[{"linkId":"a","extension":[{"url":"https://example.org/other","valueCode":"yes"}]}]}
            """#,
            profile: questionnaire
        )
        #expect(absent.notApplicableRuleIDs.contains(ruleID))
        #expect(!absent.invariantFindings.contains { $0.rule.id == ruleID })

        for ambiguous in [
            #"{"valueCode":"yes"}"#,
            #"{"url":"https://"}"#,
            #"{"url":"https://."}"#,
            #"{"url":"https://example.org/other","_url":{"id":"annotation"}}"#,
            #"{"url":"https://example.org/%"}"#
        ] {
            let text = """
                {"resourceType":"Questionnaire","item":[{"linkId":"a","extension":[
                {"url":"\(url)","valueBoolean":true},\(ambiguous)]}]}
                """
            let deferred = try evaluate(text, profile: questionnaire)
            #expect(deferred.unresolvedRuleIDs.contains(ruleID))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == ruleID })
        }
    }

    @Test(.enabled(
        if: FileManager.default.fileExists(
            atPath: groveFHIRRoot.appendingPathComponent("questionnaire/fixtures/validator/valid/questionnaire.json").path
        ),
        "Requires the pinned guide Questionnaire fixture"
    ))
    func pinnedGuideFixtureUsesActualPrimitiveAndExtensionOccurrences() throws {
        let fixture = groveFHIRRoot.appendingPathComponent("questionnaire/fixtures/validator/valid/questionnaire.json")
        let bytes = try Data(contentsOf: fixture)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "4ce7b49d27e0d314cd724af6b5b0747b51a8211d626dcd6204bb69816e4abce8")
        let written = try LosslessJSONValue(parsing: bytes)
        let evidence = try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: questionnaire))
        let title = try rule(["title"], predicate: .element, profile: questionnaire)
        let extensionRule = try rule(["extension"], predicate: .extensionXOR, profile: questionnaire)
        #expect(evidence.invariantFindings.first { $0.rule.id == title }?.passed == true)
        #expect(evidence.invariantFindings.first { $0.rule.id == extensionRule }?.passed == true)
        let algorithm = try rule(
            ["extension"],
            predicate: .extensionXOR,
            profile: questionnaire,
            sliceURL: "http://hl7.org/fhir/StructureDefinition/artifact-versionAlgorithm"
        )
        let algorithmFindings = evidence.invariantFindings.filter { $0.rule.id == algorithm }
        #expect(algorithmFindings.map(\.occurrenceIndices) == [[0]])
        #expect(algorithmFindings.map(\.passed) == [true])
        #expect(!evidence.complete)
    }
}
