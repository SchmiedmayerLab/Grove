//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// Items nested beneath questions, from a FHIR Questionnaire through the Grove model to the exported response, which
/// the pair rules then check against the questionnaire.
@Suite
struct NestedItemExportTests {
    /// Groups and questions beneath a question that is itself in a nested group. `details` holds two questions,
    /// one of which has a group of its own, and lies between two ungrouped questions.
    private static let treatment = """
    {
        "linkId": "history", "type": "group", "text": "History",
        "item": [{
            "linkId": "recent", "type": "group", "text": "Recent",
            "item": [
                {
                    "linkId": "treated", "type": "boolean", "text": "Treated", "required": true,
                    "item": [
                        { "linkId": "place", "type": "string", "text": "Place", "required": true },
                        {
                            "linkId": "details", "type": "group", "text": "Details", "required": true,
                            "item": [
                                {
                                    "linkId": "medicated", "type": "boolean", "text": "Medicated", "required": true,
                                    "item": [{
                                        "linkId": "medication", "type": "group", "text": "Medication",
                                        "item": [{ "linkId": "name", "type": "string", "text": "Name", "required": true }]
                                    }]
                                },
                                { "linkId": "effective", "type": "boolean", "text": "Effective", "required": true }
                            ]
                        },
                        { "linkId": "remarks", "type": "string", "text": "Remarks" }
                    ]
                },
                { "linkId": "recovered", "type": "boolean", "text": "Recovered", "required": true }
            ]
        }]
    }
    """

    /// The hierarchy of ``treatment``.
    private static let treatmentTree =
        "history(recent(treated(place details(medicated(medication(name)) effective) remarks) recovered))"

    /// The linkIds of Questionnaire items, each followed by those of its nested items in parentheses.
    private static func tree(_ items: [QuestionnaireItem]) -> String {
        items.map { item in
            let nested = tree(item.item ?? [])
            return (item.linkId.value?.string ?? "") + (nested.isEmpty ? "" : "(\(nested))")
        }
        .joined(separator: " ")
    }

    /// The linkIds of response items, each followed by those nested in the item or beneath its answers.
    private static func tree(_ items: [QuestionnaireResponseItem]) -> String {
        items.map { item in
            let nested = tree((item.item ?? []) + (item.answer ?? []).flatMap { $0.item ?? [] })
            return (item.linkId.value?.string ?? "") + (nested.isEmpty ? "" : "(\(nested))")
        }
        .joined(separator: " ")
    }

    /// A group beneath a question keeps its item in the response, beneath the answer.
    @Test
    func groupBeneathAQuestionWrapsItsAnswers() throws {
        let questionnaire = try questionnaire("""
        {
            "linkId": "treated", "type": "boolean", "text": "Treated", "required": true,
            "item": [{
                "linkId": "details", "type": "group", "text": "Details", "required": true,
                "item": [{ "linkId": "medication", "type": "string", "text": "Medication", "required": true }]
            }]
        }
        """)
        let response = try response(to: questionnaire, answers: ["treated": .bool(true), "medication": .string("Ibuprofen")])
        let answer = try #require(response.item?.first?.answer?.first)
        let details = try #require(answer.item?.first)
        #expect(details.linkId.value?.string == "details")
        #expect(details.text?.value?.string == "Details")
        #expect(details.answer == nil)
        #expect(details.item?.map { $0.linkId.value?.string } == ["medication"])
        #expect(details.item?.first?.answer?.first?.value == .string("Ibuprofen".asFHIRStringPrimitive()))
        #expect(PairValidator().issues(questionnaire: questionnaire, response: response).isEmpty)
    }

    /// The response has the questionnaire's hierarchy and order at every depth.
    @Test
    func responseMirrorsItemsBeneathQuestions() throws {
        let questionnaire = try questionnaire(Self.treatment)
        let response = try response(to: questionnaire, answers: [
            "treated": .bool(true),
            "place": .string("Clinic"),
            "medicated": .bool(true),
            "name": .string("Ibuprofen"),
            "effective": .bool(true),
            "remarks": .string("None"),
            "recovered": .bool(true)
        ])
        #expect(Self.tree(response.item ?? []) == Self.treatmentTree)
        #expect(PairValidator().issues(questionnaire: questionnaire, response: response).isEmpty)
    }

    /// A group beneath a question has no item while none of its questions is answered.
    @Test
    func unansweredGroupBeneathAQuestionHasNoItem() throws {
        let questionnaire = try questionnaire("""
        {
            "linkId": "treated", "type": "boolean", "text": "Treated", "required": true,
            "item": [
                {
                    "linkId": "details", "type": "group", "text": "Details",
                    "item": [{ "linkId": "medication", "type": "string", "text": "Medication" }]
                },
                { "linkId": "remarks", "type": "string", "text": "Remarks" }
            ]
        }
        """)
        let response = try response(to: questionnaire, answers: ["treated": .bool(true), "remarks": .string("None")])
        #expect(Self.tree(response.item ?? []) == "treated(remarks)")
        #expect(PairValidator().issues(questionnaire: questionnaire, response: response).isEmpty)
    }

    /// The response to a questionnaire at the nesting limit can be exported, decoded and accepted, also with a coded answer.
    @Test
    func theDeepestAnswerIsExportedAndRead() throws {
        let limit = GroveQuestionnaire.Questionnaire.maximumItemNesting
        let leaf = """
        {
            "linkId": "leaf", "type": "choice", "text": "Leaf", "required": true,
            "answerOption": [{ "valueCoding": { "system": "https://example.org/drinks", "code": "tea", "display": "Tea" } }]
        }
        """
        let items = (1..<limit).reduce(into: leaf) { child, level in
            child = #"{ "linkId": "q\#(level)", "type": "boolean", "text": "Question", "required": true, "item": [\#(child)] }"#
        }
        let questionnaire = try questionnaire(items)
        var answers = Dictionary(uniqueKeysWithValues: (1..<limit).map { ("q\($0)", QuestionnaireResponses.Response.Value.bool(true)) })
        answers["leaf"] = .choice(.init(selectedOptions: ["https://example.org/drinks|tea"]))
        let (exported, issues) = try onSmallStack {
            let exported = try JSONEncoder().encode(response(to: questionnaire, answers: answers))
            let response = try JSONDecoder().decode(ModelsR4.QuestionnaireResponse.self, from: exported)
            return (exported, PairValidator().issues(questionnaire: questionnaire, response: response))
        }
        #expect(String(decoding: exported, as: UTF8.self).contains(#""code":"tea""#))
        #expect(issues.isEmpty)
    }

    /// The exported Questionnaire keeps the same hierarchy, so the response also fits the questionnaire Grove exports.
    @Test
    func exportedQuestionnaireKeepsItemsBeneathQuestions() throws {
        let model = try GroveQuestionnaire.Questionnaire(questionnaire(Self.treatment), clock: questionnaireResponseTestClock)
        #expect(Self.tree(try ModelsR4.Questionnaire(model).item ?? []) == Self.treatmentTree)
    }

    private func questionnaire(_ items: String) throws -> ModelsR4.Questionnaire {
        var questionnaire = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: Data("""
        {
            "resourceType": "Questionnaire",
            "url": "https://example.org/fhir/Questionnaire/nested-items",
            "version": "1.0.0",
            "language": "en-US",
            "status": "active",
            "title": "Nested Items",
            "subjectType": ["Patient"],
            "item": [\(items)]
        }
        """.utf8))
        questionnaire.meta = Meta(profile: [Profile.groveQuestionnaire])
        return questionnaire
    }

    /// The completed response Grove exports for `answers`, given to the questionnaire as imported from FHIR.
    private func response(
        to questionnaire: ModelsR4.Questionnaire,
        answers: [String: QuestionnaireResponses.Response.Value]
    ) throws -> ModelsR4.QuestionnaireResponse {
        let responses = QuestionnaireResponses(
            questionnaire: try GroveQuestionnaire.Questionnaire(questionnaire, clock: questionnaireResponseTestClock)
        )
        for (linkId, value) in answers {
            responses.responses[linkId] = .init(value: value)
        }
        return try ModelsR4.QuestionnaireResponse(
            responses,
            subject: Reference(reference: "Patient/example"),
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
    }
}
