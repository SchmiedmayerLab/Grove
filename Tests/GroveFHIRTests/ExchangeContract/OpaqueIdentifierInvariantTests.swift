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

struct OpaqueIdentifierInvariantTests {
    private let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
    private let token = "v0:A.0_-:19:" + String(repeating: "a", count: 42) + "_"

    private func entry(_ code: String, _ content: String) -> String {
        #"{"type":{"coding":[{"system":"\#(system)","code":"\#(code)"}]},\#(content)}"#
    }

    private func evaluate(_ entries: [String], clinical: Bool = false) throws -> StructuralProfileEvidence {
        let type = clinical ? "DocumentReference" : "Observation"
        let profile = clinical ? [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-clinical-record-attachment", "0.10.0"
        ] : GeneratedStaticMobileObservationInvariants.profile
        let text = #"{"resourceType":"\#(type)","identifier":[\#(entries.joined(separator: ","))]}"#
        let written = try LosslessJSONValue(parsing: Data(text.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: profile))
    }

    @Test
    func pinnedJavaAnchorsAndASCIIClasses() {
        for ending in ["", "\n", "\r", "\r\n"] {
            #expect(OpaqueIdentifierInvariant.matches(token + ending))
        }
        for suffix in ["\n\n", "\nX", " ", "=", "_", "\t"] {
            #expect(!OpaqueIdentifierInvariant.matches(token + suffix))
        }
        for replacement in ["é", "K", "🙂", ":", "+"] {
            #expect(!OpaqueIdentifierInvariant.matches(token.replacingOccurrences(of: "A", with: replacement)))
        }
        for epoch in ["", "0", "01", "١"] {
            #expect(!OpaqueIdentifierInvariant.matches(token.replacingOccurrences(of: "19", with: epoch)))
        }
        #expect(OpaqueIdentifierInvariant.matches(token.replacingOccurrences(of: "19", with: String(repeating: "9", count: 80))))
        #expect(!OpaqueIdentifierInvariant.matches("x" + token))
        #expect(!OpaqueIdentifierInvariant.matches(String(token.dropLast())))
        #expect(!OpaqueIdentifierInvariant.matches(token.replacingOccurrences(of: "A.0_-", with: "")))
    }

    @Test
    func originalIndicesAndOneRulePerRole() throws {
        let result = try evaluate([
            entry("source-output", #""value":"bad""#),
            entry("source-record", #""value":"\#(token)\r\n""#),
            entry("writer-record", #""value":"\#(token)""#),
            entry("source-record", #""value":"\#(token)\n\n""#)
        ])
        let source = result.invariantFindings.filter { $0.rule.id == 827 }
        #expect(source.map(\.occurrenceIndices) == [[1, 0], [3, 0]])
        #expect(source.map(\.passed) == [true, false])
        #expect(result.invariantFindings.filter { $0.rule.id == 880 }.map(\.passed) == [false])
        #expect(result.invariantFindings.filter { $0.rule.id == 933 }.map(\.passed) == [true])
        #expect(!result.complete)
    }

    @Test
    func coexistingConstraintsRetainSeparateIdentities() throws {
        let result = try evaluate([entry("source-record", #""value":"bad""#)], clinical: true)
        let hits = result.invariantFindings.filter { [101, 12996].contains($0.rule.id) }
        #expect(Set(hits.map(\.rule.fingerprint)).count == 2)
        #expect(hits.map(\.occurrenceIndices) == [[0, 0], [0, 0]])
        #expect(hits.allSatisfy { !$0.passed })
    }

    @Test
    func uncertainProjectionDefersTheRule() throws {
        for content in [
            #""value":null"#, #""value":false"#, #""value":["bad"]"#, #""value":"""#,
            #""_value":{"extension":[{"url":"https://example.org/unknown","valueString":"test"}]}"#,
            #""value":"\#(token)\u0085""#, #""value":"\#(token)\u2028""#, #""value":"\#(token)\u2029""#,
            #""value":"\#(String(repeating: "a", count: 4097))""#
        ] {
            let result = try evaluate([entry("source-record", #""value":"bad""#), entry("source-record", content)])
            #expect(result.unresolvedRuleIDs.contains(827))
            #expect(!result.invariantFindings.contains { $0.rule.id == 827 })
        }
        let ambiguous = try evaluate([#"{"type":{"coding":[{},{}]},"value":"bad"}"#])
        #expect(ambiguous.unresolvedRuleIDs.contains(827))
        let absent = try evaluate([entry("source-output", #""value":"bad""#)])
        #expect(absent.notApplicableRuleIDs.contains(827))
    }

    @Test
    func malformedSiblingCannotProveRoleExclusion() throws {
        let valid = entry("source-record", #""value":"\#(token)""#)
        let sibling = entry("source-output", #""value":"bad""#)
        let malformed = sibling.replacingOccurrences(of: system, with: "bad uri")
        for entries in [[malformed, valid], [valid, malformed]] {
            let evidence = try evaluate(entries)
            for id in [827, 880, 933] {
                #expect(evidence.unresolvedRuleIDs.contains(id))
                #expect(!evidence.invariantFindings.contains { $0.rule.id == id })
                #expect(!evidence.notApplicableRuleIDs.contains(id))
            }
        }
        let recognized = try evaluate([sibling, valid])
        let matches = recognized.invariantFindings.filter { $0.rule.id == 827 }
        #expect(matches.map(\.occurrenceIndices) == [[1, 0]])
        #expect(matches.map(\.passed) == [true])
        #expect(recognized.invariantFindings.filter { $0.rule.id == 880 }.map(\.passed) == [false])
    }
}
