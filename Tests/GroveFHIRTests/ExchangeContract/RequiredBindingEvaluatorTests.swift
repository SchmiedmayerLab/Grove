//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct RequiredBindingEvaluatorTests {
    private static let mobile = ["org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-step-count", "0.10.0"]
    private static let ecg = ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-ecg-observation", "0.10.0"]
    private static let questionnaire = ["org.grovealliance.fhir.questionnaire#0.10.0", "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire", "0.10.0"]
    private static let task = ["org.grovealliance.fhir.study#0.10.0", "https://grovealliance.org/fhir/study/StructureDefinition/grove-study-task", "0.10.0"]

    private func evidence(_ text: String, profile: [String] = Self.mobile) throws -> RequiredBindingProfileEvidence {
        let original = Data(text.utf8)
        let value = try LosslessJSONValue(parsing: original)
        let result = try #require(RequiredBindingEvaluator.evaluate(value, profileIdentity: profile))
        #expect(try LosslessJSONValue(parsing: original) == value)
        #expect(result.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
        return result
    }

    private func finding(_ field: String, in evidence: RequiredBindingProfileEvidence) throws -> RequiredBindingProfileEvidence.Finding {
        try #require(evidence.findings.first { $0.field == field })
    }

    @Test
    func primitiveCodeAndOriginalRuleFingerprint() throws {
        let allowed = try evidence(#"{"resourceType":"Observation","status":"final"}"#)
        let status = try finding("status", in: allowed)
        #expect(status.ruleID == 958)
        #expect(status.fingerprint == "461e2aa1bd2ada0235024f97b1e626e5d38d829ce12e817ddd432ee46153dc62")
        #expect(status.occurrences.map(\.membership) == [.member])
        #expect(allowed.unresolvedRuleIDs.contains(1176)) // Absent optional binding has no observed occurrence.
        let forbidden = try evidence(#"{"resourceType":"Observation","status":"Final"}"#)
        #expect(try finding("status", in: forbidden).occurrences.map(\.membership) == [.nonmember])
    }

    @Test
    func exactDataAbsentReasonAndTranslationCodings() throws {
        let result = try evidence("""
            {"resourceType":"Observation","status":"final","dataAbsentReason":{"coding":[
              {"system":"urn:foreign","code":"unknown"},
              {"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"2.0.0"},
              {"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"4.0.1"},
              {"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"9"}
            ]}}
            """)
        let binding = try finding("dataAbsentReason", in: result)
        let occurrence = try #require(binding.occurrences.first)
        #expect(binding.ruleID == 1176)
        #expect(binding.fingerprint == "bc6b0af658ef50e72faf95bc6b257dca3ba7c42575dd7697b49ad65f22886f75")
        #expect(occurrence.membership == .member)
        #expect(occurrence.matchingCodingIndices == [1, 2])
        #expect(occurrence.unresolvedCodingIndices == [3])
    }

    @Test(arguments: ["urn:foreign", "http://terminology.hl7.org/CodeSystem/Data-Absent-Reason"])
    func foreignSystemNeverMatchesKnownCode(system: String) throws {
        let result = try evidence("""
            {"resourceType":"Observation","status":"final","dataAbsentReason":{"coding":[{"system":"\(system)","code":"unknown"}]}}
            """)
        #expect(try finding("dataAbsentReason", in: result).occurrences.map(\.membership) == [.nonmember])
    }

    @Test
    func unknownVersionAndPrimitiveCompanionsRemainUnresolved() throws {
        let result = try evidence("""
            {"resourceType":"Observation","status":"unknown","_status":{"extension":[{"url":"urn:unknown"}]},
             "dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"9"}]}}
            """)
        #expect(result.findings.allSatisfy { $0.field != "status" })
        #expect(result.unresolvedRuleIDs.contains(958))
        #expect(try finding("dataAbsentReason", in: result).occurrences.map(\.membership) == [.unresolved])
        #expect(result.unresolvedRuleIDs.contains(1176))
    }

    @Test
    func textOnlyAndMissingCodingAreDistinguished() throws {
        let text = try evidence(#"{"resourceType":"Observation","dataAbsentReason":{"text":"unknown"}}"#)
        #expect(try finding("dataAbsentReason", in: text).occurrences.map(\.membership) == [.nonmember])
        let malformed = try evidence(#"{"resourceType":"Observation","dataAbsentReason":{"coding":[{"code":"unknown"}]}}"#)
        #expect(try finding("dataAbsentReason", in: malformed).occurrences.map(\.membership) == [.unresolved])
        let extensionOnly = try evidence(#"{"resourceType":"Observation","dataAbsentReason":{"extension":[{"url":"urn:unknown"}]}}"#)
        #expect(try finding("dataAbsentReason", in: extensionOnly).occurrences.map(\.membership) == [.unresolved])
    }

    @Test
    func everyRepeatedConceptMustContainAnAdmittedCoding() throws {
        let result = try evidence("""
            {"resourceType":"Observation","interpretation":[
              {"coding":[{"system":"urn:foreign","code":"sinusRhythm"},{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-ecg-classification","code":"sinusRhythm"}]},
              {"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-ecg-classification","code":"unknown"}]},
              {"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-ecg-classification",
                          "code":"atrialFibrillation","version":"unproved"}]}
            ]}
            """, profile: Self.ecg)
        let occurrences = try finding("interpretation", in: result).occurrences
        #expect(occurrences.map(\.index) == [0, 1, 2])
        #expect(occurrences.map(\.membership) == [.member, .nonmember, .unresolved])
        #expect(occurrences[0].matchingCodingIndices == [1])
    }

    @Test
    func repeatingPrimitiveUsesBaseWireShapeAndBindingIsNotFixedValue() throws {
        let result = try evidence(
            #"{"resourceType":"Questionnaire","subjectType":["Patient","Observation","BadResource"]}"#,
            profile: Self.questionnaire
        )
        let matches = try finding("subjectType", in: result).occurrences
        // The required resource-types binding admits Observation; a separate fixed/cardinality rule may reject it.
        #expect(matches.map(\.membership) == [.member, .member, .nonmember])
        let scalar = try evidence(#"{"resourceType":"Questionnaire","subjectType":"Patient"}"#, profile: Self.questionnaire)
        #expect(scalar.findings.allSatisfy { $0.field != "subjectType" })
    }

    @Test
    func explicitTaskStatusSubsetDoesNotAdmitAnotherCoreMember() throws {
        let allowed = try evidence(#"{"resourceType":"Task","status":"ready"}"#, profile: Self.task)
        #expect(try finding("status", in: allowed).occurrences.map(\.membership) == [.member])
        let forbidden = try evidence(#"{"resourceType":"Task","status":"in-progress"}"#, profile: Self.task)
        #expect(try finding("status", in: forbidden).occurrences.map(\.membership) == [.nonmember])
    }

    @Test
    func codingTableUsesExactUTF8AndVersionBytes() {
        let table = RequiredBindingEvaluator.Table(system: "urn:café", versions: ["é"], allowsImplicitVersion: false, codes: ["é"])
        func coding(_ system: String, _ code: String, _ version: String?) -> LosslessJSONValue {
            var object: [String: LosslessJSONValue] = ["system": .string(system), "code": .string(code)]
            if let version { object["version"] = .string(version) }
            return .object(object)
        }
        #expect(table.coding(coding("urn:café", "é", "é")) == .member)
        #expect(table.coding(coding("urn:cafe\u{301}", "é", "é")) == .nonmember)
        #expect(table.coding(coding("urn:café", "e\u{301}", "é")) == .nonmember)
        #expect(table.coding(coding("urn:café", "é", "e\u{301}")) == .unresolved)
        #expect(table.coding(coding("urn:café", "é", nil)) == .unresolved)
    }

    @Test
    func identifierUseKeepsPhysicalIndicesAndRuleIdentity() throws {
        let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
        let result = try evidence("""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"\(system)","code":"source-output"}]},"use":"usual"},
              {"type":{"coding":[{"system":"https://example.org/roles","code":"source-record"}]},"use":"wrong"},
              {"system":"https://example.org/native-healthkit-record","value":"producer-identifier"},
              {"type":{"coding":[{"system":"\(system)","code":"source-record","display":"Record"}]},"use":"official"},
              {"type":{"coding":[{"system":"\(system)","code":"source-record"}]},"use":"unknown"}
            ]}
            """)
        let record = try finding("identifier:sourceRecord.use", in: result)
        #expect(record.ruleID == 806)
        #expect(record.fingerprint == "fbb0e55d8a3d9d7347f9e3038c4c9f99cfde7ddad83f882cda4d835284ab73a7")
        #expect(record.occurrences.map(\.index) == [3, 4])
        #expect(record.occurrences.map(\.membership) == [.member, .nonmember])
        #expect(!result.unresolvedRuleIDs.contains(record.ruleID))
        #expect(try finding("identifier:sourceOutput.use", in: result).occurrences.map(\.index) == [0])
    }

    @Test
    func identifierUseDefersAmbiguityAndMalformedOrAliasedUse() throws {
        let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
        let record = #"{"system":"\#(system)","code":"source-record"}"#
        let output = #"{"system":"\#(system)","code":"source-output"}"#
        let uncertain = [
            #"{"type":{"coding":[\#(record),\#(output)]},"use":"temp"}"#,
            #"{"type":{"coding":[{"system":"\#(system)","code":"Source-output"}]},"use":"temp"}"#,
            #"{"type":{"coding":[{"system":"\#(system)","code":"ſource-output"}]},"use":"temp"}"#,
            #"{"type":{"coding":[\#(record)]},"use":"Official"}"#,
            #"{"type":{"coding":[\#(record)]},"use":true}"#,
            #"{"type":{"coding":[\#(record)]},"_use":{"id":"only"}}"#,
            #"{"type":{"coding":[\#(record)]},"use":"official","period":{"start":[]}}"#,
            #"{"type":{"coding":[\#(output)]},"use":"official","assigner":{"identifier":[]}}"#,
            #"{"type":{"coding":[\#(record)]},"use":"official","_use":{"extension":[{}]}}"#,
            #"{"type":{"coding":[\#(record)]},"modifierExtension":[]}"#,
            #"{"type":{"coding":[\#(record)]},"implicitRules":"https://example.org/rules"}"#,
            #"{"value":"no-type"}"#,
            #"{"system":"https:///invalid","value":"no-type"}"#,
            #"{"system":"https://example.org/native-healthkit-record","value":"no-type","type":null}"#
        ]
        for other in uncertain {
            let result = try evidence("""
                {"resourceType":"Observation","identifier":[{"type":{"coding":[\(record)]},"use":"official"},\(other)]}
                """)
            #expect(result.unresolvedRuleIDs.contains(806))
            #expect(!result.findings.contains { $0.ruleID == 806 })
        }
    }

    @Test
    func literalUntypedIdentifierIsUnresolvedInClosedSlicing() throws {
        let identifier = try LosslessJSONValue(parsing: Data(
            #"{"system":"https://example.org/native-healthkit-record","value":"producer-identifier"}"#.utf8
        ))
        let selection = RequiredBindingEvaluator.IdentifierSlice(
            name: "sourceRecord", closed: true, patterns: [
                .init(name: "sourceRecord", system: "https://example.org/roles", code: "source-record")
            ]
        )
        var remaining = 1_024
        if case .known = selection.select([identifier], remaining: &remaining, members: \.object) {
            Issue.record("A closed partition cannot rule out an untyped Identifier")
        }
    }

    @Test(arguments: ["", " ", "internal space", "café", String(repeating: "a", count: 257)])
    func unsupportedUntypedIdentifierIsUnresolvedInOpenSlicing(value: String) throws {
        let identifier = LosslessJSONValue.object([
            "system": .string("https://example.org/native-healthkit-record"), "value": .string(value)
        ])
        let selection = RequiredBindingEvaluator.IdentifierSlice(
            name: "sourceRecord", closed: false, patterns: [
                .init(name: "sourceRecord", system: "https://example.org/roles", code: "source-record")
            ]
        )
        var remaining = 1_024
        if case .known = selection.select([identifier], remaining: &remaining, members: \.object) {
            Issue.record("Open slicing requires evidence for the literal Identifier")
        }
    }

    @Test
    func unmatchedProfileAndUnboundedOccurrencesDefer() throws {
        let array = Array(repeating: LosslessJSONValue.string("Patient"), count: 4097)
        let written = LosslessJSONValue.object(["resourceType": .string("Questionnaire"), "subjectType": .array(array)])
        let result = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: Self.questionnaire))
        #expect(result.findings.isEmpty)
        #expect(RequiredBindingEvaluator.evaluate(written, profileIdentity: Self.mobile) == nil)
        #expect(RequiredBindingEvaluator.evaluate(written, profileIdentity: [Self.questionnaire[0], Self.questionnaire[1], "9"]) == nil)
        let blocked = LosslessJSONValue.object(["resourceType": .string("Questionnaire"), "modifierExtension": .array([])])
        #expect(RequiredBindingEvaluator.evaluate(blocked, profileIdentity: Self.questionnaire) == nil)
        for member in ["_modifierExtension", "implicitRules", "_implicitRules"] {
            let uncertain = LosslessJSONValue.object(["resourceType": .string("Questionnaire"), member: .null])
            #expect(RequiredBindingEvaluator.evaluate(uncertain, profileIdentity: Self.questionnaire) == nil)
        }
    }
}
