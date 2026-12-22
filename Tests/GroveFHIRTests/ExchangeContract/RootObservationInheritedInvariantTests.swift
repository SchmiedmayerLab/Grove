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

struct RootObservationInheritedInvariantTests {
    private static var fixture: URL? {
        ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(
                "cache/org.grovealliance.fhir.mobile#0.10.0/package/examples/Observation-GroveMobileWriterRecordIdentityExample.json"
            )
        }
    }

    private let heartRate = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/heartrate", "4.0.1"]
    private let vitalSigns = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/vitalsigns", "4.0.1"]
    private let mobile = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]

    private func rule(
        _ element: String, profile: [String], predicate: InheritedInvariantEvaluator.Predicate = .element
    ) throws -> Int {
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[profile])
        let checks = definition.fields.flatMap { GeneratedProfileValidation.inheritedInvariantFields[$0].checks }
        let matches = checks.filter {
            $0.canonicalRule.contains("\"element\":\"\(element)\"") && $0.predicate == predicate
        }
        #expect(matches.count == 1)
        return try #require(matches.first).id
    }

    private func evaluate(_ json: String, profile: [String]) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: Data(json.utf8)), profileIdentity: profile))
    }

    @Test
    func categoryAndPrimaryCodingPreserveRepeatedPhysicalIndices() throws {
        let category = try rule("Observation.category:VSCat.coding.code", profile: heartRate)
        let primary = try rule("Observation.code.coding:HeartRateCode.code", profile: heartRate)
        let extensionRule = try rule("Observation.code.coding:HeartRateCode.extension", profile: heartRate, predicate: .extensionXOR)
        let result = try evaluate(
            #"""
            {"resourceType":"Observation","category":[
              {"coding":[{"system":"https://example.org/category","code":"other"}]},
              {"coding":[{"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"vital-signs"}]},
              {"coding":[{"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"vital-signs"}],
               "extension":[{"url":"https://example.org/extra","valueCode":"yes"}]}],
             "code":{"coding":[{"system":"http://loinc.org","code":"other"},
              {"system":"http://loinc.org","code":"8867-4","extension":[{"url":"https://example.org/no-value"}]},
              {"system":"http://loinc.org","code":"8867-4","extension":[{"url":"https://example.org/yes","valueCode":"yes"}]}]}}
            """#,
            profile: heartRate
        )
        #expect(result.invariantFindings.filter { $0.rule.id == category }.map(\.occurrenceIndices) == [[1, 0, 0], [2, 0, 0]])
        #expect(result.invariantFindings.filter { $0.rule.id == primary }.map(\.occurrenceIndices) == [[0, 1, 0], [0, 2, 0]])
        let extensions = result.invariantFindings.filter { $0.rule.id == extensionRule }
        #expect(extensions.map(\.occurrenceIndices) == [[0, 1, 0], [0, 2, 0]])
        #expect(extensions.map(\.passed) == [false, true])
    }

    @Test
    func ambiguousDiscriminatorsDeferAndNonmatchingSiblingIsNotApplicable() throws {
        let category = try rule("Observation.category:VSCat", profile: heartRate)
        let primary = try rule("Observation.code.coding:HeartRateCode", profile: heartRate)
        let malformed = try evaluate(
            #"""
            {"resourceType":"Observation","category":[{"coding":[
              {"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"vital-signs"},
              {"system":"https://example.org/category","code":"other"}]}],
             "code":{"coding":[{"system":"http://loinc.org","code":"8867-4","_code":{"id":"ambiguous"}}]}}
            """#,
            profile: heartRate
        )
        #expect(malformed.unresolvedRuleIDs.contains(category))
        #expect(malformed.unresolvedRuleIDs.contains(primary))
        #expect(!malformed.invariantFindings.contains { $0.rule.id == category || $0.rule.id == primary })
        let malformedExtension = try evaluate(
            #"{"resourceType":"Observation","code":{"coding":[{"system":"http://loinc.org","code":"8867-4"},{"system":"other","code":"other","extension":[null]}]}}"#,
            profile: heartRate
        )
        #expect(malformedExtension.unresolvedRuleIDs.contains(primary))
        #expect(!malformedExtension.invariantFindings.contains { $0.rule.id == primary })
        let nonmatching = try evaluate(
            #"""
            {"resourceType":"Observation","category":[{"coding":[{"system":"https://example.org","code":"other"}]}],\#
            "code":{"coding":[{"system":"http://loinc.org","code":"other"}]}}
            """#,
            profile: heartRate
        )
        #expect(nonmatching.notApplicableRuleIDs.contains(category))
        #expect(nonmatching.notApplicableRuleIDs.contains(primary))
    }

    @Test
    func unsupportedSystemRepresentationDefersBothLiteralSlices() throws {
        let category = try rule("Observation.category:VSCat", profile: heartRate)
        let primary = try rule("Observation.code.coding:HeartRateCode", profile: heartRate)
        for system in ["bad uri", "https://bad host", "/relative", "http://", "https://example.org/%ZZ", "urn:oid:1.2.3"] {
            for includeMatching in [false, true] {
                let categoryMatch = includeMatching
                    ? #"{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"vital-signs"}]},"# : ""
                let primaryMatch = includeMatching ? #"{"system":"http://loinc.org","code":"8867-4"},"# : ""
                let result = try evaluate(
                    """
                    {"resourceType":"Observation","category":[\(categoryMatch){"coding":[{"system":"\(system)","code":"vital-signs"}]}],
                     "code":{"coding":[\(primaryMatch){"system":"\(system)","code":"8867-4"}]}}
                    """,
                    profile: heartRate
                )
                for ruleID in [category, primary] {
                    #expect(result.unresolvedRuleIDs.contains(ruleID))
                    #expect(!result.notApplicableRuleIDs.contains(ruleID))
                    #expect(!result.invariantFindings.contains { $0.rule.id == ruleID })
                }
            }
        }
    }

    @Test
    func quantityChildrenRequireSupportedChoiceAndActualPrimitiveOccurrences() throws {
        for profile in [mobile, heartRate] {
            let prefix = profile == mobile ? "Observation.value[x]" : "Observation.value[x]:valueQuantity"
            let value = try rule(prefix + ".value", profile: profile)
            let unit = try rule(prefix + ".unit", profile: profile)
            let extensionRule = try rule(prefix + ".extension", profile: profile, predicate: .extensionXOR)
            let result = try evaluate(
                #"{"resourceType":"Observation","valueQuantity":{"_value":{"id":"only"},"unit":"beats/minute","extension":[{"url":"https://example.org/empty"}]}}"#,
                profile: profile
            )
            #expect(result.invariantFindings.first { $0.rule.id == value }?.passed == false)
            #expect(result.invariantFindings.first { $0.rule.id == unit }?.passed == true)
            #expect(result.invariantFindings.first { $0.rule.id == extensionRule }?.passed == false)
            let absent = try evaluate(#"{"resourceType":"Observation","valueQuantity":{"value":72}}"#, profile: profile)
            #expect(absent.notApplicableRuleIDs.contains(unit))
            let wrong = try evaluate(#"{"resourceType":"Observation","valueString":"other"}"#, profile: profile)
            #expect(wrong.unresolvedRuleIDs.contains(value))
            #expect(!wrong.invariantFindings.contains { $0.rule.id == value })
        }
    }

    @Test(.enabled(
        if: RootObservationInheritedInvariantTests.fixture.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "Requires the pinned guide package example"
    ))
    func exactGuideWriterBytesProveHeartRateCategoryCodingAndQuantity() throws {
        let bytes = try Data(contentsOf: #require(Self.fixture))
        #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            == "285451359d50f138699e9a7183b9526809008e1c4c5301efb73fd8e779ea49a4")
        let root = try LosslessJSONValue(parsing: bytes)
        for (profile, elements) in [
            (vitalSigns, ["Observation.category:VSCat.coding.code"]),
            (heartRate, [
                "Observation.category:VSCat.coding.code",
                "Observation.code.coding:HeartRateCode.code",
                "Observation.value[x]:valueQuantity.value"
            ]),
            (mobile, ["Observation.value[x].value", "Observation.value[x].system", "Observation.value[x].code"])
        ] {
            let result = try #require(StructuralRuleEvaluator.evaluate(root, profileIdentity: profile))
            for element in elements {
                let id = try rule(element, profile: profile)
                let findings = result.invariantFindings.filter { $0.rule.id == id }
                #expect(findings.count == 1)
                #expect(findings.first?.passed == true)
            }
        }
    }
}
