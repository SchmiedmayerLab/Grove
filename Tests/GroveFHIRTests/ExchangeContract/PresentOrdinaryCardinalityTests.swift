//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct PresentOrdinaryCardinalityTests {
    private static let heartRate = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]
    private let bundle = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle",
        "0.10.0"
    ]

    private func evaluate(_ json: String, profile: [String] = PresentOrdinaryCardinalityTests.heartRate) throws -> StructuralProfileEvidence {
        let value = try LosslessJSONValue(parsing: Data(json.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: profile))
    }

    @Test(arguments: [
        #""meta":null"#,
        #""meta":{}"#,
        #""meta":[{"profile":["x"]}]"#,
        #""_meta":{"id":"companion"}"#,
        #""meta":{"profile":["x"],"modifierExtension":[{"url":"https://example.org/modifier"}]}"#
    ])
    func malformedOrAmbiguousMetaCannotProvePresentCardinality(field: String) throws {
        let evidence = try evaluate("{\"resourceType\":\"Observation\",\(field)}")
        #expect(!evidence.findings.contains { $0.rule.id == 646 })
    }

    @Test
    func validDirectAndInheritedCountsPreserveOtherObligations() throws {
        let absent = try evaluate(#"{"resourceType":"Observation"}"#)
        let emptyBounds = absent.findings.filter { [646, 970, 971].contains($0.rule.id) }
        #expect(Set(emptyBounds.map(\.rule.id)) == [646, 970, 971])
        #expect(emptyBounds.count == 3)
        let allEmptyBoundsPassed = emptyBounds.allSatisfy { $0.passed && $0.occurrenceCount == 0 }
        #expect(allEmptyBoundsPassed)
        let present = try evaluate(#"{"resourceType":"Observation","meta":{"profile":["https://example.org/profile"]},"category":[{"text":"first"},{"text":"second"}]}"#)
        let selected = present.findings.filter { [646, 970, 971].contains($0.rule.id) }
        #expect(selected.count == 3)
        let allPassed = selected.allSatisfy(\.passed)
        #expect(allPassed)
        #expect(selected.first { $0.rule.id == 646 }?.occurrenceCount == 1)
        #expect(selected.filter { $0.rule.id != 646 }.map(\.occurrenceCount) == [2, 2])
        #expect(present.findings.contains { !$0.passed })
        #expect(!present.complete)
        #expect(!GeneratedProfileValidation.nativeAdmissionQualified)
    }

    @Test(arguments: [
        #""category":null"#,
        #""category":[]"#,
        #""category":[{}]"#,
        #""category":[{"text":"first"},null]"#,
        #""category":[{"text":"first"},{"unexpected":"value"}]"#,
        #""category":[{"text":"first"},{"id":"only-id"}]"#,
        #""category":[{"text":"first","modifierExtension":[{"url":"https://example.org/unsafe"}]}]"#
    ])
    func incompleteCategoryReadCannotProvePresentCardinality(field: String) throws {
        let evidence = try evaluate("{\"resourceType\":\"Observation\",\(field)}")
        #expect(!evidence.findings.contains { [970, 971].contains($0.rule.id) })
    }

    @Test
    func missingRequiredBundleEntryRetainsFailure() throws {
        let evidence = try evaluate(#"{"resourceType":"Bundle"}"#, profile: bundle)
        #expect(evidence.findings.contains { $0.rule.id == 16839 && !$0.passed })
        #expect(!evidence.findings.contains { $0.rule.id == 16838 })
    }

    @Test
    func boundedTraversalCannotUpgradePartialEvidence() throws {
        let values = Array(repeating: #"{"text":"category"}"#, count: 4097).joined(separator: ",")
        let evidence = try evaluate("{\"resourceType\":\"Observation\",\"category\":[\(values)]}")
        #expect(!evidence.findings.contains { [970, 971].contains($0.rule.id) })
    }
}
