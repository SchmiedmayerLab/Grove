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

struct NestedExtensionInvariantTests {
    private struct Case {
        let identity: [String]
        let path: [String]
        let repeatingParent: Bool
    }

    private var cases: [Case] {
        let clinical = "org.grovealliance.fhir.clinical-records"
        let questionnaire = "org.grovealliance.fhir.questionnaire"
        let study = "org.grovealliance.fhir.study"
        func profile(_ package: String, _ guide: String, _ name: String) -> [String] {
            [package + "#0.10.0", "https://grovealliance.org/fhir/\(guide)/StructureDefinition/\(name)", "0.10.0"]
        }
        var result = [
            Case(
                identity: profile(clinical, "clinical-records", "grove-clinical-record-attachment"),
                path: ["relatesTo", "target", "extension"],
                repeatingParent: true
            )
        ]
        for name in ["grove-clinical-record-attachment", "grove-clinical-record-document"] {
            let identity = profile(clinical, "clinical-records", name)
            result.append(.init(identity: identity, path: ["content", "attachment", "extension"], repeatingParent: true))
            result.append(.init(identity: identity, path: ["content", "format", "extension"], repeatingParent: true))
        }
        result.append(.init(
            identity: profile(questionnaire, "questionnaire", "grove-questionnaire-response"),
            path: ["identifier", "extension"],
            repeatingParent: false
        ))
        for name in ["grove-study-questionnaire-task", "grove-study-task"] {
            let identity = profile(study, "study", name)
            result.append(.init(identity: identity, path: ["identifier", "extension"], repeatingParent: true))
            result.append(.init(identity: identity, path: ["statusReason", "extension"], repeatingParent: false))
            result.append(.init(identity: identity, path: ["for", "extension"], repeatingParent: false))
            result.append(.init(identity: identity, path: ["for", "identifier", "extension"], repeatingParent: false))
        }
        return result
    }

    private func field(_ item: Case) throws -> Int {
        let profile = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[item.identity])
        let members = GeneratedProfileValidation.inheritedInvariantMembers
        let index = try #require(profile.fields.first { index in
            let field = GeneratedProfileValidation.inheritedInvariantFields[index]
            return field.sliceURL == nil && field.identifierSliceBindingField == nil
                && field.choiceType == nil && field.componentPattern == nil && field.fixedCodingSlice == nil
                && (field.parents + [field.target]).map { members[$0].logical } == item.path
                && field.checks.map(\.predicate) == [.element, .extensionXOR]
        })
        return index
    }

    private func evaluate(
        _ item: Case, extensions: [LosslessJSONValue], remaining: Int = 4096
    ) throws -> InheritedInvariantEvaluator.Evaluation {
        let leaf: [String: LosslessJSONValue] = extensions.isEmpty ? ["id": .string("parent")] : ["extension": .array(extensions)]
        var root: LosslessJSONValue = .object(leaf)
        for (index, name) in item.path.dropLast().enumerated().reversed() {
            if index == 0 && item.repeatingParent {
                root = .object([name: .array([.object(["id": .string("first")]), root])])
            } else {
                root = .object([name: root])
            }
        }
        let definition = InheritedInvariantEvaluator.Profile(fields: [try field(item)], effectiveRuleCount: 2, unmappedRuleCount: 0)
        let canonical = String(
            decoding: try JSONSerialization.data(withJSONObject: item.identity, options: [.withoutEscapingSlashes]),
            as: UTF8.self
        )
        var remaining = remaining
        return InheritedInvariantEvaluator.evaluate(
            try #require(root.object),
            profile: definition,
            canonicalIdentity: canonical,
            remaining: &remaining
        )
    }

    @Test
    func exactUnslicedOccurrencesUseBothInheritedPredicates() throws {
        let url: LosslessJSONValue = .string("https://example.org/extension")
        let child: LosslessJSONValue = .object(["url": .string("https://example.org/child"), "valueCode": .string("yes")])
        let good: LosslessJSONValue = .object(["url": url, "valueCode": .string("yes")])
        let cases: [LosslessJSONValue] = [
            good, .object(["url": url]), .object(["id": .string("only")]),
            .object(["url": url, "extension": .array([child])]),
            .object(["url": url, "extension": .array([child]), "valueCode": .string("yes")]),
            .object(["url": url, "_valueCode": .object(["extension": .array([child])])]),
            .object([:])
        ]
        for item in self.cases {
            let ids = GeneratedProfileValidation.inheritedInvariantFields[try field(item)].checks.map(\.id)
            let result = try evaluate(item, extensions: cases)
            #expect(result.unresolved.isEmpty)
            #expect(result.notApplicable.isEmpty)
            let indices = (0..<cases.count).map { index in
                (0..<(item.path.count - 1)).map { $0 == 0 && item.repeatingParent ? 1 : 0 } + [index]
            }
            let element = result.findings.filter { $0.rule.id == ids[0] }
            let xor = result.findings.filter { $0.rule.id == ids[1] }
            #expect(element.map(\.occurrenceIndices) == indices)
            #expect(xor.map(\.occurrenceIndices) == indices)
            #expect(element.map(\.passed) == [true, true, false, true, true, true, false])
            #expect(xor.map(\.passed) == [true, false, false, true, false, true, false])
            let absent = try evaluate(item, extensions: [])
            #expect(Set(absent.notApplicable) == Set(ids))
            #expect(absent.findings.isEmpty)
        }
    }

    @Test
    func malformedOccurrenceAndExhaustedBudgetDiscardPartialFindings() throws {
        let url: LosslessJSONValue = .string("https://example.org/extension")
        let good: LosslessJSONValue = .object(["url": url, "valueCode": .string("yes")])
        let malformed: [LosslessJSONValue] = [
            .null,
            .object(["url": url, "valueCode": .string("yes"), "valueString": .string("two")]),
            .object(["url": url, "valueCode": .string("yes"), "_valueCode": .array([.object(["id": .string("wrong")])])]),
            .object(["url": url, "valueUnknown": .string("wrong")]),
            .object(["url": url, "extension": .array([.null])]),
            .object(["url": url, "valueCode": .string("yes"), "modifierExtension": .array([good])])
        ]
        for item in cases {
            let ids = GeneratedProfileValidation.inheritedInvariantFields[try field(item)].checks.map(\.id)
            for invalid in malformed {
                let result = try evaluate(item, extensions: [good, invalid])
                #expect(Set(result.unresolved) == Set(ids))
                #expect(result.findings.isEmpty)
            }
            let exhausted = try evaluate(item, extensions: [good], remaining: 0)
            #expect(Set(exhausted.unresolved) == Set(ids))
            #expect(exhausted.findings.isEmpty)
        }
    }
}
