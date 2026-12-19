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

struct IdentifierSliceStructuralTests {
    private static var fixture: URL? {
        ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(
                "cache/org.grovealliance.fhir.mobile#0.10.0/package/examples/Observation-GroveMobileWriterRecordIdentityExample.json"
            )
        }
    }

    private let mobile = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]
    private let sourceRecordRules: Set<Int> = [791, 792, 796, 810, 816, 817, 819, 823, 829, 834, 839]

    private func evaluate(_ json: String) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: Data(json.utf8)), profileIdentity: mobile))
    }

    @Test
    func absentSliceFailsMinimumAndChildObligationsAreNotApplicable() throws {
        let result = try evaluate(#"{"resourceType":"Observation"}"#)
        let minimum = try #require(result.findings.first { $0.rule.id == 792 })
        let maximum = try #require(result.findings.first { $0.rule.id == 791 })
        #expect(!minimum.passed && minimum.occurrenceCount == 0)
        #expect(maximum.passed && maximum.occurrenceCount == 0)
        #expect(minimum.selectedOccurrenceIndices.isEmpty)
        #expect(sourceRecordRules.subtracting([791, 792]).isSubset(of: Set(result.notApplicableRuleIDs)))
    }

    @Test
    func compatibleCodingsPreservePhysicalSliceAndChildIndices() throws {
        let result = try evaluate(
            #"""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]}},
              {"type":{"coding":[{"system":"http://loinc.org","code":"other","display":"Extra"},
                {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record","userSelected":true}],"text":"Recorded"},
                "system":"https://example.org/identifier","value":"one"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},
                "value":"two"}]}
            """#
        )
        let maximum = try #require(result.findings.first { $0.rule.id == 791 })
        let minimum = try #require(result.findings.first { $0.rule.id == 792 })
        #expect(!maximum.passed && maximum.occurrenceCount == 2)
        #expect(minimum.passed && minimum.selectedOccurrenceIndices == [1, 2])
        #expect(maximum.selectedOccurrenceIndices == [1, 2])
        for rule in sourceRecordRules.subtracting([791, 792]) {
            let findings = result.findings.filter { $0.rule.id == rule }
            #expect(findings.map(\.parentIndices) == [[1], [2]])
            #expect(findings.map(\.passed) == [true, true])
        }
    }

    @Test
    func selectedRootAndMalformedChildRemainSeparate() throws {
        let result = try evaluate(
            #"""
            {"resourceType":"Observation","identifier":[{"type":{"coding":[
              {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},
              "system":["https://example.org/identifier"],"value":"one"}]}
            """#
        )
        #expect(result.findings.first { $0.rule.id == 791 }?.passed == true)
        #expect(result.findings.first { $0.rule.id == 792 }?.passed == true)
        #expect(result.findings.first { $0.rule.id == 819 }?.passed == true)
        #expect(result.unresolvedRuleIDs.contains(823))
        #expect(!result.findings.contains { $0.rule.id == 823 })
        #expect(result.findings.first { $0.rule.id == 829 }?.parentIndices == [0])
    }

    @Test
    func ambiguousSiblingOrUnsupportedDiscriminatorDefersEntireCollection() throws {
        let valid = #"{"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]}}"#
        for extra in [
            #"""
            {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"},
              {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]}}
            """#,
            #"{"type":{"coding":[{"system":"bad uri","code":"source-record"}]}}"#,
            #"{"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record","_code":{"id":"uncertain"}}]}}"#,
            #"{"type":{"coding":[null]}}"#
        ] {
            let result = try evaluate("""
                {"resourceType":"Observation","identifier":[\(valid),\(extra)]}
                """)
            #expect(sourceRecordRules.isSubset(of: Set(result.unresolvedRuleIDs)))
            #expect(!result.findings.contains { sourceRecordRules.contains($0.rule.id) })
        }
    }

    @Test(.enabled(
        if: IdentifierSliceStructuralTests.fixture.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "Requires the pinned guide package example"
    ))
    func exactWriterRecordProvesNamedSourceRecordObligations() throws {
        let bytes = try Data(contentsOf: #require(Self.fixture))
        #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            == "285451359d50f138699e9a7183b9526809008e1c4c5301efb73fd8e779ea49a4")
        let result = try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: bytes), profileIdentity: mobile))
        let findings = result.findings.filter { sourceRecordRules.contains($0.rule.id) }
        #expect(Set(findings.map(\.rule.id)) == sourceRecordRules)
        #expect(findings.allSatisfy { $0.passed })
        #expect(findings.first { $0.rule.id == 791 }?.selectedOccurrenceIndices == [0])
        #expect(findings.first { $0.rule.id == 819 }?.parentIndices == [0])
    }
}
