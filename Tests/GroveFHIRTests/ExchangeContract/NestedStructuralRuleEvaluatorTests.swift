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

struct NestedStructuralRuleEvaluatorTests {
    private let questionnaire = [
        "org.grovealliance.fhir.questionnaire#0.10.0",
        "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire",
        "0.10.0"
    ]

    private func evaluate(_ json: String, profile: [String]) throws -> StructuralProfileEvidence {
        let received = try LosslessJSONValue(parsing: Data(json.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(received, profileIdentity: profile))
    }

    private func rule(
        parents: [String], field: String, predicate: StructuralRuleEvaluator.Predicate, profile: [String]
    ) throws -> Int {
        let profile = try #require(GeneratedProfileValidation.nestedStructuralProfiles[profile])
        let definitions = profile.fields.map { GeneratedProfileValidation.nestedStructuralFields[$0] }
        let descriptor = try #require(definitions.first { $0.parents.map(\.name) == parents && $0.name == field })
        return try #require(descriptor.checks.first { $0.predicate == predicate }).id
    }

    @Test
    func nestedMinimumExecutesForEveryReachedParent() throws {
        let id = try rule(parents: ["item", "enableWhen"], field: "question", predicate: .minimum(1), profile: questionnaire)
        let json = """
            {"resourceType":"Questionnaire","item":[
                {"linkId":"a","type":"string","enableWhen":[{"question":"q1","operator":"exists"},{"operator":"exists"}]},
                {"linkId":"b","type":"string"}
            ]}
            """
        let evidence = try evaluate(json, profile: questionnaire)
        let findings = evidence.findings.filter { $0.rule.id == id }
        #expect(findings.map(\.parentIndices) == [[0, 0], [0, 1]])
        #expect(findings.map(\.occurrenceCount) == [1, 0])
        #expect(findings.map(\.passed) == [true, false])
        #expect(Set(findings.map(\.rule.fingerprint)).count == 1)
        #expect(!evidence.unresolvedRuleIDs.contains(id))
        #expect(!evidence.notApplicableRuleIDs.contains(id))
        #expect(evidence.findings.contains { !$0.passed })
    }

    @Test
    func missingAncestorAndMalformedOccurrenceRemainDistinct() throws {
        let id = try rule(parents: ["item", "enableWhen"], field: "question", predicate: .minimum(1), profile: questionnaire)
        let missing = try evaluate(#"{"resourceType":"Questionnaire","item":[{"linkId":"a","type":"string"}]}"#, profile: questionnaire)
        #expect(missing.notApplicableRuleIDs.contains(id))
        #expect(!missing.unresolvedRuleIDs.contains(id))
        #expect(!missing.findings.contains { $0.rule.id == id })
        for json in [
            #"{"resourceType":"Questionnaire","item":[{"linkId":"a","enableWhen":[{"question":"q"}]},null]}"#,
            #"{"resourceType":"Questionnaire","item":[{"linkId":"a","enableWhen":[{"question":"q"},{"_question":{"id":"extra"}}]}]}"#,
            #"{"resourceType":"Questionnaire","item":[{"linkId":"a","enableWhen":[{"question":"q"}]},{"linkId":"b","enableWhen":"malformed"}]}"#,
            #"{"resourceType":"Questionnaire","item":[{"linkId":"a","enableWhen":[{"question":"q"}],"modifierExtension":[{"url":"https://example.org/x"}]}]}"#
        ] {
            let evidence = try evaluate(json, profile: questionnaire)
            #expect(evidence.unresolvedRuleIDs.contains(id))
            #expect(!evidence.notApplicableRuleIDs.contains(id))
            #expect(!evidence.findings.contains { $0.rule.id == id })
        }
    }

    @Test
    func nestedRepeatedMaximumCountsEachParentCollection() throws {
        let ecg = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-ecg-average-heart-rate-observation",
            "0.10.0"
        ]
        let id = try rule(parents: ["category"], field: "coding", predicate: .maximum(1), profile: ecg)
        let json = """
            {"resourceType":"Observation","category":[
                {"coding":[{"code":"a"},{"code":"b"}]},
                {"coding":[{"code":"c"}]}
            ]}
            """
        let evidence = try evaluate(json, profile: ecg)
        let findings = evidence.findings.filter { $0.rule.id == id }
        #expect(findings.map(\.parentIndices) == [[0], [1]])
        #expect(findings.map(\.occurrenceCount) == [2, 1])
        #expect(findings.map(\.passed) == [false, true])
    }

    @Test
    func boundedTraversalAndQualificationAccountForEveryEffectiveRule() throws {
        let id = try rule(parents: ["item"], field: "linkId", predicate: .minimum(1), profile: questionnaire)
        let values = Array(repeating: #"{"linkId":"a","type":"string"}"#, count: 4097).joined(separator: ",")
        let oversized = try evaluate("{\"resourceType\":\"Questionnaire\",\"item\":[\(values)]}", profile: questionnaire)
        #expect(oversized.unresolvedRuleIDs.contains(id))
        #expect(!oversized.findings.contains { $0.rule.id == id })

        let evidence = try evaluate(
            #"{"resourceType":"Questionnaire","item":[{"linkId":"a","type":"string"}],"subjectType":["Patient"]}"#,
            profile: questionnaire
        )
        let executed = Set(evidence.findings.map { $0.rule.id } + evidence.invariantFindings.map { $0.rule.id })
        let unresolved = Set(evidence.unresolvedRuleIDs)
        let absent = Set(evidence.notApplicableRuleIDs)
        #expect(executed.isDisjoint(with: unresolved))
        #expect(executed.isDisjoint(with: absent))
        #expect(unresolved.isDisjoint(with: absent))
        #expect(executed.count == evidence.executedRuleCount)
        #expect(executed.count + unresolved.count + absent.count + evidence.unmappedRuleCount == evidence.effectiveRuleCount)
        #expect(evidence.unresolvedReferenceCount > 0)
        #expect(!GeneratedProfileValidation.nativeAdmissionQualified)
    }

    @Test
    func imposedProfilePrerequisiteIsExplicit() throws {
        let heartRate = ["org.grovealliance.fhir.mobile#0.10.0", GeneratedProfileValidation.heartRate.mobileProfile, "0.10.0"]
        let evidence = try evaluate(#"{"resourceType":"Observation","status":"final"}"#, profile: heartRate)
        #expect(evidence.requiredImposedProfiles.map { $0[1] } == GeneratedProfileValidation.heartRate.imposedProfiles)
        #expect(evidence.unresolvedProfileReferenceIDs.isEmpty)
    }

    @Test
    func prohibitedBundleRequestHasThePinnedRuleIdentity() throws {
        let bundle = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle",
            "0.10.0"
        ]
        let id = try rule(parents: ["entry"], field: "request", predicate: .maximum(0), profile: bundle)
        let json = #"{"resourceType":"Bundle","type":"collection","entry":[{"fullUrl":"urn:uuid:a","request":{"method":"POST"}}]}"#
        let evidence = try evaluate(json, profile: bundle)
        let finding = try #require(evidence.findings.first { $0.rule.id == id })
        #expect(!finding.passed)
        #expect(finding.occurrenceCount == 1)
        #expect(finding.parentIndices == [0])
        #expect(finding.rule.fingerprint == "57c0478ae1d158e3c8f9fc5728c5c7bba7e27bc02ca9a4ea8920b5a5bb66231a")
    }
}
