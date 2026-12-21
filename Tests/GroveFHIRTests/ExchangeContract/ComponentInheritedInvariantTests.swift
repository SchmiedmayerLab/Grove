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

struct ComponentInheritedInvariantTests {
    private static var fixtureRoot: URL? {
        ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"].map {
            URL(fileURLWithPath: $0).appendingPathComponent("cache/org.grovealliance.fhir.healthkit#0.10.0/package/examples")
        }
    }

    private let healthKit = [
        "org.grovealliance.fhir.healthkit#0.10.0",
        "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-observation",
        "0.10.0"
    ]
    private let audiogram = [
        "org.grovealliance.fhir.healthkit#0.10.0",
        "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-panel",
        "0.10.0"
    ]

    private func evaluate(_ json: String, profile: [String]) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: Data(json.utf8)), profileIdentity: profile))
    }

    private func rule(
        _ path: [String], predicate: InheritedInvariantEvaluator.Predicate = .element, profile: [String], code: String? = nil
    ) throws -> Int {
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[profile])
        let fields = definition.fields.map { GeneratedProfileValidation.inheritedInvariantFields[$0] }
        let members = GeneratedProfileValidation.inheritedInvariantMembers
        let field = try #require(fields.first { field in
            field.componentPattern?.code == code && field.sliceURL == nil && field.choiceType == nil
                && field.identifierSliceBindingField == nil
                && (field.parents + [field.target]).map { members[$0].logical } == path
        })
        return try #require(field.checks.first { $0.predicate == predicate }).id
    }

    @Test
    func repeatedComponentPatternPreservesPhysicalIndices() throws {
        let left = try rule(["component", "value", "value"], profile: audiogram, code: "91375-6")
        let right = try rule(["component", "value", "value"], profile: audiogram, code: "91374-9")
        let result = try evaluate(
            #"""
            {"resourceType":"Observation","component":[
              {"code":{"coding":[{"system":"http://loinc.org","code":"91374-9"}]},"valueQuantity":{"value":10}},
              {"code":{"coding":[{"system":"http://loinc.org","code":"91375-6"}]},"valueQuantity":{"_value":{"id":"only"}}},
              {"code":{"coding":[{"system":"http://loinc.org","code":"91375-6"}]},"valueQuantity":{"value":20}},
              {"code":{"coding":[{"system":"https://example.org","code":"91375-6"}]},"valueQuantity":{"value":30}}]}
            """#,
            profile: audiogram
        )
        let leftFindings = result.invariantFindings.filter { $0.rule.id == left }
        #expect(leftFindings.map(\.occurrenceIndices) == [[1, 0, 0], [2, 0, 0]])
        #expect(leftFindings.map(\.passed) == [false, true])
        #expect(result.invariantFindings.filter { $0.rule.id == right }.map(\.occurrenceIndices) == [[0, 0, 0]])
        #expect(result.invariantFindings.first { $0.rule.id == right }?.passed == true)
    }

    @Test
    func ambiguousComponentCodeDefersWholeSelectedField() throws {
        let code = "HKMetadataKeyHeartRateMotionContext"
        let system = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key"
        let root = try rule(["component"], profile: healthKit, code: code)
        let value = try rule(["component", "value"], profile: healthKit, code: code)
        for invalid in [
            """
            {"code":{"coding":[{"system":"\(system)","code":"\(code)"},{"system":"http://loinc.org","code":"other"}]}}
            """,
            """
            {"code":{"coding":[{"system":"\(system)","code":"\(code)","_code":{"id":"uncertain"}}]}}
            """,
            """
            {"code":{"coding":[{"system":"\(system)","code":"\(code)"}]},"_code":{"id":"uncertain"}}
            """,
            #"{"code":{"text":"no literal discriminator"},"valueBoolean":true}"#
        ] {
            let evidence = try evaluate(
                """
                {"resourceType":"Observation","component":[{"code":{"coding":[{"system":"\(system)","code":"\(code)"}]},
                  "valueCodeableConcept":{"text":"known"}},\(invalid)]}
                """,
                profile: healthKit
            )
            #expect(evidence.unresolvedRuleIDs.contains(root))
            #expect(evidence.unresolvedRuleIDs.contains(value))
            #expect(!evidence.invariantFindings.contains { $0.rule.id == root || $0.rule.id == value })
        }
        let absent = try evaluate(
            #"""
            {"resourceType":"Observation","component":[{"code":{"coding":[{"system":"http://loinc.org","code":"other"}]}}]}
            """#,
            profile: healthKit
        )
        #expect(absent.notApplicableRuleIDs.contains(root))
        #expect(!absent.invariantFindings.contains { $0.rule.id == root })
    }

    @Test(.enabled(
        if: ComponentInheritedInvariantTests.fixtureRoot.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "Requires the pinned guide package examples"
    ))
    func pinnedComponentExamplesSelectExactCodeAndQuantitySlices() throws {
        let root = try #require(Self.fixtureRoot)
        let motionBytes = try Data(contentsOf: root.appendingPathComponent("Observation-HealthKitHeartRateObservationExample.json"))
        let panelBytes = try Data(contentsOf: root.appendingPathComponent("Observation-HealthkitAudiogramPanelExample.json"))
        #expect(SHA256.hash(data: motionBytes).map { String(format: "%02x", $0) }.joined()
            == "e2835679f0a2f6e1cbce4056ff5e08c4219c36d9f3eb41f36ab74abb9faff344")
        #expect(SHA256.hash(data: panelBytes).map { String(format: "%02x", $0) }.joined()
            == "16f8923df6992d982f136fca28916c26d961607e794463908eb1aded19ba0e3a")
        let motion = try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: motionBytes), profileIdentity: healthKit))
        let panel = try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: panelBytes), profileIdentity: audiogram))
        let motionValue = try rule(["component", "value"], profile: healthKit, code: "HKMetadataKeyHeartRateMotionContext")
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[healthKit])
        let plan = try #require(definition.fields.map { GeneratedProfileValidation.inheritedInvariantFields[$0] }
            .first { $0.checks.contains { $0.id == motionValue } })
        guard case .binding(let field, _)? = plan.componentPattern else {
            Issue.record("Expected the signed motion-context binding selector")
            return
        }
        try #require(GeneratedProfileValidation.requiredBindingFields.indices.contains(field))
        let motionBinding = GeneratedProfileValidation.requiredBindingFields[field]
        #expect(motionBinding.ruleID == 2731)
        #expect(motionBinding.componentSlice?.name == "heartRateMotionContext")
        #expect(motionBinding.name == "valueCodeableConcept")
        #expect(motion.invariantFindings.filter { $0.rule.id == motionValue }.map(\.occurrenceIndices) == [[0, 0]])
        #expect(motion.invariantFindings.first { $0.rule.id == motionValue }?.passed == true)
        for (index, code) in ["91375-6", "91374-9"].enumerated() {
            let quantity = try rule(["component", "value", "value"], profile: audiogram, code: code)
            let extensionRule = try rule(["component", "extension"], predicate: .extensionXOR, profile: audiogram, code: code)
            #expect(panel.invariantFindings.filter { $0.rule.id == quantity }.map(\.occurrenceIndices) == [[index, 0, 0]])
            #expect(panel.invariantFindings.first { $0.rule.id == quantity }?.passed == true)
            #expect(panel.invariantFindings.filter { $0.rule.id == extensionRule }.map(\.occurrenceIndices) == [[index, 0]])
            #expect(panel.invariantFindings.first { $0.rule.id == extensionRule }?.passed == true)
        }
    }
}
