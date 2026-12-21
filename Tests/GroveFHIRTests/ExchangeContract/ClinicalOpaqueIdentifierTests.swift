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

struct ClinicalOpaqueIdentifierTests {
    private let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
    private let token = "v0:key.1:19:" + String(repeating: "a", count: 43)
    private let roles = ["source-record", "source-output", "source-artifact", "writer-record"]
    private let profiles = ["attachment": [101, 155, 209], "document": [557, 558, 559, 598]]
    private let fingerprints = [
        101: "155d8f221e8825b018a22b23ecd68c272e48b26e14655bb0b6ba40e4dd3071df",
        155: "9d3366f87b5f1248bb93f11cfac61a07f3ab680b8bf129df261976d6f2f31d16",
        209: "393fed396f8f7976ac9a4e0127c4dc7e40f1d95a4ccdfcfe1e8cf3c5b803e0a1",
        557: "cb805e232d504dab06cad6b828691986fd7d3e9dfe6bc51a57ef24edd8f28da4",
        558: "7aaa188048de4f9f9be8bb12c53867b0f66de749fc0fd650970b2bfc6b726a15",
        559: "4879d0e8fe9feba09b001e69e8bed81e62dccdd2f4ba3a802088d1e108624347",
        598: "9f631cebfb77a4b38540124c6078735c9e072a6093f4aa57e8d359f34bfa8813"
    ]

    private func entry(_ role: String, _ content: String) -> String {
        #"{"type":{"coding":[{"system":"\#(system)","code":"\#(role)"}]},\#(content)}"#
    }

    private func evidence(_ profile: String, _ entries: [String]) throws -> StructuralProfileEvidence {
        let identity = [
            "org.grovealliance.fhir.clinical-records#0.10.0",
            "https://grovealliance.org/fhir/clinical-records/StructureDefinition/grove-clinical-record-\(profile)",
            "0.10.0"
        ]
        let json = #"{"resourceType":"DocumentReference","identifier":[\#(entries.joined(separator: ","))]}"#
        let written = try LosslessJSONValue(parsing: Data(json.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: identity))
    }

    @Test
    func exactClinicalRulesUseOriginalIndices() throws {
        for (profile, ids) in profiles {
            let entries = roles.prefix(ids.count).reversed().map { entry($0, #""value":"\#(token)""#) }
            let result = try evidence(profile, entries + [entry("source-record", #""value":"wrong""#)])
            for (index, id) in ids.enumerated() {
                let matches = result.invariantFindings.filter { $0.rule.id == id }
                let positions = [[ids.count - 1 - index, 0]] + (index == 0 ? [[ids.count, 0]] : [])
                #expect(matches.map(\.occurrenceIndices) == positions)
                #expect(matches.map(\.passed) == (index == 0 ? [true, false] : [true]))
                #expect(matches.allSatisfy { $0.rule.fingerprint == fingerprints[id] })
                #expect(!result.unresolvedRuleIDs.contains(id))
                #expect(!result.notApplicableRuleIDs.contains(id))
            }
            let other = result.invariantFindings.filter { fingerprints[$0.rule.id] != nil && !ids.contains($0.rule.id) }
            #expect(other.isEmpty)
            #expect(!result.complete)
        }
    }

    @Test
    func terminalAnchorAndMissingRole() throws {
        for (profile, ids) in profiles {
            let record = try #require(ids.first)
            let input = [
                entry("source-record", #""value":"\#(token)\r\n""#),
                entry("source-record", #""value":"\#(token)\n\n""#),
                entry("source-record", #""value":"v0:K:1:\#(String(repeating: "a", count: 43))""#)
            ]
            let result = try evidence(profile, input)
            let matches = result.invariantFindings.filter { $0.rule.id == record }
            #expect(matches.map(\.passed) == [true, false, false])
            #expect(ids.dropFirst().allSatisfy { result.notApplicableRuleIDs.contains($0) })
        }
    }

    @Test
    func uncertainClinicalValuesDeferWithoutPartialFindings() throws {
        let metadata = #""_value":{"extension":[{"url":"https://example.org/unknown","valueString":"unknown"}]}"#
        for (profile, ids) in profiles {
            for (role, id) in zip(roles, ids) {
                let known = entry(role, #""value":"bad""#)
                for content in [metadata, #""value":"\#(token)",\#(metadata)"#, #""value":null"#, #""value":[]"#, #""value":"\#(token)\u2028""#] {
                    let result = try evidence(profile, [known, entry(role, content)])
                    #expect(result.unresolvedRuleIDs.contains(id))
                    #expect(!result.notApplicableRuleIDs.contains(id))
                    #expect(!result.invariantFindings.contains { $0.rule.id == id })
                }
                let ambiguous = known.replacingOccurrences(of: system, with: "bad uri")
                let uncertain = try evidence(profile, [ambiguous, known])
                #expect(uncertain.unresolvedRuleIDs.contains(id))
                #expect(!uncertain.invariantFindings.contains { $0.rule.id == id })
            }
        }
    }
}
