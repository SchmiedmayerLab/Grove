//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// The guide's enableWhen comparisons, decided by the form for a questionnaire imported from FHIR.
///
/// `GuideEnablementCases.json` holds the `enableWhenComparisonCases` of the pinned grove-fhir revision. Each case becomes a
/// source question, built from the case's answers, which it pre-fills, and a gated item.
@Suite(.timeLimit(.minutes(1)))
struct GuideFormComparisonTests {
    private typealias JSONObject = [String: Any]

    struct PartialAnswer: Sendable {
        let answer: String
        let operation: String
        let condition: String
        let expected: Bool? // swiftlint:disable:this discouraged_optional_boolean
    }

    /// How the form takes a case.
    private enum Route: Equatable, CustomStringConvertible {
        /// The form decides the gated item as the guide does.
        case evaluated
        /// The form decides the gated item otherwise, for the reason given: enabled, disabled, or unknown for `nil`.
        case knownLimit(String, outcome: Bool?) // swiftlint:disable:this discouraged_optional_boolean
        /// The import refuses the questionnaire, because no answer can decide the condition of `target`, for the problem.
        case refused(QuestionnaireEnablement.Condition.Problem)
        /// FHIRModels cannot decode the questionnaire.
        case undecodable
        /// The form cannot hold the answers of the case, for the reason given.
        case exception(String)

        var description: String {
            switch self {
            case .evaluated: "evaluated"
            case let .knownLimit(_, outcome): "known limit: \(outcome.map(String.init) ?? "unknown")"
            case .refused(let problem): "refused at import: \(problem)"
            case .undecodable: "not decodable"
            case .exception(let reason): "exception: \(reason)"
            }
        }
    }

    private struct NoComparison: Error {
        let condition: String
    }

    private static let leapSecond = "A dateTime answer is an instant, which has no leap second."
    private static let nineDigits = "A time answer keeps nine digits of its fraction."
    private static let droppedFraction =
        "The form restates an initial dateTime in the device's zone through its calendar components, which drop the fraction."
    private static let otherOffset = "The form restates an initial dateTime in the device's zone, here UTC, which moves it to the day of the condition."
    private static let routes: [String: Route] = [
        "date-time-leap-second-offset-equivalence": .knownLimit(leapSecond, outcome: false),
        "date-time-leap-second-before-next-minute": .knownLimit(leapSecond, outcome: false),
        "date-time-with-time-after-earlier-day": .knownLimit(otherOffset, outcome: false),
        "date-time-with-time-before-later-day": .knownLimit(otherOffset, outcome: false),
        "time-fractional-precision-determinate-order": .knownLimit("A time answer keeps no trailing zero of its fraction.", outcome: nil),
        "not-equal-equal-and-indeterminate-answers-is-false": .exception("A date question holds one answer."),
        "quantity-comparator-answer-equality-is-indeterminate": .exception("An initial quantity has no comparator."),
        "quantity-comparator-answer-order-is-indeterminate": .exception("An initial quantity has no comparator."),
        "time-long-fraction-differs-after-a-halfway-digit": .knownLimit(nineDigits, outcome: nil),
        "time-long-fraction-differs-in-the-last-digit": .knownLimit(nineDigits, outcome: nil),
        "date-time-long-fraction-compares-every-digit": .knownLimit(droppedFraction, outcome: nil),
        "date-time-fraction-equal-across-offsets": .knownLimit(droppedFraction, outcome: nil),
        "malformed-temporal-answer-keeps-inequality-indeterminate": .knownLimit(
            "The import reads the initial time 23:59:60.0 as valid.",
            outcome: true
        ),
        "quantity-equality-uses-uncoded-display-unit": .knownLimit(
            "An initial quantity whose unit is only text loses that unit, so the form compares it as a quantity without one.",
            outcome: false
        ),
        "fractional-leap-second-is-not-admitted": .undecodable,
        "leap-second-with-zero-fraction-is-invalid": .refused(.answerUnreadable),
        "date-and-date-time-are-not-interchangeable": .refused(.answerTypeMismatch),
        "strings-do-not-use-lexical-order": .refused(.answerUnordered),
        "invalid-calendar-date-is-indeterminate": .refused(.answerUnreadable),
        "quantity-comparator-condition-is-indeterminate": .refused(.answerWithComparator),
        "quantity-comparator-condition-order-is-indeterminate": .refused(.answerWithComparator),
        "quantity-condition-without-system-is-indeterminate": .refused(.answerUnitWithoutSystem),
        "quantity-condition-without-system-order-is-indeterminate": .refused(.answerUnitWithoutSystem)
    ]

    /// What the form gives where it cannot hold the answers of a case as the guide states them.
    private static let exceptionResults: [String: String] = [
        // The second answer is not held, so the first decides alone: a month compared with a day is unknown.
        "not-equal-equal-and-indeterminate-answers-is-false": "exception: 1 of 2 answers held, 2026-8-none, unknown",
        // Without its comparator, the initial quantity equals the value and is ordered against it.
        "quantity-comparator-answer-equality-is-indeterminate": "known limit: true",
        "quantity-comparator-answer-order-is-indeterminate": "known limit: true"
    ]

    /// The options of a choice that has no answer; the case names one of them.
    private static let unansweredOptions = ["a", "b"].map { ["system": "https://example.org/codes", "code": $0] }

    private static func cases() throws -> [JSONObject] {
        let url = try #require(Bundle.module.url(forResource: "GuideEnablementCases", withExtension: "json"))
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
        return try #require(fixture["enableWhenComparisonCases"] as? [JSONObject])
    }

    /// The source question, of the type of its answers, which it takes as initial values or selected options.
    private static func source(answers: [JSONObject]) throws -> JSONObject {
        guard let first = answers.first else {
            let options = unansweredOptions.map { ["valueCoding": $0] as JSONObject }
            return ["linkId": "source", "text": "Source", "type": "choice", "answerOption": options]
        }
        let key = try #require(first.keys.first { $0.hasPrefix("value") })
        let type = String(key.dropFirst("value".count))
        var source: JSONObject = [
            "linkId": "source", "text": "Source", "type": type == "Coding" ? "choice" : type.prefix(1).lowercased() + type.dropFirst()
        ]
        if answers.count > 1 {
            source["repeats"] = true
        }
        if type == "Coding" {
            source["answerOption"] = answers.map { ["valueCoding": $0[key] as Any, "initialSelected": true] as JSONObject }
            return source
        }
        // Only a coded unit can be declared; a unit that is only text stays with the initial answer.
        if let quantity = first["valueQuantity"] as? JSONObject, quantity["code"] != nil {
            var unit: JSONObject = [:]
            for (from, to) in [("system", "system"), ("code", "code"), ("unit", "display")] {
                unit[to] = quantity[from]
            }
            source["extension"] = [["url": "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption", "valueCoding": unit] as JSONObject]
        }
        source["initial"] = answers
        return source
    }

    private static func resource(condition: JSONObject, operation: String, answers: [JSONObject]) throws -> ModelsR4.Questionnaire {
        try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: data(condition: condition, operation: operation, answers: answers))
    }

    /// The JSON of the questionnaire that gates `target` on `source`.
    private static func data(condition: JSONObject, operation: String, answers: [JSONObject]) throws -> Data {
        var gate = condition
        gate["question"] = "source"
        gate["operator"] = operation
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/guide-comparison", "version": "1.0.0",
            "status": "active", "language": "en-US",
            "item": [
                try source(answers: answers),
                ["linkId": "target", "text": "Target", "type": "string", "enableWhen": [gate]]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: resource)
    }

    private static func form(condition: JSONObject, operation: String, answers: [JSONObject]) throws -> QuestionnaireResponses {
        let resource = try resource(condition: condition, operation: operation, answers: answers)
        return QuestionnaireResponses(questionnaire: try GroveQuestionnaire.Questionnaire(resource, clock: questionnaireResponseTestClock))
    }

    /// The one comparison of the gate.
    private static func gate(of target: GroveQuestionnaire.Questionnaire.Task) throws -> GroveQuestionnaire.Questionnaire.Condition.Value {
        guard case let .responseValueComparison(_, _, value) = target.enabledCondition.simplified() else {
            throw NoComparison(condition: "\(target.enabledCondition)")
        }
        return value
    }

    /// Whether the form enables the gated item for the pre-filled answers; `nil` when that is unknown.
    private static func outcome(in responses: QuestionnaireResponses) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        let target = try #require(responses.questionnaire.sections.flatMap(\.tasks).first { $0.id == "target" })
        // The evaluation stays within its limits, and reads an enabled source.
        let evaluation = responses.evaluateEnablement()
        #expect(!evaluation.isBeyondLimit)
        let form = responses.enablementRules
        let state = { (id: String) in evaluation.items.indices.first { form.items[evaluation.items[$0]].id == id }.map { evaluation.states[$0] } }
        #expect(state("source") == .enabled)
        switch try #require(state("target")) {
        case .unknown:
            // An item whose enablement is unknown is not shown, and is the first undecided item.
            #expect(!responses.shouldEnable(task: target))
            #expect(responses.firstUndecidedItem()?.id == "target")
            return nil
        case let decided:
            #expect(responses.firstUndecidedItem() == nil)
            #expect(responses.shouldEnable(task: target) == (decided == .enabled))
            return decided == .enabled
        }
    }

    /// How the form takes the case, and what it gives the gated item.
    private static func route(of entry: JSONObject) throws -> Route {
        let answers = try entry["sourceAnswers"] as? [JSONObject] ?? [#require(entry["sourceAnswer"] as? JSONObject)]
        let condition = try #require(entry["conditionAnswer"] as? JSONObject)
        let operation = try #require(entry["operator"] as? String)
        // Building the JSON must succeed; only FHIRModels' decoding of it may fail, with its own errors.
        let data = try Self.data(condition: condition, operation: operation, answers: answers)
        let resource: ModelsR4.Questionnaire
        do {
            resource = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: data)
        } catch {
            // Only the leap second may be what FHIRModels refuses: the same questionnaire a second earlier decodes.
            let control = String(decoding: data, as: UTF8.self).replacingOccurrences(of: ":60.", with: ":59.")
            _ = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: Data(control.utf8))
            return .undecodable
        }
        let responses: QuestionnaireResponses
        do {
            responses = QuestionnaireResponses(questionnaire: try GroveQuestionnaire.Questionnaire(resource, clock: questionnaireResponseTestClock))
        } catch let GroveQuestionnaire.Questionnaire.ConversionError.unevaluableCondition(taskLinkId, question, problem)
                    where taskLinkId == "target" && question == "source" {
            return .refused(problem)
        }
        let source = try #require(responses.questionnaire.sections.flatMap(\.tasks).first { $0.id == "source" })
        let value = responses.responses["source"].value
        var selected: [EnablementValue] = []
        var units: [ExactText: GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig.UnitOption] = [:]
        switch source.kind.variant {
        case .choice(let config):
            selected = FormChoiceOptions(config).selection(of: value.choiceValue.selectedOptions).values
        case .numeric(let config):
            units = Dictionary(config.unitOptions.map { (ExactText($0.code), $0) }) { first, _ in first }
        default:
            break
        }
        let answered = EnablementValue.answers(of: value, for: source, selected: selected, units: units)
        if answered.count != answers.count {
            // Which answer is held, and what the form then gives the gated item.
            var held = ""
            if case .date(let components) = value {
                held = [components.year, components.month, components.day].map { $0.map(String.init) ?? "none" }.joined(separator: "-")
            }
            let outcome = try outcome(in: responses).map(String.init) ?? "unknown"
            return .exception("\(answered.count) of \(answers.count) answers held, \(held), \(outcome)")
        }
        let outcome = try outcome(in: responses)
        return outcome == entry["expected"] as? Bool ? .evaluated : .knownLimit("", outcome: outcome)
    }

    @Test
    func formDecidesTheGuideComparisons() throws {
        let cases = try Self.cases()
        #expect(cases.count == 74)
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let expected = Self.routes[id] ?? .evaluated
            let actual = try Self.route(of: entry)
            switch (expected, actual) {
            case let (.knownLimit(_, outcome), .knownLimit(_, actualOutcome)):
                #expect(actualOutcome == outcome, "\(id): \(actual)")
            case (.exception, _):
                #expect(actual.description == Self.exceptionResults[id], "\(id): \(actual)")
            default:
                #expect(actual == expected, "\(id): \(actual)")
            }
        }
    }

    /// A condition time keeps the precision of its digits through import and export.
    @Test
    func conditionTimeKeepsItsPrecision() throws {
        let responses = try Self.form(condition: ["answerTime": "12:00:00.0"], operation: "=", answers: [["valueTime": "12:00:00"]])
        let target = try #require(responses.questionnaire.sections.flatMap(\.tasks).first { $0.id == "target" })
        let value = try Self.gate(of: target)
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

    /// The answers of a question whose enablement is unknown count as absent where that decides a condition the same way
    /// as the answers do, as the pair rules read the exported response; otherwise the condition is unknown.
    @Test(arguments: [("unchanged", true), ("changed", nil)] as [(String, Bool?)]) // swiftlint:disable:this discouraged_optional_boolean
    func questionWithUnknownEnablementDecidesOnlyWhereItsAnswersDoNotMatter(
        answer: String,
        expected: Bool? // swiftlint:disable:this discouraged_optional_boolean
    ) throws {
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/unknown-source", "status": "active",
            "language": "en-US",
            "item": [
                ["linkId": "day", "text": "Day", "type": "date", "initial": [["valueDate": "2026-09-01"]]],
                [
                    "linkId": "source", "text": "Source", "type": "string", "initial": [["valueString": answer]],
                    // A day has no order relative to its month, so the source's enablement is unknown.
                    "enableWhen": [["question": "day", "operator": ">", "answerDate": "2026-09"]]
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
        #expect(responses.firstUndecidedItem()?.id == "source")
        let target = try #require(tasks.first { $0.id == "target" })
        #expect(responses.shouldEnable(task: target) == (expected == true))
        let evaluation = responses.evaluateEnablement()
        #expect(evaluation.states.last == (expected == nil ? .unknown : .enabled))
    }
}
