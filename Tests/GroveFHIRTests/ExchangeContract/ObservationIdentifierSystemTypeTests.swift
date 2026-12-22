//
// This source file is part of the Grove open-source project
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

struct ObservationIdentifierSystemTypeTests {
    private let mobile = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]
    private let withings = [
        "org.grovealliance.fhir.withings#0.10.0",
        "https://grovealliance.org/fhir/withings/StructureDefinition/withings-observation",
        "0.10.0"
    ]
    private let r4HeartRate = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/heartrate", "4.0.1"]

    private func evaluate(_ bytes: Data, _ identity: [String]) throws -> StructuralProfileEvidence {
        let written = try LosslessJSONValue(parsing: bytes)
        return try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: identity))
    }

    private func checkProof(_ result: StructuralProfileEvidence, positions: [Int]) throws {
        let types = result.findings.filter { $0.rule.id == 772 }
        try #require(types.count == 1)
        let proof = try #require(types.first)
        let descriptor = try #require(GeneratedProfileValidation.observationIdentifierSystemTypes[result.identity])
        #expect(proof.rule == descriptor.rule)
        #expect(proof.passed && proof.occurrenceCount == positions.count)
        #expect(proof.selectedOccurrenceIndices == positions)
        #expect(!result.unresolvedRuleIDs.contains(772))
        #expect(!result.notApplicableRuleIDs.contains(772))
        #expect(!result.findings.contains { [825, 878].contains($0.rule.id) })
        #expect(!result.complete)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_IDENTIFIER_SYSTEM_CORPUS_DIR"] != nil))
    func originalObservationsUseExactApplicableProfiles() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_IDENTIFIER_SYSTEM_CORPUS_DIR"])
        for (name, digest, profiles, positions) in [
            ("healthkit-retained.json", "ae8dfbd3c3fe07c1bf985ec6232cd23c450acf7cddc7a5967b13013326a976f5", [mobile], [0, 1, 2]),
            ("withings-serving-heart-rate.json", "103c8b1de6e3c15a61161f500a7f52fa1c7616562b16f6ac0f2f71d7462cb2c2", [mobile, withings], [0, 1])
        ] {
            let bytes = try Data(contentsOf: URL(filePath: directory).appending(path: name))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
            let inspection = try ObservationProfileInspection.inspect(bytes)
            let selected = inspection.direct + inspection.imposed + inspection.inherited
            #expect(inspection.result.outcome == .indeterminate)
            #expect(Set(profiles).isSubset(of: Set(selected)))
            for identity in selected where GeneratedProfileValidation.structuralProfiles[identity] != nil {
                let result = try evaluate(bytes, identity)
                if profiles.contains(identity) {
                    try checkProof(result, positions: positions)
                } else {
                    #expect(!result.findings.contains { $0.rule.id == 772 })
                    #expect(!result.unresolvedRuleIDs.contains(772))
                }
            }
        }
    }

    @Test
    func missingIdentifierAccountsForSystemExactlyOnce() throws {
        let bytes = Data(#"{"resourceType":"Observation"}"#.utf8)
        let result = try evaluate(bytes, mobile)
        let systemRule = try #require(GeneratedProfileValidation.observationIdentifierSystemTypes[mobile]?.rule.id)
        #expect(systemRule == 772)

        let executed = Set(result.findings.map(\.rule.id) + result.invariantFindings.map(\.rule.id))
        let unresolved = Set(result.unresolvedRuleIDs)
        let absent = Set(result.notApplicableRuleIDs)
        #expect(result.unresolvedRuleIDs.filter { $0 == systemRule }.count == 1)
        #expect(executed.isDisjoint(with: unresolved))
        #expect(executed.isDisjoint(with: absent))
        #expect(unresolved.isDisjoint(with: absent))
        #expect(unresolved.count == result.unresolvedRuleIDs.count)
        #expect(absent.count == result.notApplicableRuleIDs.count)
        #expect(executed.count + unresolved.count + absent.count + result.unmappedRuleCount == result.effectiveRuleCount)
        #expect(!result.complete)

        let conditional = try conditionalOccurrenceEvidenceIDs(result, excluding: [])
        #expect(conditional.contains(systemRule))
        let excludingSystem = try conditionalOccurrenceEvidenceIDs(result, excluding: [systemRule])
        #expect(excludingSystem == conditional.subtracting([systemRule]))
    }

    @Test
    func malformedLiteralCompanionAndModifierDefer() throws {
        for member in [
            #""system":"https://-example.org/path""#,
            #""system":"https://example.org/%xx""#,
            #""system":"https://example.org/path","_system":{"id":"shadow"}"#,
            #""_system":{"id":"shadow"}"#,
            #""system":"https://example.org/path","_modifierExtension":null"#,
            #""system":"https://example.org/path","modifierExtension":[]"#
        ] {
            let bytes = Data(#"{"resourceType":"Observation","identifier":[{"system":"https://example.org/ok"},{"#.utf8)
                + Data(member.utf8) + Data("}]}".utf8)
            let result = try evaluate(bytes, mobile)
            #expect(!result.findings.contains { $0.rule.id == 772 })
            #expect(result.unresolvedRuleIDs.filter { $0 == 772 }.count == 1)
        }
    }

    @Test
    func originalIdentifierMixturesDefer() throws {
        for identifier in [
            #"{"system":"https://example.org/third","use":"usual"}"#,
            #"{"system":"https://example.org/third","_use":null}"#,
            #"{"use":"usual"}"#,
            #"{"_use":{"id":"shadow"}}"#,
            #"{"_system":{"id":"shadow"}}"#
        ] {
            let bytes = Data("""
            {"resourceType":"Observation","identifier":[
              {"system":"https://example.org/first"},
              {"value":"no-system"},
              \(identifier)
            ]}
            """.utf8)
            let result = try evaluate(bytes, mobile)
            #expect(!result.findings.contains { $0.rule.id == 772 })
            #expect(!result.notApplicableRuleIDs.contains(772))
            #expect(result.unresolvedRuleIDs.filter { $0 == 772 }.count == 1)
        }
    }

    @Test
    func incompleteRepeatedAndReorderedPathsDefer() throws {
        let bytes = Data(#"{"identifier":[{"system":"https://example.org/first"},{"value":"no-system"},{"system":"https://example.org/third"}]}"#.utf8)
        let written = try LosslessJSONValue(parsing: bytes)
        let root = try #require(written.object)
        let proof = try #require(GeneratedProfileValidation.observationIdentifierSystemTypes[mobile])
        let occurrence = InheritedInvariantEvaluator.Occurrence(
            index: 0, members: [:], hasValue: true, representation: .primitive, shape: nil, typeCode: "uri"
        )
        func locations(_ paths: [[Int]]) throws -> [InheritedInvariantEvaluator.Located] {
            try paths.map { path in
                var indices = AdmissionOccurrencePath()
                for index in path {
                    indices = try #require(indices.appending(index))
                }
                return .init(indices: indices, occurrence: occurrence)
            }
        }
        #expect(proof.finding(try locations([[0, 0], [2, 0]]), root: root)?.selectedOccurrenceIndices == [0, 2])
        for paths in [
            [[0, 0]],
            [[2, 0]],
            [[0, 0], [0, 0]],
            [[2, 0], [0, 0]],
            [[0, 0], [2, 0], [2, 0]],
            [[], [2, 0]],
            [[0, 0], [2]],
            [[0, 0], [2, 1]]
        ] {
            #expect(proof.finding(try locations(paths), root: root) == nil)
        }
    }

    @Test
    func shadowedRootAndUnknownProfileDefer() throws {
        let bytes = Data(#"{"resourceType":"Observation","_meta":null,"identifier":[{"system":"https://example.org/id"}]}"#.utf8)
        let result = try evaluate(bytes, mobile)
        #expect(!result.findings.contains { $0.rule.id == 772 })
        #expect(result.unresolvedRuleIDs.contains(772))
        let written = try LosslessJSONValue(parsing: bytes)
        #expect(StructuralRuleEvaluator.evaluate(written, profileIdentity: Array(mobile.prefix(2)) + ["unknown"]) == nil)
    }

    @Test
    func physicalPositionsSurviveMissingSystemsAndAmbiguousRoles() throws {
        let bytes = Data("""
        {"resourceType":"Observation","identifier":[
          {"system":"https://example.org/first"},
          {"value":"no-system"},
          {"system":"https://example.org/third","type":{"coding":[
            {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"},
            {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}
          ]}}
        ]}
        """.utf8)
        try checkProof(evaluate(bytes, mobile), positions: [0, 2])
        let unrelated = try evaluate(bytes, r4HeartRate)
        #expect(!unrelated.findings.contains { $0.rule.id == 772 })
        #expect(!unrelated.unresolvedRuleIDs.contains(772))
    }
}
