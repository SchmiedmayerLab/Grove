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
struct GuideFormComparisonTests {
    private typealias JSONObject = [String: Any]

    /// The cases whose answers the form cannot hold, so that they never reach a condition.
    private static let unrepresentableAnswers: [String: String] = [
        "date-time-leap-second-offset-equivalence": "A dateTime answer is an instant, which has no leap second.",
        "date-time-leap-second-before-next-minute": "A dateTime answer is an instant, which has no leap second.",
        "fractional-leap-second-is-not-admitted": "The FHIR model refuses the time.",
        "date-and-date-time-are-not-interchangeable": "A dateTime question has no date answer."
    ]

    private static let types = [
        "answerDate": "date", "answerDateTime": "dateTime", "answerTime": "time", "answerString": "string",
        "answerQuantity": "quantity", "answerCoding": "choice"
    ]

    private static func cases() throws -> [JSONObject] {
        let url = try #require(Bundle.module.url(forResource: "GuideEnableWhen99", withExtension: "json"))
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
        return try #require(fixture["comparisons"] as? [JSONObject])
    }

    private static func source(condition: JSONObject, answers: [JSONObject]) throws -> JSONObject {
        let key = try #require(condition.keys.first { $0.hasPrefix("answer") })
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
                "valueCoding": ["system": try #require(quantity["system"]), "code": try #require(quantity["code"])]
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
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/guide-comparison", "status": "active",
            "language": "en-US",
            "item": [
                try source(condition: condition, answers: answers),
                ["linkId": "target", "text": "Target", "type": "string", "enableWhen": [gate]]
            ]
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        let questionnaire = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        return QuestionnaireResponses(questionnaire: questionnaire)
    }

    /// The outcome the form gives the condition for the pre-filled answers; `nil` when it is unknown.
    private static func outcome(in responses: QuestionnaireResponses) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        let tasks = responses.questionnaire.sections.flatMap(\.tasks)
        let source = try #require(tasks.first { $0.id == "source" })
        let target = try #require(tasks.first { $0.id == "target" })
        guard case let .responseValueComparison(_, operation, value) = target.enabledCondition else {
            Issue.record("The gate is no comparison: \(target.enabledCondition)")
            return nil
        }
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
            guard Self.unrepresentableAnswers[id] == nil else {
                continue
            }
            let answers: [JSONObject] = if let repeated = entry["sourceAnswers"] as? [JSONObject] {
                repeated
            } else {
                [try #require(entry["sourceAnswer"] as? JSONObject)]
            }
            let responses = try Self.form(
                condition: try #require(entry["conditionAnswer"] as? JSONObject),
                operation: try #require(entry["operator"] as? String),
                answers: answers
            )
            let expected = entry["expected"] as? Bool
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
        guard case let .responseValueComparison(_, _, value) = target.enabledCondition else {
            Issue.record("The gate is no comparison")
            return
        }
        #expect(value == .date(DateComponents(hour: 12, minute: 0, second: 0), secondFraction: "0"))
        let exported = try ModelsR4.Questionnaire(responses.questionnaire)
        let gate = exported.item?.last?.enableWhen?.first?.answer
        guard case .time(let time)? = gate else {
            Issue.record("The exported gate is no time: \(String(describing: gate))")
            return
        }
        #expect(time.value?.description == "12:00:00.0")
    }

    /// FHIR requires a system with a unit code, and the guide equals no answer with a Quantity that lacks it.
    @Test
    func conditionUnitCodeNeedsItsSystem() throws {
        #expect(throws: (any Error).self) {
            try Self.form(condition: ["answerQuantity": ["value": 1, "code": "kg"]], operation: "=", answers: [])
        }
    }

    /// A condition reads a question whose own enablement is unknown only when the answers do not change its outcome.
    @Test(arguments: [("unchanged", true), ("changed", false)])
    func questionWithUnknownEnablement(answer: String, isEnabled: Bool) throws {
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
                    "linkId": "target", "text": "Target", "type": "string",
                    "enableWhen": [["question": "source", "operator": "!=", "answerString": "changed"]]
                ]
            ]
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        let questionnaire = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let tasks = questionnaire.sections.flatMap(\.tasks)
        #expect(try !responses.shouldEnable(task: #require(tasks.first { $0.id == "source" })))
        #expect(try responses.shouldEnable(task: #require(tasks.first { $0.id == "target" })) == isEnabled)
    }
}
