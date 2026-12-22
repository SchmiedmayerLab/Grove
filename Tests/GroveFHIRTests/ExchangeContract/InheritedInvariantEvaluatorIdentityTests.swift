//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Testing

@testable import GroveFHIRContract

extension InheritedInvariantEvaluatorTests {
    @Test
    func bundleEntryFullURLRecognizesUUIDURNValues() throws {
        let profile = [
            heartRate[0], "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle", heartRate[2]
        ]
        let id = try rule(["entry", "fullUrl"], predicate: .element, profile: profile)
        let values = try evaluate(
            #"""
            {"resourceType":"Bundle","entry":[{"fullUrl":"urn:uuid:1e0560b2-13f2-52c3-bc67-ee22ee6b0491"},
                {"fullUrl":"https://example.org/Patient/first"},{"_fullUrl":{"id":"only"}}]}
            """#,
            profile: profile
        )
        let findings = values.invariantFindings.filter { $0.rule.id == id }
        #expect(findings.map(\.occurrenceIndices) == [[0, 0], [1, 0], [2, 0]])
        #expect(findings.map(\.passed) == [true, true, false])
        #expect(!values.unresolvedRuleIDs.contains(id))

        for malformed in ["1e0560b2-13f2-52c3-bc67-ee22ee6b049z", "1e0560b2-13f2-52c3-bc67-ee22ee6b0491/extra"] {
            let deferred = try evaluate(
                #"{"resourceType":"Bundle","entry":[{"fullUrl":"urn:uuid:\#(malformed)"}]}"#,
                profile: profile
            )
            #expect(deferred.unresolvedRuleIDs.contains(id))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == id })
        }
    }

    @Test
    func logicalStudySubjectRecognizesRelativeResourceType() throws {
        let profile = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/ResearchSubject", "4.0.1"]
        let id = try rule(["individual"], predicate: .element, profile: profile)
        let valid = try evaluate(
            #"""
            {"resourceType":"ResearchSubject","individual":{"type":"Patient",
              "identifier":{"system":"https://example.org/identifier","value":"example"}}}
            """#,
            profile: profile
        )
        let findings = valid.invariantFindings.filter { $0.rule.id == id }
        #expect(findings.map(\.occurrenceIndices) == [[0]])
        #expect(findings.map(\.passed) == [true])
        #expect(!valid.unresolvedRuleIDs.contains(id))

        for unsupported in ["patient", "MedicationKnowledge"] {
            let json = #"{"resourceType":"ResearchSubject","individual":{"type":"\#(unsupported)"}}"#
            let unknown = try evaluate(json, profile: profile)
            #expect(unknown.unresolvedRuleIDs.contains(id))
            #expect(!unknown.invariantFindings.contains { $0.rule.id == id })
        }
    }
}
