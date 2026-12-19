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

struct IdentifierCollectionInvariantTests {
    private static var fixture: URL? {
        ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(
                "cache/org.grovealliance.fhir.mobile#0.10.0/package/examples/Observation-GroveMobileWriterRecordIdentityExample.json"
            )
        }
    }

    private let profile = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]
    private let roleSystem = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"

    private func evaluate(_ json: String) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: Data(json.utf8)), profileIdentity: profile))
    }

    private func rule(
        _ path: [String],
        predicate: InheritedInvariantEvaluator.Predicate = .element,
        role: String? = nil,
        extensionSlice: Bool = false
    ) throws -> Int {
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[profile])
        let fields = definition.fields.map { GeneratedProfileValidation.inheritedInvariantFields[$0] }
        let members = GeneratedProfileValidation.inheritedInvariantMembers
        let field = try #require(fields.first { field in
            let name = field.identifierSliceBindingField.flatMap {
                GeneratedProfileValidation.requiredBindingFields[$0].identifierSlice?.name
            }
            return name == role && field.identifierExtensionSlice == extensionSlice && field.sliceURL == nil
                && (field.parents + [field.target]).map { members[$0].logical } == path
        })
        return try #require(field.checks.first { $0.predicate == predicate }).id
    }

    @Test
    func identifierExtensionSelectionPreservesAggregateAndPhysicalSliceIndices() throws {
        let aggregate = try rule(["identifier"], predicate: .element)
        let aggregateExtension = try rule(["identifier", "extension"], predicate: .extensionXOR)
        let selectedExtension = try rule(
            ["identifier", "extension"], predicate: .extensionXOR, role: "sourceRecord", extensionSlice: true
        )
        let priorSlice = try rule(["identifier"], role: "sourceRecord")
        let result = try evaluate(
            """
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"\(roleSystem)","code":"source-output"}]},
               "extension":[{"url":"https://example.org/other","valueCode":"yes"}]},
              {"type":{"coding":[{"system":"\(roleSystem)","code":"source-record"}]},
               "extension":[{"url":"https://example.org/a","valueString":"yes"},{"url":"https://example.org/b"}]},
              {"type":{"coding":[{"system":"\(roleSystem)","code":"source-record"}]}}]}
            """
        )
        let all = result.invariantFindings.filter { $0.rule.id == aggregate }
        #expect(all.map(\.occurrenceIndices) == [[0], [1], [2]])
        #expect(all.map(\.passed) == [true, true, true])
        let aggregateFindings = result.invariantFindings.filter { $0.rule.id == aggregateExtension }
        #expect(aggregateFindings.map(\.occurrenceIndices) == [[0, 0], [1, 0], [1, 1]])
        let selected = result.invariantFindings.filter { $0.rule.id == selectedExtension }
        #expect(selected.map(\.occurrenceIndices) == [[1, 0], [1, 1]])
        #expect(selected.map(\.passed) == [true, false])
        #expect(result.unresolvedRuleIDs.contains(priorSlice))
        #expect(!result.invariantFindings.contains { $0.rule.id == priorSlice })
    }

    @Test
    func identifierExtensionSelectionDefersMalformedCollectionsAndDiscriminators() throws {
        let selected = try rule(
            ["identifier", "extension"], predicate: .extensionXOR, role: "sourceRecord", extensionSlice: true
        )
        for sibling in [
            """
            {"type":{"coding":[{"system":"\(roleSystem)","code":"source-output"}]},"extension":[null]}
            """,
            """
            {"type":{"coding":[{"system":"\(roleSystem)","code":"source-output"}]},"_extension":{"id":"metadata"}}
            """,
            """
            {"type":{"coding":[{"system":"\(roleSystem)","code":"source-record"},{"system":"\(roleSystem)","code":"source-output"}]}}
            """,
            #"{"id":"no-discriminator"}"#
        ] {
            let result = try evaluate(
                """
                {"resourceType":"Observation","identifier":[{"type":{"coding":[{"system":"\(roleSystem)","code":"source-record"}]},
                  "extension":[{"url":"https://example.org/a","valueCode":"yes"}]},\(sibling)]}
                """
            )
            #expect(result.unresolvedRuleIDs.contains(selected))
            #expect(!result.invariantFindings.contains { $0.rule.id == selected })
        }
        let aggregate = try rule(["identifier"])
        let idOnly = try evaluate(#"{"resourceType":"Observation","identifier":[{"id":"only"}]}"#)
        #expect(idOnly.invariantFindings.first { $0.rule.id == aggregate }?.passed == false)
    }

    @Test(.enabled(
        if: IdentifierCollectionInvariantTests.fixture.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "Requires the pinned guide package example"
    ))
    func pinnedWriterRecordExampleProvesAllThreeAggregateOccurrences() throws {
        let bytes = try Data(contentsOf: #require(Self.fixture))
        #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            == "285451359d50f138699e9a7183b9526809008e1c4c5301efb73fd8e779ea49a4")
        let written = try LosslessJSONValue(parsing: bytes)
        let evidence = try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: profile))
        for path in [["identifier"], ["identifier", "type"], ["identifier", "system"], ["identifier", "value"]] {
            let id = try rule(path)
            let findings = evidence.invariantFindings.filter { $0.rule.id == id }
            #expect(findings.map(\.occurrenceIndices) == (0..<3).map { path.count == 1 ? [$0] : [$0, 0] })
            #expect(findings.map(\.passed) == [true, true, true])
        }
        for role in ["sourceRecord", "sourceOutput", "writerRecord"] {
            let extensionRule = try rule(["identifier", "extension"], predicate: .extensionXOR, role: role, extensionSlice: true)
            #expect(evidence.notApplicableRuleIDs.contains(extensionRule))
        }
    }
}
