//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct DocumentRelationshipBindingTests {
    private let field = RequiredBindingEvaluator.Field(
        name: "code", kind: .code, repeating: false, table: 77, ruleID: 302, documentRelationship: true, canonicalRule: "{}"
    )
    private let table = RequiredBindingEvaluator.Table(
        system: "http://hl7.org/fhir/document-relationship-type",
        versions: ["4.0.1"],
        allowsImplicitVersion: true,
        codes: ["appends", "replaces", "signs", "transforms"]
    )

    private func evidence(
        _ json: String, remaining: Int = 4096
    ) throws -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        let root = try #require(LosslessJSONValue(parsing: Data(json.utf8)).object)
        var budget = remaining
        let result = field.documentRelationshipEvidence(in: root, table: table, remaining: &budget)
        var recorded: [RequiredBindingEvaluator.Occurrence] = []
        var compactBudget = remaining
        let compactUnresolved = field.inspectDocumentRelationships(in: root, table: table, remaining: &compactBudget) { recorded.append($0) }
        #expect(recorded == result.values)
        #expect(compactUnresolved == result.unresolved)
        #expect(compactBudget == budget)
        return result
    }

    @Test
    func literalCodesAndPhysicalParentIndices() throws {
        let result = try evidence("""
            {"resourceType":"DocumentReference","relatesTo":[
              {"code":"appends"},{"target":{"reference":"DocumentReference/unknown"}},
              {"code":"Replaces"},{"code":"transforms"},{"code":"signs"},{"code":"replaces"}
            ]}
            """)
        #expect(field.diagnosticPath == "relatesTo.code")
        #expect(result.values.map(\.index) == [0, 2, 3, 4, 5])
        #expect(result.values.map(\.membership) == [.member, .nonmember, .member, .member, .member])
        #expect(result.unresolved)
    }

    @Test
    func malformedShapeExtensionsAndMissingRequiredValueDefer() throws {
        for malformed in [
            #"{"code":"appends","_code":{"id":"metadata"}}"#,
            #"{"code":"unknown","modifierExtension":[{"url":"http://example.org/unknown"}]}"#,
            #"{"code":"unknown","extension":[{"url":"http://example.org/unknown"}]}"#,
            #"{"code":"unknown","_modifierExtension":{"id":"metadata"}}"#,
            #"{"code":"unknown","_id":{"id":"metadata"}}"#,
            #"{"code":"unknown","unexpected":true}"#,
            #"{"target":{"reference":"DocumentReference/unknown"}}"#,
            #"{"code":["appends"]}"#,
            #"{"code":null}"#,
            #"{"resourceType":"DocumentReference","code":"unknown"}"#
        ] {
            let result = try evidence("""
                {"resourceType":"DocumentReference","relatesTo":[\(malformed),{"code":"signs"}]}
                """)
            #expect(result.unresolved)
            #expect(result.values.map(\.index) == [1])
            #expect(result.values.map(\.membership) == [.member])
        }
        for malformed in [
            #"{"resourceType":"DocumentReference","relatesTo":{"code":"unknown"}}"#,
            #"{"resourceType":"DocumentReference","relatesTo":[null]}"#,
            #"{"resourceType":"DocumentReference","_relatesTo":{"id":"metadata"}}"#
        ] {
            let result = try evidence(malformed)
            #expect(result.unresolved)
            #expect(result.values.isEmpty)
        }
        let absent = try evidence(#"{"resourceType":"DocumentReference"}"#)
        #expect(absent.values.isEmpty)
        #expect(!absent.unresolved)
        let bounded = try evidence(#"{"resourceType":"DocumentReference","relatesTo":[{"code":"appends"}]}"#, remaining: 1)
        #expect(bounded.unresolved)
        #expect(bounded.values.isEmpty)
    }
}
