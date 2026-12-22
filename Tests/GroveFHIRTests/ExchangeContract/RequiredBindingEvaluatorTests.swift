//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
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
        #expect(!result.complete)
        #expect(result.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
        return result
    }

    private func finding(_ field: String, in evidence: RequiredBindingProfileEvidence) throws -> RequiredBindingProfileEvidence.Finding {
        try #require(evidence.findings.first { $0.field == field })
    }

    private func expectTable(_ index: Int, system: String, code: String) throws {
        let tables = GeneratedProfileValidation.requiredBindingTables
        try #require(tables.indices.contains(index))
        #expect(tables[index].coding(.object(["system": .string(system), "code": .string(code)])) == .member)
        #expect(tables[index].coding(.object(["system": .string("urn:test:other-system"), "code": .string(code)])) == .nonmember)
    }

    @Test
    func primitiveCodeAndOriginalRuleFingerprint() throws {
        let allowed = try evidence(#"{"resourceType":"Observation","status":"final"}"#)
        let status = try finding("status", in: allowed)
        #expect(status.ruleID == 958)
        #expect(status.fingerprint == "461e2aa1bd2ada0235024f97b1e626e5d38d829ce12e817ddd432ee46153dc62")
        #expect(status.occurrences.map(\.membership) == [.member])
        #expect(allowed.outcome == .indeterminate)
        #expect(!allowed.unresolvedRuleIDs.contains(1176))
        #expect(allowed.notApplicableRuleIDs.contains(1176)) // Exact optional binding absence is established.
        let forbidden = try evidence(#"{"resourceType":"Observation","status":"Final"}"#)
        #expect(try finding("status", in: forbidden).occurrences.map(\.membership) == [.nonmember])
        #expect(forbidden.outcome == .invalid)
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
        #expect(result.outcome == .indeterminate)
    }

    @Test(arguments: ["urn:foreign", "http://terminology.hl7.org/CodeSystem/Data-Absent-Reason"])
    func foreignSystemNeverMatchesKnownCode(system: String) throws {
        let result = try evidence("""
            {"resourceType":"Observation","status":"final","dataAbsentReason":{"coding":[{"system":"\(system)","code":"unknown"}]}}
            """)
        #expect(try finding("dataAbsentReason", in: result).occurrences.map(\.membership) == [.nonmember])
        #expect(result.outcome == .invalid)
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
        #expect(result.outcome == .indeterminate)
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
        #expect(result.outcome == .invalid)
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
    func identifierUseUsesExactSliceAndOriginalArrayIndex() throws {
        let result = try evidence("""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]},"use":"usual"},
              {"type":{"coding":[{"system":"https://example.org/foreign","code":"source-record"}]},"use":"wrong"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record","display":"Record"}]},"use":"official"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},"use":"Official"}
            ]}
            """)
        let record = try finding("identifier:sourceRecord.use", in: result)
        #expect(record.ruleID == 806)
        #expect(record.fingerprint == "fbb0e55d8a3d9d7347f9e3038c4c9f99cfde7ddad83f882cda4d835284ab73a7")
        #expect(record.occurrences.map(\.index) == [2, 3])
        #expect(record.occurrences.map(\.membership) == [.member, .nonmember])
        #expect(try finding("identifier:sourceOutput.use", in: result).occurrences.map(\.index) == [0])
        #expect(result.outcome == .invalid)
    }

    @Test
    func identifierUseAmbiguousAndUnprovedOccurrencesDefer() throws {
        let result = try evidence("""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[
                {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"},
                {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}
              ]},"use":"wrong"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record","_code":{"extension":[{"url":"urn:x"}]}}]},"use":"wrong"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},"use":"wrong","_use":{"extension":[{"url":"urn:x"}]}},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},"use":"temp"}
            ]}
            """)
        let record = try finding("identifier:sourceRecord.use", in: result)
        #expect(record.occurrences.map(\.index) == [2, 3])
        #expect(record.occurrences.map(\.membership) == [.unresolved, .member])
        #expect(result.unresolvedRuleIDs.contains(806))
        #expect(result.unresolvedRuleIDs.contains(859))
        // Ambiguous slice selection cannot hide a nonmember of the aggregate binding.
        let aggregate = try finding("identifier.use", in: result)
        #expect(aggregate.occurrences.map(\.index) == [0, 1, 2, 3])
        #expect(aggregate.occurrences.map(\.membership) == [.nonmember, .nonmember, .unresolved, .member])
        #expect(result.outcome == .invalid)
        let malformed = try evidence(#"{"resourceType":"Observation","identifier":{}}"#)
        #expect(malformed.findings.allSatisfy { !$0.field.hasPrefix("identifier:") })
        #expect(malformed.unresolvedRuleIDs.contains(806))
    }

    @Test
    func aggregateIdentifierUseIncludesOpenSliceAndProvesAbsence() throws {
        let result = try evidence("""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},"use":"usual"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]},"value":"without-use"},
              {"type":{"coding":[{"system":"https://example.org/other","code":"unmatched"}]},"use":"invalid"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},"_use":{"extension":[{"url":"urn:x"}]}}
            ]}
            """)
        let aggregate = try finding("identifier.use", in: result)
        #expect(aggregate.ruleID == 754)
        #expect(aggregate.fingerprint == "0a338db1513fb31213f29116ad7c57366b0b647528c011224d3336336888342d")
        try expectTable(aggregate.tableIndex, system: "http://hl7.org/fhir/identifier-use", code: "usual")
        #expect(aggregate.occurrences.map(\.index) == [0, 2, 3])
        #expect(aggregate.occurrences.map(\.membership) == [.member, .nonmember, .unresolved])
        #expect(try finding("identifier:sourceRecord.use", in: result).occurrences.map(\.index) == [0, 3])
        #expect(result.notApplicableRuleIDs.contains(859))
        #expect(result.notApplicableRuleIDs.contains(912))
        #expect(result.unresolvedRuleIDs.contains(754))
        #expect(result.outcome == .invalid)
    }

    @Test
    func identifierAbsenceRequiresCompleteLiteralOccurrenceProof() throws {
        let absent = try evidence("""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},"value":"one"}
            ]}
            """)
        for id in [754, 806, 859, 912] {
            #expect(absent.notApplicableRuleIDs.contains(id))
            #expect(!absent.unresolvedRuleIDs.contains(id))
        }
        let ambiguous = try evidence("""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"urn:foreign","code":"one"},{"system":"urn:foreign","code":"two"}]},"value":"one"}
            ]}
            """)
        #expect(ambiguous.notApplicableRuleIDs.contains(754))
        #expect(!ambiguous.notApplicableRuleIDs.contains(806))
        #expect(ambiguous.unresolvedRuleIDs.contains(806))
        let malformed = try evidence(#"{"resourceType":"Observation","identifier":[null]}"#)
        #expect(!malformed.notApplicableRuleIDs.contains(754))
        #expect(malformed.unresolvedRuleIDs.contains(754))
    }

    @Test
    func componentDataAbsentReasonUsesPhysicalOccurrenceAndExactMembership() throws {
        let profile = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
            "0.10.0"
        ]
        let result = try evidence("""
            {"resourceType":"Observation","component":[
              {"code":{"text":"first"},"dataAbsentReason":{"coding":[
                {"system":"urn:foreign","code":"unknown"},
                {"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"4.0.1"}
              ]}},
              {"code":{"text":"second"},"valueString":"present"},
              {"code":{"text":"third"},"dataAbsentReason":{"coding":[
                {"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"Unknown"}
              ]}},
              {"code":{"text":"fourth"},"dataAbsentReason":{"coding":[
                {"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"9"}
              ]}}
            ]}
            """, profile: profile)
        let rule = try finding("component.dataAbsentReason", in: result)
        #expect(rule.ruleID == 1326)
        #expect(rule.fingerprint == "2132b8393ff555a0c0b7f2f54651117717c9aafab502798eacb21e02f066f154")
        try expectTable(rule.tableIndex, system: "http://terminology.hl7.org/CodeSystem/data-absent-reason", code: "unknown")
        #expect(rule.occurrences.map(\.index) == [0, 2, 3])
        #expect(rule.occurrences.map(\.membership) == [.member, .nonmember, .unresolved])
        #expect(rule.occurrences[0].matchingCodingIndices == [1])
        #expect(rule.occurrences[2].unresolvedCodingIndices == [0])
        #expect(result.unresolvedRuleIDs.contains(1326))
        #expect(result.outcome == .invalid)
    }

    @Test
    func componentDataAbsentReasonDoesNotClaimAmbiguousOccurrences() throws {
        let profile = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
            "0.10.0"
        ]
        let result = try evidence("""
            {"resourceType":"Observation","component":[
              {"code":{"text":"one"},"modifierExtension":[{"url":"urn:unknown"}],"dataAbsentReason":{"text":"bad"}},
              {"code":{"text":"two"},"_dataAbsentReason":{"extension":[{"url":"urn:unknown"}]},"dataAbsentReason":{"text":"bad"}},
              {"resourceType":"Observation","dataAbsentReason":{"text":"bad"}},
              {"code":{"text":"four"},"dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"not-performed"}]}}
            ]}
            """, profile: profile)
        let found = try finding("component.dataAbsentReason", in: result)
        #expect(found.occurrences.map(\.index) == [3])
        #expect(found.occurrences.map(\.membership) == [.member])
        #expect(result.unresolvedRuleIDs.contains(1326))
        #expect(result.outcome == .indeterminate)

        for malformed in [
            #"{"resourceType":"Observation","component":{"dataAbsentReason":{"text":"bad"}}}"#,
            #"{"resourceType":"Observation","component":[null]}"#,
            #"{"resourceType":"Observation","_component":{"extension":[{"url":"urn:unknown"}]},"component":[{"dataAbsentReason":{"text":"bad"}}]}"#
        ] {
            let evidence = try evidence(malformed, profile: profile)
            #expect(evidence.findings.allSatisfy { $0.field != "component.dataAbsentReason" })
            #expect(evidence.unresolvedRuleIDs.contains(1326))
        }
        let slicedProfile = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-apple-exercise-time",
            "0.10.0"
        ]
        let sliced = try evidence(#"{"resourceType":"Observation","component":[{"dataAbsentReason":{"text":"bad"}}]}"#, profile: slicedProfile)
        #expect(sliced.findings.allSatisfy { $0.field != "component.dataAbsentReason" })
        #expect(sliced.unresolvedRuleIDs.contains(1326))
    }

    @Test
    func slicedComponentAbsenceUsesOpenPartitionAndPhysicalIndices() throws {
        let profile = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-high-heart-rate-notification",
            "0.10.0"
        ]
        let motion = #"{"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key","code":"HKMetadataKeyHeartRateMotionContext"}]}"#
        let threshold = #"{"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-measurement","code":"high-heart-rate-threshold"}]}"#
        let other = #"{"coding":[{"system":"https://example.org/other","code":"other"}]}"#
        let member = #"{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"2.0.0"}]}"#
        let nonmember = #"{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"Unknown"}]}"#
        let unknown = #"{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown","version":"9"}]}"#
        let result = try evidence("""
            {"resourceType":"Observation","component":[
              {"code":\(motion),"valueCodeableConcept":{"text":"motion"}},
              {"code":\(threshold),"dataAbsentReason":\(member)},
              {"code":\(other),"valueQuantity":{"value":1}},
              {"code":\(other),"dataAbsentReason":\(nonmember)},
              {"code":\(other),"dataAbsentReason":\(unknown)}
            ]}
            """, profile: profile)
        let found = try finding("component.dataAbsentReason", in: result)
        #expect(found.ruleID == 1326)
        try expectTable(found.tableIndex, system: "http://terminology.hl7.org/CodeSystem/data-absent-reason", code: "unknown")
        #expect(found.occurrences.map(\.index) == [1, 3, 4])
        #expect(found.occurrences.map(\.membership) == [.member, .nonmember, .unresolved])
        #expect(result.unresolvedRuleIDs.contains(1326))
        #expect(!result.notApplicableRuleIDs.contains(1326))
        #expect(result.outcome == .invalid)
        let absent = try evidence("""
            {"resourceType":"Observation","component":[{"code":\(motion)},{"code":\(threshold)},{"code":\(other)}]}
            """, profile: profile)
        #expect(absent.notApplicableRuleIDs.contains(1326))
        #expect(!absent.unresolvedRuleIDs.contains(1326))
        let prohibited = try evidence("""
            {"resourceType":"Observation","component":[{"code":\(motion),"dataAbsentReason":\(member)},{"code":\(other),"dataAbsentReason":\(nonmember)}]}
            """, profile: profile)
        #expect(try finding("component.dataAbsentReason", in: prohibited).occurrences.map(\.index) == [1])
        #expect(prohibited.unresolvedRuleIDs.contains(1326))
        #expect(!prohibited.notApplicableRuleIDs.contains(1326))
    }

    @Test
    func slicedComponentAbsenceDefersMalformedOpenRemainderAndKeepsValidSiblings() throws {
        let profile = Self.ecg
        let member = #"{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown"}]}"#
        for system in ["not a URI", "https://bad host", "/relative", "https://example.org/%ZZ", "urn:oid:1.2.3"] {
            for reason in ["", ",\"dataAbsentReason\":\(member)"] {
                let result = try evidence("""
                    {"resourceType":"Observation","component":[
                      {"code":{"coding":[{"system":"\(system)","code":"other"}]}\(reason)},
                      {"code":{"coding":[{"system":"urn:iso:std:iso:11073:10101","code":"131329"}]}},
                      {"code":{"coding":[{"system":"http://example.org/other","code":"other"}]},"dataAbsentReason":\(member)}
                    ]}
                    """, profile: profile)
                let finding = try finding("component.dataAbsentReason", in: result)
                #expect(finding.occurrences.map(\.index) == [2])
                #expect(finding.occurrences.map(\.membership) == [.member])
                #expect(result.unresolvedRuleIDs.contains(1326))
                #expect(!result.notApplicableRuleIDs.contains(1326))
            }
        }
        let iso = try evidence("""
            {"resourceType":"Observation","component":[{"code":{"coding":[{"system":"urn:iso:std:iso:11073:10101","code":"131329"}]}}]}
            """, profile: profile)
        #expect(iso.notApplicableRuleIDs.contains(1326))
        #expect(!iso.unresolvedRuleIDs.contains(1326))
        let malformedOnly = try evidence(
            #"""
            {"resourceType":"Observation",\#
            "component":[{"code":{"coding":[{"system":"not a URI","code":"other"}]}}]}
            """#,
            profile: profile
        )
        #expect(malformedOnly.unresolvedRuleIDs.contains(1326))
        #expect(!malformedOnly.notApplicableRuleIDs.contains(1326))
    }

    @Test
    func slicedComponentAbsenceDefersClosedUnmatchedAndAmbiguousSelectors() throws {
        let profile = [
            "org.grovealliance.fhir.sensorkit#0.10.0",
            "https://grovealliance.org/fhir/sensorkit/StructureDefinition/sensorkit-accelerometer-observation",
            "0.10.0"
        ]
        let system = "https://grovealliance.org/fhir/sensorkit/CodeSystem/sensorkit-concept"
        let code = """
            {"coding":[{"system":"\(system)","code":"sample-count"}]}
            """
        let absent = try evidence("""
            {"resourceType":"Observation","component":[{"code":\(code)}]}
            """, profile: profile)
        #expect(absent.notApplicableRuleIDs.contains(1326))
        #expect(!absent.unresolvedRuleIDs.contains(1326))
        for members in [
            #""code":{"coding":[{"system":"https://example.org/other","code":"other"}]}"#,
            #""code":{"text":"unknown"}"#,
            """
            "code":{"coding":[{"system":"\(system)","code":"sample-count"},{"system":"\(system)","code":"batch-count"}]}
            """,
            """
            "code":\(code),"dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown"}]}
            """,
            """
            "code":\(code),"_dataAbsentReason":{"id":"unknown"}
            """
        ] {
            let result = try evidence("""
                {"resourceType":"Observation","component":[{\(members)}]}
                """, profile: profile)
            #expect(result.findings.allSatisfy { $0.ruleID != 1326 })
            #expect(result.unresolvedRuleIDs.contains(1326))
            #expect(!result.notApplicableRuleIDs.contains(1326))
        }
    }

    @Test
    func slicedComponentAbsenceUsesNamedMobileBloodPressureSlices() throws {
        let profile = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-blood-pressure",
            "0.10.0"
        ]
        let result = try evidence("""
            {"resourceType":"Observation","component":[
              {"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]},"dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"not-performed"}]}},
              {"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},"valueQuantity":{"value":76}}
            ]}
            """, profile: profile)
        let found = try finding("component.dataAbsentReason", in: result)
        #expect(found.ruleID == 1326)
        try expectTable(found.tableIndex, system: "http://terminology.hl7.org/CodeSystem/data-absent-reason", code: "unknown")
        #expect(found.occurrences.map(\.index) == [0])
        #expect(found.occurrences.map(\.membership) == [.member])
        #expect(!result.unresolvedRuleIDs.contains(1326))
        #expect(!result.notApplicableRuleIDs.contains(1326))
    }

    @Test
    func motionContextBindsSelectedTypedValueAtPhysicalIndex() throws {
        let profile = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-apple-exercise-time",
            "0.10.0"
        ]
        let metadata = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key"
        let motion = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context"
        let role = #"{"coding":[{"system":"\#(metadata)","code":"HKMetadataKeyHeartRateMotionContext"}]}"#
        let result = try evidence("""
            {"resourceType":"Observation","component":[
              {"code":{"coding":[{"system":"https://example.org/other","code":"HKMetadataKeyHeartRateMotionContext"}]},"valueCodeableConcept":{"text":"ignored"}},
              {"code":\(role),"valueCodeableConcept":{"coding":[{"system":"urn:translation","code":"active"},{"system":"\(motion)","code":"active","version":"0.10.0"}]}},
              {"code":\(role),"valueCodeableConcept":{"coding":[{"system":"\(motion)","code":"Active"}]}},
              {"code":\(role),"valueCodeableConcept":{"text":"bad"},"valueQuantity":{"value":1}},
              {"code":\(role),"valueCodeableConcept":{"coding":[{"system":"\(motion)","code":"sedentary","version":"9"}]}}
            ]}
            """, profile: profile)
        let finding = try finding("component:heartRateMotionContext.valueCodeableConcept", in: result)
        #expect(finding.ruleID == 2731)
        #expect(finding.fingerprint == "4b759c29623cc3e86a565e77c33abe48acc69faab89afb694633f572679b6d45")
        try expectTable(finding.tableIndex, system: "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context", code: "active")
        #expect(finding.occurrences.map(\.index) == [1, 2, 4])
        #expect(finding.occurrences.map(\.membership) == [.member, .nonmember, .unresolved])
        #expect(finding.occurrences[0].matchingCodingIndices == [1])
        #expect(result.unresolvedRuleIDs.contains(2731))
        #expect(result.outcome == .invalid)
    }

    @Test
    func motionContextDefersUnknownSelectorsAndChoiceArms() throws {
        let profile = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-apple-exercise-time",
            "0.10.0"
        ]
        let system = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key"
        let role = #"{"coding":[{"system":"\#(system)","code":"HKMetadataKeyHeartRateMotionContext"}]}"#
        let input = """
            {"resourceType":"Observation","component":[
              {"code":{"coding":[{"system":"\(system)","code":"HKMetadataKeyHeartRateMotionContext"},{"system":"urn:other","code":"other"}]},"valueCodeableConcept":{"text":"bad"}},
              {"code":\(role),"_code":{"extension":[{"url":"urn:x"}]},"valueCodeableConcept":{"text":"bad"}},
              {"code":\(role),"modifierExtension":[{"url":"urn:x"}],"valueCodeableConcept":{"text":"bad"}},
              {"code":\(role),"valueBogus":{"text":"bad"}},
              {"code":\(role),"valueCodeableConcept":{"text":"bad"},"_valueCodeableConcept":{"extension":[{"url":"urn:x"}]}},
              {"code":\(role),"valueString":"bad"}
            ]}
            """
        let result = try evidence(input, profile: profile)
        #expect(result.findings.allSatisfy { $0.field != "component:heartRateMotionContext.valueCodeableConcept" })
        #expect(result.unresolvedRuleIDs.contains(2731))
        #expect(result.outcome == .indeterminate)
    }

    @Test
    func directValueChoiceUsesOnlyExactSingletonConcept() throws {
        let profile = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-bladder-incontinence",
            "0.10.0"
        ]
        let system = "https://grovealliance.org/fhir/healthkit/CodeSystem/grove-symptom-severity"
        let accepted = try evidence("""
            {"resourceType":"Observation","valueCodeableConcept":{"coding":[
              {"system":"urn:foreign","code":"mild"},
              {"system":"\(system)","code":"mild","version":"0.10.0"}
            ]}}
            """, profile: profile)
        let field = try finding("valueCodeableConcept", in: accepted)
        #expect(field.ruleID == 12901)
        #expect(field.fingerprint == "37ef80a4a0e87e561f5c5d160e033c17f08262a9133331c0a55ba12a4b3c1f51")
        #expect(field.occurrences.map(\.index) == [0])
        #expect(field.occurrences.map(\.membership) == [.member])
        #expect(field.occurrences.first?.matchingCodingIndices == [1])
        let invalid = try evidence("""
            {"resourceType":"Observation","valueCodeableConcept":{"coding":[{"system":"\(system)","code":"Mild"}]}}
            """, profile: profile)
        #expect(try finding("valueCodeableConcept", in: invalid).occurrences.map(\.membership) == [.nonmember])
        #expect(invalid.outcome == .invalid)
        let unknown = try evidence("""
            {"resourceType":"Observation","valueCodeableConcept":{"coding":[{"system":"\(system)","code":"mild","version":"9"}]}}
            """, profile: profile)
        #expect(try finding("valueCodeableConcept", in: unknown).occurrences.map(\.membership) == [.unresolved])
    }

    @Test
    func directValueChoiceDefersCompetingOrUnprovedArms() throws {
        let profile = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-bladder-incontinence",
            "0.10.0"
        ]
        for input in [
            #"{"resourceType":"Observation","valueQuantity":{"value":1}}"#,
            #"{"resourceType":"Observation","valueCodeableConcept":{"text":"bad"},"valueString":"other"}"#,
            #"{"resourceType":"Observation","valueCodeableConcept":{"text":"bad"},"valueUnknown":"other"}"#,
            #"{"resourceType":"Observation","valueCodeableConcept":{"text":"bad"},"_valueCodeableConcept":{"extension":[{"url":"urn:x"}]}}"#,
            #"{"resourceType":"Observation","valueCodeableConcept":[{"text":"bad"}]}"#,
            #"{"resourceType":"Observation","valueCodeableConcept":{"modifierExtension":[{"url":"urn:x"}],"text":"bad"}}"#
        ] {
            let result = try evidence(input, profile: profile)
            #expect(result.findings.allSatisfy { $0.field != "valueCodeableConcept" })
            #expect(result.unresolvedRuleIDs.contains(12901))
            #expect(result.outcome == .indeterminate)
        }
    }

    @Test
    func quantityComparatorBindingAccountsForAbsentAndWrittenComparator() throws {
        let profile = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/heartrate", "4.0.1"]
        let absent = try evidence(#"{"resourceType":"Observation","valueQuantity":{"value":72}}"#, profile: profile)
        #expect(absent.notApplicableRuleIDs.contains(27693))
        let present = try evidence(#"{"resourceType":"Observation","valueQuantity":{"value":72,"comparator":"<="}}"#, profile: profile)
        let found = try finding("valueQuantity.comparator", in: present)
        #expect(found.ruleID == 27693)
        try expectTable(found.tableIndex, system: "http://hl7.org/fhir/quantity-comparator", code: "<=")
        #expect(found.occurrences.map(\.membership) == [.member])
        let negative = try evidence(#"{"resourceType":"Observation","valueQuantity":{"value":72,"comparator":"="}}"#, profile: profile)
        #expect(try finding("valueQuantity.comparator", in: negative).occurrences.map(\.membership) == [.nonmember])
        for malformed in [
            #"{"resourceType":"Observation","valueCodeableConcept":{"text":"other"}}"#,
            #"{"resourceType":"Observation","valueQuantity":{"value":72},"valueString":"other"}"#,
            #"{"resourceType":"Observation","valueQuantity":{"value":72,"_comparator":{"extension":[{"url":"urn:x"}]}}}"#
        ] {
            let unresolved = try evidence(malformed, profile: profile)
            #expect(unresolved.unresolvedRuleIDs.contains(27693))
            #expect(!unresolved.notApplicableRuleIDs.contains(27693))
        }
    }

    @Test
    func providerBindingUsesExactURLAndPrimitiveChoice() throws {
        let profile = [
            "org.grovealliance.fhir.withings#0.10.0",
            "https://grovealliance.org/fhir/withings/StructureDefinition/withings-observation",
            "0.10.0"
        ]
        let provider = "https://grovealliance.org/fhir/providers/StructureDefinition/provider"
        let source = "https://grovealliance.org/fhir/providers/StructureDefinition/provider-source-type"
        let accepted = try evidence("""
            {"resourceType":"Observation","extension":[
              {"url":"\(source)","valueCode":"withings/getmeas:11"},
              {"url":"\(provider)","valueCode":"withings"}
            ]}
            """, profile: profile)
        let found = try finding("extension:provider.valueCode", in: accepted)
        #expect(found.ruleID == 1368)
        try expectTable(found.tableIndex, system: "https://grovealliance.org/fhir/providers/CodeSystem/provider", code: "withings")
        #expect(found.occurrences.map(\.index) == [1])
        #expect(found.occurrences.map(\.membership) == [.member])
        let invalid = try evidence("""
            {"resourceType":"Observation","extension":[{"url":"\(provider)","valueCode":"Withings"}]}
            """, profile: profile)
        #expect(try finding("extension:provider.valueCode", in: invalid).occurrences.map(\.membership) == [.nonmember])
        for members in [
            #""valueString":"withings""#,
            #""valueCode":"withings","valueString":"other""#,
            #""valueCode":"withings","_valueCode":{"extension":[{"url":"urn:x"}]}"#
        ] {
            let unknown = try evidence("""
                {"resourceType":"Observation","extension":[{"url":"\(provider)",\(members)}]}
                """, profile: profile)
            #expect(unknown.unresolvedRuleIDs.contains(1368))
            #expect(!unknown.notApplicableRuleIDs.contains(1368))
        }
    }

    @Test
    func sourceTypeEvidenceBelongsToSelectedExtensionProfile() throws {
        let base = "https://grovealliance.org/fhir/healthkit/StructureDefinition/"
        let host = ["org.grovealliance.fhir.healthkit#0.10.0", base + "healthkit-observation", "0.10.0"]
        let url = base + "healthkit-source-type"
        let owner = [host[0], url, host[2]]
        func selected(_ extensionMembers: String) throws -> SelectedSourceTypeHostEvidence.Selection {
            let bytes = Data("""
                {"resourceType":"Observation","extension":[{"url":"https://example.org/other","valueString":"other"},{"url":"\(url)"\(extensionMembers)}]}
                """.utf8)
            let value = try LosslessJSONValue(parsing: bytes)
            return try #require(RequiredBindingEvaluator.evaluateSourceTypeExtensions(value, hostIdentity: host)?.extensions.first)
        }
        let accepted = try selected(#", "valueCode":"HKQuantityTypeIdentifierHeartRate""#)
        #expect(accepted.hostIdentity == host)
        #expect(accepted.evidence.identity == owner)
        #expect(!accepted.evidence.complete)
        let found = try finding("valueCode", in: accepted.evidence)
        #expect(found.ruleID == 14823)
        #expect(found.fingerprint == "eb1bf54a9cc5f8d6d6e92f82ad90b8be0a6aa37d9fb856a8061c1546039ff48b")
        try expectTable(found.tableIndex, system: "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-source-type", code: "HKQuantityTypeIdentifierHeartRate")
        #expect(found.occurrences.map(\.index) == [1])
        #expect(found.occurrences.map(\.membership) == [.member])
        let rejected = try selected(#", "valueCode":"hkQuantityTypeIdentifierHeartRate""#)
        #expect(try finding("valueCode", in: rejected.evidence).occurrences.map(\.membership) == [.nonmember])
        for members in [
            "", #", "valueString":"HKQuantityTypeIdentifierHeartRate""#,
            #", "valueCode":"HKQuantityTypeIdentifierHeartRate","valueString":"other""#,
            #", "valueCode":"HKQuantityTypeIdentifierHeartRate","_valueCode":{"id":"x"}"#
        ] {
            let unknown = try selected(members).evidence
            #expect(unknown.unresolvedRuleIDs.contains(14823))
            #expect(!unknown.notApplicableRuleIDs.contains(14823))
        }
        let ambiguous = try LosslessJSONValue(parsing: Data("""
            {"resourceType":"Observation","extension":[{"url":"urn:unknown"},{"url":"\(url)","valueCode":"HKQuantityTypeIdentifierHeartRate"}]}
            """.utf8))
        let deferred = try #require(RequiredBindingEvaluator.evaluateSourceTypeExtensions(ambiguous, hostIdentity: host)?.extensions.first)
        #expect(deferred.evidence.unresolvedRuleIDs == [14823])
        let wrongHost = try LosslessJSONValue(parsing: Data(#"{"resourceType":"Observation"}"#.utf8))
        #expect(RequiredBindingEvaluator.evaluateSourceTypeExtensions(wrongHost, hostIdentity: Self.mobile) == nil)
        #expect(RequiredBindingEvaluator.evaluate(wrongHost, profileIdentity: owner) == nil)
        let absent = try #require(RequiredBindingEvaluator.evaluateSourceTypeExtensions(wrongHost, hostIdentity: host)?.extensions.first)
        #expect(absent.evidence.notApplicableRuleIDs == [14823])
    }

    @Test
    func providerSourceTypeEvidenceUsesItsOwnRuleAndTable() throws {
        let host = [
            "org.grovealliance.fhir.withings#0.10.0",
            "https://grovealliance.org/fhir/withings/StructureDefinition/withings-observation", "0.10.0"
        ]
        let url = "https://grovealliance.org/fhir/providers/StructureDefinition/provider-source-type"
        let bytes = Data("""
            {"resourceType":"Observation","extension":[{"url":"\(url)","valueCode":"withings/getmeas:11"}]}
            """.utf8)
        let selected = try #require(RequiredBindingEvaluator.evaluateSourceTypeExtensions(
            LosslessJSONValue(parsing: bytes), hostIdentity: host
        )?.extensions.first)
        #expect(selected.evidence.identity == ["org.grovealliance.fhir.providers#0.10.0", url, "0.10.0"])
        let result = try finding("valueCode", in: selected.evidence)
        #expect(result.ruleID == 19181)
        #expect(result.fingerprint == "700eba61524b507ebd07774fb649a899dc0fe06d130ef386482b5fcecf26111e")
        try expectTable(result.tableIndex, system: "https://grovealliance.org/fhir/providers/CodeSystem/provider-source-type", code: "withings/getmeas:11")
        #expect(result.occurrences.map(\.membership) == [.member])
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"] != nil,
        "Requires the staged original Observation spans"
    ), arguments: [
        ("heart-rate", "103c8b1de6e3c15a61161f500a7f52fa1c7616562b16f6ac0f2f71d7462cb2c2", "withings/getmeas:11", "withings/getmeas:9+10"),
        ("blood-pressure", "ee66a7f9af05975b4884d76e8c5f49631e82a42239b6e31779186212eac3717c", "withings/getmeas:9+10", "withings/getmeas:11")
    ])
    func exactWithingsObservationSourceTypeBinding(
        measurement: String, sha256: String, sourceCode: String, swappedCode: String
    ) throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"])
        let file = URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent("withings-serving-\(measurement).json.observation")
        let bytes = try Data(contentsOf: file)
        try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == sha256)

        let host = [
            "org.grovealliance.fhir.withings#0.10.0",
            "https://grovealliance.org/fhir/withings/StructureDefinition/withings-observation", "0.10.0"
        ]
        let inspection = try ObservationProfileInspection.inspect(bytes)
        #expect(inspection.direct.contains(host))
        #expect(inspection.result.outcome == .indeterminate)
        let url = "https://grovealliance.org/fhir/providers/StructureDefinition/provider-source-type"
        let ruleID = 19181
        func selected(_ observation: LosslessJSONValue) throws -> RequiredBindingProfileEvidence {
            let result = try #require(RequiredBindingEvaluator.evaluateSourceTypeExtensions(observation, hostIdentity: host))
            try #require(result.extensions.count == 1)
            let selection = try #require(result.extensions.first)
            #expect(selection.hostIdentity == host)
            #expect(selection.url == url)
            #expect(selection.evidence.identity == ["org.grovealliance.fhir.providers#0.10.0", url, "0.10.0"])
            #expect(selection.evidence.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
            return selection.evidence
        }

        let original = try LosslessJSONValue(parsing: bytes)
        let accepted = try selected(original)
        let binding = try finding("valueCode", in: accepted)
        #expect(binding.ruleID == ruleID)
        #expect(binding.fingerprint == "700eba61524b507ebd07774fb649a899dc0fe06d130ef386482b5fcecf26111e")
        #expect(binding.occurrences.map(\.index) == [1])
        #expect(binding.occurrences.map(\.membership) == [.member])
        #expect(accepted.unresolvedRuleIDs.isEmpty)
        #expect(accepted.notApplicableRuleIDs.isEmpty)

        var root = try #require(original.object)
        var extensions = try #require(root["extension"]?.array)
        try #require(extensions.indices.contains(1))
        var source = try #require(extensions[1].object)
        try #require(source["url"]?.string == url && source["valueCode"]?.string == sourceCode)
        func replacingSource(with replacement: [String: LosslessJSONValue]) -> LosslessJSONValue {
            var updated = root
            var updatedExtensions = extensions
            updatedExtensions[1] = .object(replacement)
            updated["extension"] = .array(updatedExtensions)
            return .object(updated)
        }

        source["valueCode"] = .string(swappedCode)
        let swapped = replacingSource(with: source)
        #expect(try finding("valueCode", in: selected(swapped)).occurrences.map(\.membership) == [.member])
        let swappedInspection = try ObservationProfileInspection.inspect(swapped.canonicalBytes())
        #expect(swappedInspection.result.outcome != .valid)
        if measurement == "blood-pressure" {
            let result = WearableProfileValidator.validate(observationJSON: swapped.canonicalBytes())
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.source-dispatch" })
        }

        source["valueCode"] = .string("never-admitted-source-type")
        let unknown = try finding("valueCode", in: selected(replacingSource(with: source)))
        #expect(unknown.occurrences.map(\.index) == [1])
        #expect(unknown.occurrences.map(\.membership) == [.nonmember])

        source["valueCode"] = .string(sourceCode)
        source["valueString"] = .string("competing choice")
        let ambiguous = try selected(replacingSource(with: source))
        #expect(ambiguous.findings.isEmpty)
        #expect(ambiguous.unresolvedRuleIDs == [ruleID])
        #expect(ambiguous.notApplicableRuleIDs.isEmpty)

        extensions.remove(at: 1)
        root["extension"] = .array(extensions)
        let absent = try selected(.object(root))
        #expect(absent.findings.isEmpty)
        #expect(absent.unresolvedRuleIDs.isEmpty)
        #expect(absent.notApplicableRuleIDs == [ruleID])
    }

    @Test
    func ucumApplicabilityDoesNotResolvePresentQuantityOrCodeableConcept() throws {
        for canonical in ["heartrate", "vitalsigns"] {
            let profile = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/" + canonical, "4.0.1"]
            let present = try evidence(
                #"""
                {"resourceType":"Observation",\#
                "component":[{"code":{"text":"empty"}},{"valueQuantity":{"value":72}},{"valueCodeableConcept":{"text":"motion"}}]}
                """#,
                profile: profile
            )
            let choice = try #require(present.choiceApplicability.first)
            #expect(choice.ruleID == 27282)
            #expect(choice.occurrences.map(\.index) == [1, 2])
            #expect(choice.occurrences.map(\.type) == ["Quantity", "CodeableConcept"])
            #expect(!choice.unresolved)
            #expect(present.unresolvedRuleIDs.contains(27282))
            #expect(!present.notApplicableRuleIDs.contains(27282))
            for absent in [#"{"resourceType":"Observation"}"#, #"{"resourceType":"Observation","component":[{"code":{"text":"empty"}}]}"#] {
                let result = try evidence(absent, profile: profile)
                #expect(result.notApplicableRuleIDs.contains(27282))
                #expect(!result.unresolvedRuleIDs.contains(27282))
            }
            for unknown in [
                #"{"resourceType":"Observation","component":[{"valueString":"other"}]}"#,
                #"{"resourceType":"Observation","component":[{"valueUnknown":"other"}]}"#,
                #"{"resourceType":"Observation","component":[{"valueQuantity":{"value":72},"valueCodeableConcept":{"text":"motion"}}]}"#,
                #"{"resourceType":"Observation","component":[{"_valueQuantity":{"id":"x"}}]}"#,
                #"{"resourceType":"Observation","component":[null]}"#
            ] {
                let result = try evidence(unknown, profile: profile)
                #expect(result.choiceApplicability.first?.unresolved == true)
                #expect(result.unresolvedRuleIDs.contains(27282))
                #expect(!result.notApplicableRuleIDs.contains(27282))
            }
        }
    }

    @Test
    func unmatchedProfileAndUnboundedOccurrencesDefer() throws {
        let array = Array(repeating: LosslessJSONValue.string("Patient"), count: 4097)
        let written = LosslessJSONValue.object(["resourceType": .string("Questionnaire"), "subjectType": .array(array)])
        let result = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: Self.questionnaire))
        #expect(result.findings.isEmpty)
        #expect(result.outcome == .indeterminate)
        #expect(RequiredBindingEvaluator.evaluate(written, profileIdentity: Self.mobile) == nil)
        #expect(RequiredBindingEvaluator.evaluate(written, profileIdentity: [Self.questionnaire[0], Self.questionnaire[1], "9"]) == nil)
        let blocked = LosslessJSONValue.object(["resourceType": .string("Questionnaire"), "modifierExtension": .array([])])
        #expect(RequiredBindingEvaluator.evaluate(blocked, profileIdentity: Self.questionnaire) == nil)
    }
}
