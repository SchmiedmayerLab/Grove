//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire
import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// Conditions that cannot be evaluated, which the import refuses.
struct RefusedConditionTests {
    private typealias JSONObject = [String: Any]
    private typealias Problem = QuestionnaireEnablement.Condition.Problem

    struct Refusal: Sendable {
        let question: String
        let condition: String
        let message: String
    }

    private static let problems: [String: Problem] = [
        "answer-type": .answerTypeMismatch,
        "unit-code-without-system": .answerUnitWithoutSystem,
        "quantity-comparator": .answerWithComparator,
        "answer-unordered": .answerUnordered,
        "answer-incomplete": .answerIncomplete,
        "answer-unreadable": .answerUnreadable
    ]

    private static func form(_ items: Any) throws -> GroveQuestionnaire.Questionnaire {
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/refused", "version": "1.0.0",
            "status": "active", "language": "en-US", "item": items
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        return try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
    }

    /// The form refuses each case with its item, question and first reason, and `QuestionnaireEnablement` states them all.
    @Test
    func sharedCasesAreRefused() throws {
        let url = try #require(Bundle.module.url(forResource: "RefusedConditionCases", withExtension: "json"))
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
        let cases = try #require(fixture["refusedConditionCases"] as? [JSONObject])
        #expect(cases.count == 37)
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let items = try #require(entry["items"])
            let refused = try #require(entry["refused"] as? [JSONObject])
            let resource: JSONObject = ["resourceType": "Questionnaire", "item": items]
            let enablement = try QuestionnaireEnablement(questionnaire: JSONSerialization.data(withJSONObject: resource))
            // A condition may also name a question that does not exist, which alone does not refuse it.
            let found = enablement.items.flatMap { item in
                item.conditions.map { (item.linkID, $0, $0.problems.filter(Self.problems.values.contains)) }.filter { !$2.isEmpty }
            }
            #expect(found.count == refused.count, "\(id)")
            for ((linkId, condition, problems), expected) in zip(found, refused) {
                let reasons = try #require(expected["reasons"] as? [String])
                #expect(linkId == expected["linkId"] as? String, "\(id)")
                #expect(condition.questionLinkID == expected["question"] as? String, "\(id)")
                #expect(problems == reasons.map { Self.problems[$0] }, "\(id)")
            }
            guard let (linkId, condition, problems) = found.first else {
                #expect(throws: Never.self, "\(id)") { try Self.form(items) }
                continue
            }
            #expect("\(id)") {
                try Self.form(items)
            } throws: { error in
                guard case let .unevaluableCondition(taskLinkId, question, problem)? = error as? GroveQuestionnaire.Questionnaire.ConversionError else {
                    return false
                }
                return taskLinkId == linkId && question == condition.questionLinkID && problem == problems.first
            }
        }
    }

    @Test(arguments: [
        Refusal(
            question: #"{"linkId": "weight", "text": "Weight", "type": "quantity"}"#,
            condition: #"{"question": "weight", "operator": ">=", "answerQuantity": {"value": 80, "code": "kg"}}"#,
            message: "The condition on item 'diet' about question 'weight' cannot be evaluated: its unit has a code but no system."
        ),
        Refusal(
            question: #"{"linkId": "weight", "text": "Weight", "type": "quantity"}"#,
            condition: """
                {"question": "weight", "operator": "=",
                 "answerQuantity": {"value": 80, "comparator": "<", "system": "http://unitsofmeasure.org", "code": "kg"}}
                """,
            message: "The condition on item 'diet' about question 'weight' cannot be evaluated: its quantity has a comparator."
        ),
        Refusal(
            question: #"{"linkId": "born", "text": "Born", "type": "date"}"#,
            condition: #"{"question": "born", "operator": "=", "answerCoding": {"system": "http://example.org/colors", "code": "red"}}"#,
            message: "The condition on item 'diet' about question 'born' cannot be evaluated: its answer has a type that does not fit the question."
        ),
        Refusal(
            question: #"{"linkId": "name", "text": "Name", "type": "string"}"#,
            condition: #"{"question": "name", "operator": ">", "answerString": "M"}"#,
            message: """
                The condition on item 'diet' about question 'name' cannot be evaluated: \
                its operator needs an order that its answer type does not have.
                """
        ),
        Refusal(
            question: #"{"linkId": "dose", "text": "Dose", "type": "quantity"}"#,
            condition: #"{"question": "dose", "operator": "=", "answerQuantity": {"unit": "mg"}}"#,
            message: "The condition on item 'diet' about question 'dose' cannot be evaluated: its answer has no code or value to compare."
        ),
        Refusal(
            question: #"{"linkId": "born", "text": "Born", "type": "date"}"#,
            condition: #"{"question": "born", "operator": "!=", "answerDate": "2026-02-29"}"#,
            message: "The condition on item 'diet' about question 'born' cannot be evaluated: its answer is not a valid value."
        ),
        Refusal(
            question: #"{"linkId": "note", "text": "Note", "type": "display"}"#,
            condition: #"{"question": "note", "operator": "exists", "answerBoolean": true}"#,
            message: "The condition on item 'diet' about question 'note' cannot be evaluated: the item it asks about has no answers."
        ),
        Refusal(
            question: #"{"linkId": "page", "text": "Page", "type": "group", "item": [{"linkId": "a", "text": "A", "type": "string"}]}"#,
            condition: #"{"question": "page", "operator": "=", "answerString": "M"}"#,
            message: "The condition on item 'diet' about question 'page' cannot be evaluated: the item it asks about has no answers."
        ),
        Refusal(
            question: #"{"linkId": "a", "text": "A", "type": "boolean"}"#,
            condition: """
                {"question": "a", "operator": "exists", "answerBoolean": true},
                {"question": "a", "operator": "=", "answerBoolean": true}
                """,
            message: "Item 'diet' has several enableWhen conditions, but no enableBehavior says how they combine."
        )
    ])
    func theErrorNamesTheItemAndTheReason(refusal: Refusal) throws {
        let items = """
            [\(refusal.question), {"linkId": "diet", "text": "Diet", "type": "string", "enableWhen": [\(refusal.condition)]}]
            """
        let decoded = try JSONSerialization.jsonObject(with: Data(items.utf8))
        #expect {
            try Self.form(decoded)
        } throws: { error in
            (error as? GroveQuestionnaire.Questionnaire.ConversionError)?.errorDescription == refusal.message
        }
    }
}
