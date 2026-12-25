//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// The guide's enableWhen comparisons, decided by the form for a questionnaire imported from FHIR.
///
/// `GuideEnableWhen99.json` holds the `enableWhenComparisonCases` of `questionnaire/fixtures/pairs/cases.json` at the
/// pinned grove-fhir revision. Each case becomes a source question that the case's answers pre-fill and a gated item.
@Suite(.timeLimit(.minutes(1)))
struct GuideFormComparisonTests {
    private typealias JSONObject = [String: Any]

    struct PartialAnswer: Sendable {
        let answer: String
        let operation: String
        let condition: String
        let expected: Bool? // swiftlint:disable:this discouraged_optional_boolean
    }

    private struct NoComparison: Error {
        let condition: String
    }

    /// The cases whose answers the form cannot hold, so that it decides them differently from the guide.
    ///
    /// The test requires that they disagree: a case that comes to agree has to leave the list.
    private static let unrepresentableAnswers: [String: String] = [
        "date-time-leap-second-offset-equivalence": "A dateTime answer is an instant, which has no leap second.",
        "date-time-leap-second-before-next-minute": "A dateTime answer is an instant, which has no leap second.",
        "time-fractional-precision-determinate-order": "A time answer keeps no trailing zero of its fraction.",
        "date-time-with-time-after-earlier-day": """
            The form restates an initial dateTime in the device's zone, here UTC, which moves it to the day of the condition.
            """,
        "date-time-with-time-before-later-day": """
            The form restates an initial dateTime in the device's zone, here UTC, which moves it to the day of the condition.
            """,
        "not-equal-equal-and-indeterminate-answers-is-false": "A date question holds one answer."
    ]
    /// The cases whose answers the FHIR model refuses, so that the questionnaire cannot be read.
    private static let unreadableAnswers: Set<String> = ["fractional-leap-second-is-not-admitted"]

    private static let types = [
        "Date": "date", "DateTime": "dateTime", "Time": "time", "String": "string", "Quantity": "quantity", "Coding": "choice"
    ]

    private static func cases() throws -> [JSONObject] {
        let url = try #require(Bundle.module.url(forResource: "GuideEnableWhen99", withExtension: "json"))
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
        return try #require(fixture["comparisons"] as? [JSONObject])
    }

    /// The source question, of the type of its answers, or of the condition's answer without one.
    private static func source(condition: JSONObject, answers: [JSONObject]) throws -> JSONObject {
        let conditionKey = try #require(condition.keys.first { $0.hasPrefix("answer") })
        let key = answers.first?.keys.first { $0.hasPrefix("value") }.map { String($0.dropFirst("value".count)) }
            ?? String(conditionKey.dropFirst("answer".count))
        var source: JSONObject = ["linkId": "source", "text": "Source", "type": try #require(types[key])]
        if answers.count > 1 {
            source["repeats"] = true
        }
        if let coding = condition["answerCoding"] as? JSONObject {
            let system = try #require(coding["system"] as? String)
            source["answerOption"] = ["a", "b"].map { code in
                let isSelected = answers.contains { ($0["valueCoding"] as? JSONObject)?["code"] as? String == code }
                return ["valueCoding": ["system": system, "code": code], "initialSelected": isSelected] as JSONObject
            }
            return source
        }
        if let quantity = condition["answerQuantity"] as? JSONObject {
            let unit: JSONObject = [
                "url": "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption",
                "valueCoding": ["system": "http://unitsofmeasure.org", "code": try #require(quantity["code"])]
            ]
            source["extension"] = [unit]
        }
        if !answers.isEmpty {
            source["initial"] = answers
        }
        return source
    }

    private static func form(condition: JSONObject, operation: String, answers: [JSONObject]) throws -> QuestionnaireResponses {
        var gate = condition
        gate["question"] = "source"
        gate["operator"] = operation
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/guide-comparison", "version": "1.0.0",
            "status": "active", "language": "en-US",
            "item": [
                try source(condition: condition, answers: answers),
                ["linkId": "target", "text": "Target", "type": "string", "enableWhen": [gate]]
            ]
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        let questionnaire = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        return QuestionnaireResponses(questionnaire: questionnaire)
    }

    /// The one comparison of the gate, which the import places within nested conjunctions.
    private static func gate(
        of target: GroveQuestionnaire.Questionnaire.Task
    ) throws -> (operation: GroveQuestionnaire.Questionnaire.Condition.ComparisonOperator, value: GroveQuestionnaire.Questionnaire.Condition.Value) {
        var condition = target.enabledCondition.simplified()
        while case .all(let conditions) = condition, conditions.count == 1, let only = conditions.first {
            condition = only
        }
        guard case let .responseValueComparison(_, operation, value) = condition else {
            throw NoComparison(condition: "\(condition)")
        }
        return (operation, value)
    }

    /// The outcome the form gives the condition for the pre-filled answers; `nil` when it is unknown.
    private static func outcome(in responses: QuestionnaireResponses) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        let tasks = responses.questionnaire.sections.flatMap(\.tasks)
        let source = try #require(tasks.first { $0.id == "source" })
        let target = try #require(tasks.first { $0.id == "target" })
        let (operation, value) = try gate(of: target)
        guard ConditionAnswer.compares(value, withAnswersOf: source), ConditionAnswer.compares(operation, with: value) else {
            return nil
        }
        let answers = ConditionAnswer.answers(of: responses.responses[source.id].value, for: source)
        return answers.satisfy(operation, ConditionAnswer.recorded(value, for: source))
    }

    @Test
    func formDecidesTheGuideComparisons() throws {
        let cases = try Self.cases()
        #expect(cases.count == 37)
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let answers: [JSONObject] = if let repeated = entry["sourceAnswers"] as? [JSONObject] {
                repeated
            } else {
                [try #require(entry["sourceAnswer"] as? JSONObject)]
            }
            let condition = try #require(entry["conditionAnswer"] as? JSONObject)
            let operation = try #require(entry["operator"] as? String)
            guard !Self.unreadableAnswers.contains(id) else {
                #expect(throws: (any Error).self, "\(id)") {
                    try Self.form(condition: condition, operation: operation, answers: answers)
                }
                continue
            }
            let responses = try Self.form(condition: condition, operation: operation, answers: answers)
            let expected = entry["expected"] as? Bool
            guard Self.unrepresentableAnswers[id] == nil else {
                #expect(try Self.outcome(in: responses) != expected, "\(id)")
                continue
            }
            #expect(try Self.outcome(in: responses) == expected, "\(id)")
            // An unknown outcome leaves the item disabled.
            let target = try #require(responses.questionnaire.sections.flatMap(\.tasks).first { $0.id == "target" })
            #expect(responses.shouldEnable(task: target) == (expected == true), "\(id)")
        }
    }

    /// A condition time keeps the precision of its digits through import and export.
    @Test
    func conditionTimeKeepsItsPrecision() throws {
        let responses = try Self.form(condition: ["answerTime": "12:00:00.0"], operation: "=", answers: [["valueTime": "12:00:00"]])
        let target = try #require(responses.questionnaire.sections.flatMap(\.tasks).first { $0.id == "target" })
        let value = try Self.gate(of: target).value
        let time = try #require(GroveQuestionnaire.Questionnaire.Condition.Temporal(
            type: .time, components: DateComponents(hour: 12, minute: 0, second: 0), secondFraction: "0"
        ))
        #expect(value == .temporal(time))
        let exported = try ModelsR4.Questionnaire(responses.questionnaire)
        let gate = exported.item?.last?.enableWhen?.first?.answer
        guard case .time(let time)? = gate else {
            Issue.record("The exported gate is no time: \(String(describing: gate))")
            return
        }
        #expect(time.value?.description == "12:00:00.0")
    }

    /// A leap second in a condition follows second 59 of its minute and precedes the next minute.
    @Test(arguments: [("2017-01-01T00:00:00Z", ">", true), ("2016-12-31T23:59:59Z", "<", true), ("2017-01-01T00:00:00Z", "=", false)])
    func conditionLeapSecondPrecedesTheNextMinute(answer: String, operation: String, expected: Bool) throws {
        let responses = try Self.form(
            condition: ["answerDateTime": "2016-12-31T23:59:60Z"], operation: operation, answers: [["valueDateTime": answer]]
        )
        #expect(try Self.outcome(in: responses) == expected)
    }

    /// A dateTime answer without a time compares by the components it states, as the pair rules do, not as the first
    /// instant of its period in the device's zone.
    @Test(arguments: [
        PartialAnswer(answer: "2026-12", operation: "<", condition: "2026-12-03T09:00:00Z", expected: nil),
        PartialAnswer(answer: "2026-11", operation: "<", condition: "2026-12-01T00:30:00+01:00", expected: true),
        PartialAnswer(answer: "2026-12", operation: "=", condition: "2026-12-01T00:30:00+01:00", expected: nil),
        PartialAnswer(answer: "2026-09-01", operation: ">", condition: "2026-09-01T23:30:00-08:00", expected: false)
    ])
    func partialDateTimeAnswerComparesByItsComponents(testCase: PartialAnswer) throws {
        let (answer, operation, condition, expected) = (testCase.answer, testCase.operation, testCase.condition, testCase.expected)
        let responses = try Self.form(condition: ["answerDateTime": condition], operation: operation, answers: [["valueDateTime": answer]])
        #expect(try Self.outcome(in: responses) == expected)
    }

    /// A date and a date and time are different types, which compare with neither order.
    @Test(arguments: [("valueDate", "answerDateTime"), ("valueDateTime", "answerDate")])
    func dateAndDateTimeDoNotCompare(answerKey: String, conditionKey: String) throws {
        let responses = try Self.form(condition: [conditionKey: "2026-08-29"], operation: "=", answers: [[answerKey: "2026-08-29"]])
        #expect(try Self.outcome(in: responses) == nil)
    }

    /// A day the calendar does not have gives no outcome, also while the question has no answer.
    @Test(arguments: ["2026-02-29", "1900-02-29"])
    func impossibleConditionDateHasNoOutcome(date: String) throws {
        let responses = try Self.form(condition: ["answerDate": date], operation: "!=", answers: [])
        #expect(try Self.outcome(in: responses) == nil)
        let target = try #require(responses.questionnaire.sections.flatMap(\.tasks).first { $0.id == "target" })
        #expect(!responses.shouldEnable(task: target))
    }

    /// The pair rules leave a condition quantity without an outcome when its unit code lacks the system, which qty-3
    /// requires, or when it has a comparator. A Grove condition cannot state that, so the import refuses both.
    @Test(arguments: [
        (#"{"value": 1, "code": "kg"}"#, "The quantity of an enableWhen condition has a unit code without a system"),
        (
            #"{"value": 1, "comparator": "<", "system": "http://unitsofmeasure.org", "code": "kg"}"#,
            "The quantity of an enableWhen condition has a comparator"
        )
    ])
    func conditionQuantityWithoutOutcomeIsRefused(quantity: String, message: String) throws {
        let quantity = try JSONSerialization.jsonObject(with: Data(quantity.utf8))
        #expect {
            try Self.form(condition: ["answerQuantity": quantity], operation: "=", answers: [])
        } throws: { error in
            guard case .other(message)? = error as? GroveQuestionnaire.Questionnaire.ConversionError else {
                return false
            }
            return true
        }
    }

    /// The form leaves out the answers of a task that is not enabled, also where its enablement is unknown, so a
    /// condition reads such a question as unanswered, as the pair rules read the exported response.
    @Test(arguments: ["unchanged", "changed"])
    func questionWithUnknownEnablementCountsAsUnanswered(answer: String) throws {
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/unknown-source", "status": "active",
            "language": "en-US",
            "item": [
                ["linkId": "flag", "text": "Flag", "type": "boolean"],
                [
                    "linkId": "source", "text": "Source", "type": "string", "initial": [["valueString": answer]],
                    // A string condition on a boolean question has no outcome, so the source's enablement is unknown.
                    "enableWhen": [["question": "flag", "operator": "=", "answerString": "yes"]]
                ],
                [
                    "linkId": "target", "text": "Target", "type": "string", "required": true,
                    "enableWhen": [["question": "source", "operator": "!=", "answerString": "changed"]]
                ]
            ]
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        let questionnaire = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let tasks = questionnaire.sections.flatMap(\.tasks)
        #expect(try !responses.shouldEnable(task: #require(tasks.first { $0.id == "source" })))
        #expect(try responses.shouldEnable(task: #require(tasks.first { $0.id == "target" })))
    }
}
