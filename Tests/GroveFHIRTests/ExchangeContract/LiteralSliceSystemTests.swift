//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct LiteralSliceSystemTests {
    private static let role = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
    private static let iso = "urn:iso:std:iso:11073:10101"

    @Test
    func rejectsUnprovedDiscriminatorSystemsInIdentifierAndComponent() throws {
        let identifier = RequiredBindingEvaluator.IdentifierSlice(name: "sourceRecord", system: Self.role, code: "source-record")
        let unsupported = ["not a URI", "https://bad host", "/relative", "http://", "https://example.org/%ZZ", "urn:oid:1.2.3", "urn:iso:std:iso:11073:10102"]
        let supported: [(String, RequiredBindingEvaluator.Membership)] = [
            (Self.role, .member), ("http://example.org/other", .nonmember),
            ("https://example.org/other", .nonmember), (Self.iso, .nonmember)
        ]
        for (system, expected) in supported + unsupported.map({ ($0, .unresolved) }) {
            let concept = try LosslessJSONValue(parsing: Data("""
                {"coding":[{"system":"\(system)","code":"source-record"}]}
                """.utf8))
            #expect(identifier.selection(["type": concept]) == expected)
            #expect(RequiredBindingEvaluator.ComponentSlice.selection(["code": concept], system: Self.role, code: "source-record") == expected)
        }
        let isoConcept = try LosslessJSONValue(parsing: Data("""
            {"coding":[{"system":"\(Self.iso)","code":"131329"}]}
            """.utf8))
        #expect(RequiredBindingEvaluator.ComponentSlice.selection(["code": isoConcept], system: Self.iso, code: "131329") == .member)
        let metadata = try LosslessJSONValue(parsing: Data("""
            {"coding":[{"system":"\(Self.role)","code":"source-record","_system":{"id":"unproved"}}]}
            """.utf8))
        #expect(identifier.selection(["type": metadata]) == .unresolved)
        #expect(RequiredBindingEvaluator.ComponentSlice.selection(["code": metadata], system: Self.role, code: "source-record") == .unresolved)
    }

    @Test
    func malformedIdentifierDiscriminatorDoesNotHideValidSibling() throws {
        let profile = ["org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-step-count", "0.10.0"]
        for use in ["", #", "use":"official""#] {
            let value = try LosslessJSONValue(parsing: Data("""
                {"resourceType":"Observation","identifier":[
                  {"type":{"coding":[{"system":"not a URI","code":"source-record"}]}\(use)},
                  {"type":{"coding":[{"system":"\(Self.role)","code":"source-record"}]},"use":"usual"}
                ]}
                """.utf8))
            let result = try #require(RequiredBindingEvaluator.evaluate(value, profileIdentity: profile))
            let finding = try #require(result.findings.first { $0.ruleID == 806 })
            #expect(finding.occurrences.map(\.index) == [1])
            #expect(finding.occurrences.map(\.membership) == [.member])
            #expect(result.unresolvedRuleIDs.contains(806))
            #expect(!result.notApplicableRuleIDs.contains(806))
        }
    }
}
