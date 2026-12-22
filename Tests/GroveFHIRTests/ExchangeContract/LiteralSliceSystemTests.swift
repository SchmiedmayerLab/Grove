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

    @Test
    func literalURLPinnedExamples() {
        let valid = [
            "http://loinc.org", "http://unitsofmeasure.org", "http://snomed.info/sct",
            "http://terminology.hl7.org/CodeSystem/observation-category", Self.role,
            "https://A9-b.C0", "https://a--b.example", "http://0.123.456.789", "https://a",
            "https://example.org/", "https://example.org?", "https://example.org#",
            "https://example.org/a-b._~:/?@!$&'()*+,;=#tail",
            "https://example.org/a?b?c#d?e/f",
            "http://" + String(repeating: "a", count: 64) + ".org"
        ]
        let unsupported = [
            "", "not a URI", "/relative", "http://", "https://", "HTTP://example.org",
            "Https://example.org", "ftp://example.org", "http:/example.org",
            "https:///path", "https://?query", "https://#fragment",
            "https://.example.org", "https://example.org.", "https://a..b",
            "https://-bad.example", "https://bad-.example", "https://a.-b", "https://a-.b",
            "https://a_b", "https://bad host", "https://user@example.org",
            "https://example.org:443", "https://[::1]", "https://example.org/%ZZ",
            "https://example.org/a%20b", "https://example.org/#a#b", "https://example.org/##",
            "https://example.org/K", "https://example.org/é", "https://example.org/😀",
            "https://example.org/e\u{301}", "https://例.example", "https://example.org/\u{00A0}",
            "https://example.org/\n", "https://example.org/\t", "https://example.org/\u{0}",
            "urn:oid:1.2.3", Self.iso, "urn:iso:std:iso:11073:10102"
        ]
        for text in valid {
            #expect(referenceLiteralAbsoluteURL(text))
            #expect(InheritedInvariantEvaluator.literalAbsoluteURL(text))
        }
        for text in unsupported {
            #expect(!referenceLiteralAbsoluteURL(text))
            #expect(!InheritedInvariantEvaluator.literalAbsoluteURL(text))
        }
    }

    @Test
    func literalURLAllASCIIPositionsMatchReference() {
        for byte in UInt8(0)...UInt8(127) {
            let character = String(decoding: [byte], as: UTF8.self)
            for text in [
                "https://" + character + "a",
                "https://a" + character + "b",
                "https://a" + character,
                "https://a." + character + ".b",
                "https://a/" + character + "b",
                "http://a?x=" + character + "#y",
                "http://a#x" + character
            ] {
                #expect(InheritedInvariantEvaluator.literalAbsoluteURL(text) == referenceLiteralAbsoluteURL(text))
            }
        }
    }

    @Test
    func literalURLHostTransitionsMatchReference() {
        let symbols = ["a", "0", "-", ".", "_", ":", "/", "?", "#", "@"]
        for first in symbols {
            for middle in symbols {
                for last in symbols {
                    for suffix in ["", "/x", "#x"] {
                        let text = "https://" + first + middle + last + suffix
                        #expect(InheritedInvariantEvaluator.literalAbsoluteURL(text) == referenceLiteralAbsoluteURL(text))
                    }
                }
            }
        }
    }

    @Test
    func literalURLByteBudgetMatchesReference() {
        for prefix in ["http://", "https://", "http://a/", "https://a/#"] {
            for count in [4095, 4096, 4097] {
                let text = prefix + String(repeating: "a", count: count - prefix.utf8.count)
                #expect(referenceLiteralAbsoluteURL(text) == (count <= 4096))
                #expect(InheritedInvariantEvaluator.literalAbsoluteURL(text) == referenceLiteralAbsoluteURL(text))
            }
        }
        let nonASCII = "https://a/" + String(repeating: "a", count: 4084) + "é"
        #expect(nonASCII.utf8.count == 4096)
        #expect(!referenceLiteralAbsoluteURL(nonASCII))
        #expect(!InheritedInvariantEvaluator.literalAbsoluteURL(nonASCII))
    }

    // Signed ba42101f predicate retained as the differential oracle.
    private func referenceLiteralAbsoluteURL(_ text: String) -> Bool {
        guard text.utf8.prefix(4097).count <= 4096,
              text.utf8.allSatisfy({ asciiAlphanumeric($0) || "-._~:/?#@!$&'()*+,;=".utf8.contains($0) }),
              text.utf8.filter({ $0 == 35 }).count <= 1,
              text.hasPrefix("https://") || text.hasPrefix("http://") else {
            return false
        }
        let host = text.dropFirst(text.hasPrefix("https://") ? 8 : 7).prefix { !"/?#".contains($0) }
        return !host.isEmpty && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            guard let first = label.utf8.first, let last = label.utf8.last else {
                return false
            }
            return asciiAlphanumeric(first) && asciiAlphanumeric(last)
                && label.utf8.allSatisfy { asciiAlphanumeric($0) || $0 == 45 }
        }
    }

    private func asciiAlphanumeric(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
    }
}
