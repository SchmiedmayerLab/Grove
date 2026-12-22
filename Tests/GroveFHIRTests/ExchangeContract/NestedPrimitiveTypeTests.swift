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

struct NestedPrimitiveTypeTests {
    private typealias Object = [String: LosslessJSONValue]
    private let attachment = [
        "org.grovealliance.fhir.clinical-records#0.10.0",
        "https://grovealliance.org/fhir/clinical-records/StructureDefinition/grove-clinical-record-attachment",
        "0.10.0"
    ]
    private let protocolProfile = [
        "org.grovealliance.fhir.study#0.10.0",
        "https://grovealliance.org/fhir/study/StructureDefinition/grove-study-protocol",
        "0.10.0"
    ]
    private let questionnaire = [
        "org.grovealliance.fhir.questionnaire#0.10.0",
        "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire",
        "0.10.0"
    ]

    private func field(_ identity: [String], rule: Int) throws -> StructuralRuleEvaluator.Field {
        let profile = try #require(GeneratedProfileValidation.nestedStructuralProfiles[identity])
        let field = try #require(profile.fields.map { GeneratedProfileValidation.nestedStructuralFields[$0] }.first { field in
            field.checks.contains { $0.id == rule }
        })
        #expect(field.checks.count == 1)
        return field
    }

    private func evaluate(_ field: StructuralRuleEvaluator.Field, _ root: Object, budget: Int = 4096) -> StructuralRuleEvaluator.NestedResolution {
        var remaining = budget
        return StructuralRuleEvaluator.evaluateNested(field, root: root, remaining: &remaining, detailed: true)
    }

    private func findings(_ result: StructuralRuleEvaluator.NestedResolution) throws -> [StructuralRuleEvaluator.FieldOutcome] {
        if case .findings(let outcomes) = result {
            return outcomes
        }
        Issue.record("Expected actual nested primitive type outcomes")
        return []
    }

    private func example(_ path: String, sha: String, identity: [String]) throws -> Object {
        let assets = try #require(ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: assets).appendingPathComponent(path))
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(hash == sha)
        let root = try #require(LosslessJSONValue(parsing: bytes).object)
        #expect(root["meta"]?.object?["profile"]?.array?.contains(.string(identity[1])) == true)
        return root
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] != nil))
    func clinicalAttachmentGuideExampleAndWrongLiteralTypes() throws {
        let root = try example(
            "cache/org.grovealliance.fhir.clinical-records#0.10.0/package/examples/DocumentReference-GroveClinicalRecordAttachmentExample.json",
            sha: "80b720f805ef44eda47b82b811d3db6cf7eb1901835600b47198685c71f19cad",
            identity: attachment
        )
        let title = try field(attachment, rule: 441)
        let size = try field(attachment, rule: 428)
        let contentType = try field(attachment, rule: 406)
        let userSelected = try field(attachment, rule: 492)
        for type in [title, size, contentType] {
            let rows = try findings(evaluate(type, root))
            #expect(rows.count == 1)
            #expect(rows.first?.passed == true)
        }
        if case .notApplicable = evaluate(userSelected, root) {} else { Issue.record("Absent optional primitive must be inapplicable") }
        let content = try #require(root["content"]?.array?.first?.object)
        let original = try #require(content["attachment"]?.object)
        for (type, wrong): (StructuralRuleEvaluator.Field, LosslessJSONValue) in [
            (title, .boolean(false)), (size, .string("125")), (contentType, .number("1"))
        ] {
            var badAttachment = original
            badAttachment[type.name] = wrong
            var badContent = content
            badContent["attachment"] = .object(badAttachment)
            var badRoot = root
            badRoot["content"] = .array([.object(content), .object(badContent)])
            let rows = try findings(evaluate(type, badRoot))
            #expect(rows.map(\.passed) == [true, false])
            #expect(rows.map { $0.parents.indices } == [[0, 0], [1, 0]])
            #expect(rows.last?.failures == [0])
        }
        var unproved = original
        unproved["size"] = .number("2147483648")
        var changed = content
        changed["attachment"] = .object(unproved)
        var unprovedRoot = root
        unprovedRoot["content"] = .array([.object(changed)])
        if case .unresolved = evaluate(size, unprovedRoot) {} else { Issue.record("Unproved numeric lexical range must defer") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] != nil))
    func questionnaireGuideExampleRetainsPhysicalItemIndices() throws {
        let original = try example(
            "cache/org.grovealliance.fhir.questionnaire#0.10.0/package/examples/Questionnaire-GroveHomeVitalsExample.json",
            sha: "200b6222831046f3a674fb7051f197dafa7a61c7081d6be0463ee456f8039995",
            identity: questionnaire
        )
        let type = try field(questionnaire, rule: 19900)
        let required = try field(questionnaire, rule: 19992)
        let positive = try findings(evaluate(type, original))
        #expect(positive.map(\.passed) == [true, true])
        #expect(positive.map { $0.parents.indices } == [[0], [1]])
        let items = try #require(original["item"]?.array)
        var second = try #require(items[1].object)
        second["linkId"] = .boolean(true)
        second["required"] = .string("true")
        var changed = original
        changed["item"] = .array([items[0], .object(second)])
        let link = try findings(evaluate(type, changed))
        #expect(link.map(\.passed) == [true, false])
        #expect(link.last?.parents.indices == [1])
        let bool = try findings(evaluate(required, changed))
        #expect(bool.map(\.passed) == [false])
        #expect(bool.first?.parents.indices == [1])
    }

    @Test
    func primitiveMetadataMustEstablishAnActualOccurrence() throws {
        let type = try field(questionnaire, rule: 19900)
        let valid: LosslessJSONValue = .object([
            "url": .string("https://example.org/extension"), "valueString": .string("value")
        ])
        let root: Object = ["item": .array([.object(["_linkId": .object(["extension": .array([valid])])])])]
        let positive = try findings(evaluate(type, root))
        #expect(positive.first?.passed == true)
        #expect(positive.first?.parents.indices == [0])
        #expect(positive.first?.occurrenceCount == 1)

        let malformed: [LosslessJSONValue] = [
            .object(["bogus": .boolean(true)]),
            .object(["url": .string("https://example.org/extension")]),
            .object(["url": .string("https://example.org/extension"), "valueQuantity": .object(["bogus": .boolean(true)])]),
            .object(["url": .string("https://?invalid"), "valueString": .string("value")]),
            .object(["url": .string("https://example.org/extension"), "valueString": .boolean(true)])
        ]
        for item in malformed {
            let bad: Object = ["item": .array([.object(["_linkId": .object(["extension": .array([item])])])])]
            if case .unresolved = evaluate(type, bad) {} else { Issue.record("Unproved primitive extension must defer") }
        }
        let idOnly: Object = ["item": .array([.object(["_linkId": .object(["id": .string("id")])])])]
        if case .unresolved = evaluate(type, idOnly) {} else { Issue.record("An id alone cannot establish a primitive occurrence") }
    }

    @Test
    func repeatingPrimitivePairsAndBudgetStayConservative() throws {
        let type = try field(protocolProfile, rule: 24910)
        let extensionValue: LosslessJSONValue = .object(["url": .string("https://example.org/extension"), "valueString": .string("value")])
        let root: Object = ["action": .array([.object(["goalId": .array([.string("goal"), .boolean(true)])])])]
        let invalid = try findings(evaluate(type, root))
        #expect(invalid.first?.passed == false)
        #expect(invalid.first?.failures == [1])
        #expect(invalid.first?.occurrenceCount == 2)
        let pairedAction: Object = [
            "goalId": .array([.null, .string("goal")]),
            "_goalId": .array([.object(["extension": .array([extensionValue])]), .null])
        ]
        let paired: Object = ["action": .array([.object(pairedAction)])]
        let known = try findings(evaluate(type, paired))
        #expect(known.first?.passed == true)
        #expect(known.first?.occurrenceCount == 2)
        let malformedAction: Object = [
            "goalId": .array([.string("goal"), .null]), "_goalId": .array([.object(["id": .string("one")])])
        ]
        let malformed: Object = ["action": .array([.object(malformedAction)])]
        for (input, budget) in [(malformed, 4096), (paired, 0)] {
            if case .unresolved = evaluate(type, input, budget: budget) {} else {
                Issue.record("Malformed or exhausted primitive evidence must defer")
            }
        }
        let modified: Object = ["action": .array([.object(["goalId": .array([.boolean(true)]), "_modifierExtension": .null])])]
        if case .unresolved = evaluate(type, modified) {} else { Issue.record("Unproved ancestor modifier context must defer") }
        let absent: Object = ["action": .array([.object(["title": .string("action")])])]
        if case .notApplicable = evaluate(type, absent) {} else { Issue.record("Absent primitive must remain inapplicable") }
    }
}
