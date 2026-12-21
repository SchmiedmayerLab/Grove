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

struct StaticDomainContainmentTests {
    private typealias Generated = GeneratedStaticDomainContainmentInvariants

    private func profile(_ resource: String) throws -> [String] {
        let candidates = Generated.profiles.keys.filter {
            $0[0].contains("org.grovealliance.fhir") && Generated.profiles[$0] == resource
        }
        return try #require(candidates.min(by: { $0.lexicographicallyPrecedes($1) }))
    }

    private func evaluate(
        _ resource: String, fields: String, budget: Int = 4_096
    ) throws -> InheritedInvariantEvaluator.Evaluation {
        let selected = try profile(resource)
        let json = "{\"resourceType\":\"\(resource)\"" + fields + "}"
        let root = try #require(LosslessJSONValue(parsing: Data(json.utf8)).object)
        var remaining = budget
        return StaticDomainContainmentEvaluator.evaluate(root, profileIdentity: selected, remaining: &remaining)
    }

    @Test(arguments: ["DocumentReference", "Questionnaire", "QuestionnaireResponse", "Task", "ActivityDefinition", "PlanDefinition"])
    func selectedResourceRootAndRuleIdentity(_ resource: String) throws {
        let result = try evaluate(resource, fields: #","meta":{"versionId":"root","security":[{"code":"x"}]}"#)
        let rules = try #require(Generated.rulesByResourceType[resource])
        #expect(result.findings.map(\.rule.id) == rules.map(\.id))
        #expect(result.findings.map(\.passed) == [true, true, true])
        #expect(result.findings.allSatisfy { $0.occurrenceIndices.isEmpty })
        #expect(result.unresolved.isEmpty)
    }

    @Test
    func containedRootRulesRemainIndependent() throws {
        let fields = #"""
        ,"contained":[
          {"resourceType":"Patient","contained":[{"resourceType":"Patient"}]},
          {"resourceType":"Practitioner","meta":{"versionId":"1"}},
          {"resourceType":"Organization","meta":{"security":[{"code":"restricted"}]}}
        ]
        """#
        let result = try evaluate("Questionnaire", fields: fields)
        #expect(result.findings.map(\.passed) == [false, false, false])
        #expect(result.unresolved.isEmpty)
        let independent = try evaluate(
            "QuestionnaireResponse", fields: #","contained":[{"resourceType":"Patient","meta":{"security":[{"code":"restricted"}]}}]"#
        )
        #expect(independent.findings.map(\.passed) == [true, true, false])
    }

    @Test(arguments: [
        ("http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire", "Questionnaire"),
        ("http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaireresponse", "QuestionnaireResponse")
    ])
    func sdcSelectedProfileIdentity(_ url: String, resource: String) throws {
        let selected = ["hl7.fhir.uv.sdc#4.0.0", url, "4.0.0"]
        let input = try LosslessJSONValue(parsing: Data("{\"resourceType\":\"\(resource)\"}".utf8))
        let root = try #require(input.object)
        var remaining = 4_096
        let result = StaticDomainContainmentEvaluator.evaluate(root, profileIdentity: selected, remaining: &remaining)
        let rules = try #require(Generated.rulesByResourceType[resource])
        let canonical = try #require(GeneratedProfileValidation.structuralProfiles[selected]?.canonicalIdentity)
        #expect(result.findings.map(\.rule) == rules.map {
            ProfileRuleIdentity.bound(id: $0.id, canonicalRule: $0.canonicalRule, canonicalProfile: canonical)
        })
        #expect(result.findings.allSatisfy { $0.passed })
    }

    @Test
    func malformedOrUnprovedContainedOccurrencesDoNotPass() throws {
        for fields in [
            #","contained":[{"resourceType":"Unrecognized"}]"#,
            #","contained":[{"resourceType":"Patient"},null]"#,
            #","contained":[{"resourceType":"Patient","modifierExtension":[{}]}]"#,
            #","contained":[{"resourceType":"Patient","_implicitRules":{"extension":[{"url":"http://example.org/x","valueString":"x"}]}}]"#,
            #","contained":{"resourceType":"Patient"}"#,
            #","contained":[{"resourceType":"Patient","_resourceType":{}}]"#
        ] {
            let result = try evaluate("Task", fields: fields)
            #expect(result.findings.isEmpty)
            #expect(result.unresolved.count == 3)
        }
        let partial = try evaluate(
            "Task", fields: #","contained":[{"resourceType":"Patient","meta":{"_versionId":{"extension":[{"url":"http://example.org/x","valueString":"x"}]}}}]"#
        )
        let rules = try #require(Generated.rulesByResourceType["Task"])
        #expect(partial.unresolved == [rules[1].id])
        #expect(partial.findings.map(\.rule.id) == [rules[0].id, rules[2].id])
        let exhausted = try evaluate("Task", fields: #","contained":[{"resourceType":"Patient"}]"#, budget: 0)
        #expect(exhausted.findings.isEmpty)
        #expect(exhausted.unresolved.count == 3)
    }

    @Test
    func structuralEvidenceKeepsIncompleteStatus() throws {
        let selected = try profile("Questionnaire")
        let input = try LosslessJSONValue(
            parsing: Data(#"{"resourceType":"Questionnaire","contained":[{"resourceType":"Patient","meta":{"versionId":"1"}}]}"#.utf8)
        )
        let evidence = try #require(StructuralRuleEvaluator.evaluate(input, profileIdentity: selected))
        let rules = try #require(Generated.rulesByResourceType["Questionnaire"])
        let ids = Set(rules.map(\.id))
        let outcomes = evidence.invariantFindings.filter { ids.contains($0.rule.id) }
        #expect(outcomes.map(\.passed) == [true, false, true])
        #expect(!evidence.complete)
    }
}
