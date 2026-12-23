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

// The scenarios spell out FHIR JSON, so that they stay comparable with the shared questionnaire scenarios.
// swiftlint:disable multiline_literal_brackets type_contents_order


@Suite
struct QuestionnaireEnablementTests {
    private typealias JSONObject = [String: Any]
    private typealias Reason = QuestionnaireEnablement.Occurrence.Reason

    private static let ucum = "http://unitsofmeasure.org"
    private static var enableWhenExpression: JSONObject {
        [
            "url": "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
            "valueExpression": ["language": "text/fhirpath", "expression": "true"]
        ]
    }

    private static func enablement(_ items: [Any]) throws -> QuestionnaireEnablement {
        try QuestionnaireEnablement(questionnaire: JSONSerialization.data(withJSONObject: ["resourceType": "Questionnaire", "item": items]))
    }

    private static func responseItems(_ items: [JSONObject]) throws -> [QuestionnaireResponseItem] {
        try JSONDecoder().decode([QuestionnaireResponseItem].self, from: JSONSerialization.data(withJSONObject: items))
    }

    private static func occurrences(_ items: [Any], answers: [JSONObject] = []) throws -> [QuestionnaireEnablement.Occurrence] {
        try enablement(items).occurrences(answeredBy: responseItems(answers))
    }

    private static func item(_ linkId: String, _ type: String, when conditions: JSONObject..., adding members: JSONObject = [:], item: [JSONObject] = []) -> JSONObject {
        var result = members
        result["linkId"] = linkId
        result["type"] = type
        result["text"] = linkId
        if !conditions.isEmpty {
            result["enableWhen"] = conditions
        }
        if !item.isEmpty {
            result["item"] = item
        }
        return result
    }

    private static func help(_ linkId: String, control: String = "help", when conditions: JSONObject...) -> JSONObject {
        var result = item(linkId, "display")
        if !conditions.isEmpty {
            result["enableWhen"] = conditions
        }
        result["extension"] = [[
            "url": "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl",
            "valueCodeableConcept": ["coding": [["system": "http://hl7.org/fhir/questionnaire-item-control", "code": control]]]
        ]]
        return result
    }

    private static func condition(_ question: String, _ operation: String = "=", _ key: String = "answerBoolean", _ value: Any = true) -> JSONObject {
        ["question": question, "operator": operation, key: value]
    }

    private static func answered(_ linkId: String, _ answers: JSONObject...) -> JSONObject {
        ["linkId": linkId, "answer": answers]
    }

    // MARK: Occurrences

    @Test
    func occurrencesStateTheirPlaceAndReason() throws {
        let items = [
            Self.item("round", "group", adding: ["repeats": true], item: [
                Self.item("played", "boolean"),
                Self.item("score", "integer", when: Self.condition("played"))
            ]),
            Self.item("summary", "display", when: Self.condition("score", ">", "answerInteger", 5))
        ]
        let enablement = try Self.enablement(items)
        #expect(enablement.items.map(\.path) == [
            "Questionnaire.item[0]", "Questionnaire.item[0].item[0]", "Questionnaire.item[0].item[1]", "Questionnaire.item[1]"
        ])
        #expect(enablement.items[2].conditions.map(\.question) == [1])
        #expect(enablement.cycles.isEmpty)
        let occurrences = try enablement.occurrences(answeredBy: Self.responseItems([
            ["linkId": "round", "item": [Self.answered("played", ["valueBoolean": true]), Self.answered("score", ["valueInteger": 8])]],
            ["linkId": "round", "item": [Self.answered("played", ["valueBoolean": false]), Self.answered("score", ["valueInteger": 9])]]
        ]))
        #expect(occurrences.map(\.item) == [0, 1, 2, 0, 1, 2, 3])
        #expect(occurrences.map(\.parent) == [nil, 0, 0, nil, 3, 3, nil])
        #expect(occurrences.map(\.repetition) == [0, 0, 0, 1, 0, 0, 0])
        #expect(occurrences.map(\.responsePath) == [
            "QuestionnaireResponse.item[0]", "QuestionnaireResponse.item[0].item[0]", "QuestionnaireResponse.item[0].item[1]",
            "QuestionnaireResponse.item[1]", "QuestionnaireResponse.item[1].item[0]", "QuestionnaireResponse.item[1].item[1]", nil
        ])
        #expect(occurrences.map(\.reason) == [
            .unconditional, .unconditional, .conditionsMet, .unconditional, .unconditional, .conditionsNotMet, .conditionsNotMet
        ])
        // The last instance of the score is the nearest one, and its answer counts as absent.
        #expect(occurrences[6].conditions == [.init(outcome: false, source: 5)])
    }

    /// An item beneath a question needs the question's answer, whatever its own condition gives.
    @Test(arguments: [false, true])
    func itemsBeneathAQuestionNeedItsAnswer(isAnswered: Bool) throws {
        let items = [
            Self.item("smokes", "boolean", item: [
                Self.item("reason", "string", when: Self.condition("smokes", "exists", "answerBoolean", false)),
                Self.item("details", "group", item: [Self.item("years", "integer")]),
                Self.item("expression", "string", adding: ["extension": [Self.enableWhenExpression]])
            ]),
            Self.item("no-years", "display", when: Self.condition("years", "exists", "answerBoolean", false))
        ]
        let occurrences = try Self.occurrences(items, answers: isAnswered ? [Self.answered("smokes", ["valueBoolean": true])] : [])
        #expect(occurrences.map(\.reason) == (isAnswered
            ? [.unconditional, .conditionsNotMet, .unconditional, .unconditional, .expressionUnknown, .conditionsMet]
            : [.unconditional, .parentUnanswered, .parentUnanswered, .ancestorDisabled, .parentUnanswered, .conditionsMet]))
        #expect(occurrences[1].conditions == [.init(outcome: !isAnswered, source: 0)])
        #expect(occurrences[1...4].map(\.answerIndex) == [0, 0, nil, 0])
    }

    /// Help text is shown with its question. A condition of its own makes it an item like any other, and can hide it.
    @Test(arguments: [nil, true, false])
    func helpTextFollowsItsQuestionAndItsConditions(answer: Bool?) throws { // swiftlint:disable:this discouraged_optional_boolean
        let items = [
            Self.item("parent", "boolean", item: [
                Self.help("help"),
                Self.help("help-button", control: "help-button"),
                Self.help("conditional", when: Self.condition("parent", "=", "answerBoolean", false)),
                Self.help("flyover", control: "flyover"),
                Self.item("group", "group", item: [Self.help("group-help")])
            ])
        ]
        let answers = answer.map { [Self.answered("parent", ["valueBoolean": $0])] } ?? []
        let isEnabled = try Self.occurrences(items, answers: answers).map(\.isEnabled)
        #expect(isEnabled == [true, true, true, answer == false, answer != nil, answer != nil, answer != nil])
    }

    /// The form shows help with a condition of its own only while the condition holds, and other help as the footer.
    @Test
    func theFormHidesHelpWhoseConditionFails() throws {
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/help", "status": "active",
            "item": [Self.item("parent", "boolean", item: [
                Self.help("help"), Self.help("conditional", when: Self.condition("parent", "=", "answerBoolean", false))
            ])]
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource)),
            clock: questionnaireResponseTestClock
        )
        let tasks = questionnaire.sections.flatMap(\.tasks)
        #expect(tasks.map(\.id) == ["parent", "conditional"])
        #expect(tasks.first?.footer.base == "help")
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        for answer in [true, false] {
            responses.responses["parent"] = .init(value: .bool(answer))
            #expect(try responses.shouldEnable(task: #require(tasks.last)) == !answer)
        }
    }

    // MARK: Comparisons

    struct Comparison: Sendable, CustomTestStringConvertible {
        let type: String
        let answer: String
        let operation: String
        let expected: String
        let outcome: Bool? // swiftlint:disable:this discouraged_optional_boolean

        var testDescription: String { "\(answer) \(operation) \(expected)" }

        init(_ type: String, _ answer: String, _ operation: String, _ expected: String, _ outcome: Bool?) { // swiftlint:disable:this discouraged_optional_boolean
            self.type = type
            self.answer = answer
            self.operation = operation
            self.expected = expected
            self.outcome = outcome
        }
    }

    private static func quantity(_ value: String, code: String? = nil, system: String? = ucum, unit: String? = nil, comparator: String? = nil) -> String {
        let members = [
            ("code", code), ("system", code == nil ? nil : system), ("unit", unit), ("comparator", comparator)
        ].compactMap { name, text in text.map { #", "\#(name)": "\#($0)""# } }
        return #"{"value": \#(value)\#(members.joined())}"#
    }

    static let comparisons: [Comparison] = [
        // Numbers compare by their exact value.
        .init("decimal", "0.30000000000000001", "=", "0.3", false),
        .init("decimal", "0.30000000000000001", ">", "0.3", true),
        .init("decimal", "80.0", "=", "80", true),
        // A time covers the range its digits leave open.
        .init("time", #""12:00:00""#, "=", #""12:00:00.0""#, nil),
        .init("time", #""12:00:00""#, "<", #""12:00:00.5""#, nil),
        .init("time", #""12:00:01""#, ">", #""12:00:00.5""#, true),
        .init("dateTime", #""2016-12-31T23:59:60Z""#, "<", #""2017-01-01T00:00:00Z""#, true),
        .init("dateTime", #""2026-12-02T09:00:00Z""#, "=", #""2026-12-02""#, true),
        .init("date", #""2026-12""#, "=", #""2026-12-02""#, nil),
        // Coded units decide by system and code, and only they give an order.
        .init("quantity", quantity("38.5", code: "Cel", unit: "C"), ">", quantity("38", code: "Cel", unit: "Celsius"), true),
        .init("quantity", quantity("38.5", code: "Cel"), ">", quantity("38", code: "Cel", system: nil), nil),
        .init("quantity", quantity("1", code: "kg"), "=", quantity("1", code: "kg", system: nil), false),
        .init("quantity", quantity("1", code: "kg"), "!=", quantity("1000", code: "g"), true),
        .init("quantity", quantity("1", code: "kg"), "<", quantity("1000", code: "g"), nil),
        .init("quantity", quantity("2", unit: "kg"), "=", quantity("2", unit: "kg"), true),
        .init("quantity", quantity("2", unit: "kg"), ">", quantity("1", unit: "kg"), nil),
        .init("quantity", quantity("2"), ">", quantity("1"), nil),
        // A quantity with a comparator is a bound: a value below 5 can be anything below 5.
        .init("quantity", quantity("5", code: "mg", comparator: "<"), "=", quantity("5", code: "mg"), nil),
        .init("quantity", quantity("5", code: "mg", comparator: "<"), ">=", quantity("5", code: "mg"), nil),
        .init("quantity", quantity("5", code: "mg", comparator: "<"), "!=", quantity("5", code: "mg"), nil)
    ]

    @Test(arguments: comparisons)
    func comparesByValuePrecisionAndUnit(comparison: Comparison) throws {
        let suffix = comparison.type.prefix(1).uppercased() + comparison.type.dropFirst()
        let questionnaire = """
            {"resourceType": "Questionnaire", "item": [
                {"linkId": "question", "type": "\(comparison.type)"},
                {"linkId": "gated", "type": "display", "enableWhen": [
                    {"question": "question", "operator": "\(comparison.operation)", "answer\(suffix)": \(comparison.expected)}
                ]}
            ]}
            """
        let answers = #"[{"linkId": "question", "answer": [{"value\#(suffix)": \#(comparison.answer)}]}]"#
        let enablement = try QuestionnaireEnablement(questionnaire: Data(questionnaire.utf8))
        let responseItems = try JSONDecoder().decode([QuestionnaireResponseItem].self, from: Data(answers.utf8))
        let gated = try #require(try enablement.occurrences(answeredBy: responseItems).last)
        #expect(enablement.items[1].conditions.map(\.problems) == [[]])
        #expect(gated.conditions == [.init(outcome: comparison.outcome, source: 0)])
        #expect(gated.isEnabled == comparison.outcome)
    }

    // MARK: Problems

    @Test
    func conditionsStateWhyTheyCannotBeEvaluated() throws {
        typealias Problem = QuestionnaireEnablement.Condition.Problem
        let cases: [(JSONObject, [Problem])] = [
            (Self.condition("flag"), []),
            (Self.condition("missing"), [.questionUnknown]),
            (["operator": "=", "answerBoolean": true], [.questionUnknown]),
            (Self.condition("shared"), [.questionAmbiguous]),
            (Self.condition("section", "exists"), [.questionNotAnswerable]),
            (Self.condition("clinic", "exists"), [.questionNotAnswerable]),
            (Self.condition("flag", "~"), [.operatorUnknown]),
            (["question": "flag", "operator": "="], [.answerUnreadable]),
            (["question": "flag", "operator": "=", "answerBoolean": true, "answerString": "yes"], [.answerUnreadable]),
            (Self.condition("day", "=", "answerDate", "2026-02-30"), [.answerUnreadable]),
            (Self.condition("day", "=", "answerDate", "2026-02-20T10:00:00Z"), [.answerUnreadable]),
            (Self.condition("count", "=", "answerInteger", 1.5), [.answerUnreadable]),
            (Self.condition("flag", "exists", "answerString", "yes"), [.answerTypeMismatch]),
            (Self.condition("flag", "=", "answerInteger", 1), [.answerTypeMismatch]),
            (Self.condition("flag", ">"), [.answerUnordered]),
            (Self.condition("color", "=", "answerCoding", ["system": "https://example.org"]), [.answerIncomplete]),
            (Self.condition("dose", ">", "answerQuantity", ["system": Self.ucum, "code": "mg"]), [.answerIncomplete]),
            (
                Self.condition("dose", ">", "answerQuantity", ["value": 5, "comparator": "<", "system": Self.ucum, "code": "mg"]),
                [.answerIncomplete]
            )
        ]
        let questions = [
            Self.item("flag", "boolean"), Self.item("shared", "boolean"), Self.item("clinic", "reference"), Self.item("day", "date"),
            Self.item("count", "integer"), Self.item("color", "choice"), Self.item("dose", "quantity"),
            Self.item("section", "group", item: [Self.item("shared", "boolean")])
        ]
        let gated = cases.enumerated().map { Self.item("gated-\($0)", "display", when: $1.0) }
        let enablement = try Self.enablement(questions + gated)
        let conditions = enablement.items.flatMap(\.conditions)
        #expect(conditions.count == cases.count)
        for (condition, testCase) in zip(conditions, cases) {
            #expect(condition.problems == testCase.1, "\(testCase.0)")
        }
        let reasons = try enablement.occurrences(answeredBy: []).suffix(cases.count).map(\.reason)
        #expect(reasons == [.conditionsNotMet] + Array(repeating: .conditionUnknown, count: cases.count - 1))
    }

    @Test
    func malformedEnablementIsUnknown() throws {
        let both = Self.item("both", "string", when: Self.condition("flag"), adding: ["extension": [Self.enableWhenExpression]])
        let enablement = try Self.enablement([
            Self.item("flag", "boolean"),
            Self.item("list", "string", adding: ["enableWhen": Self.condition("flag")]),
            Self.item("entry", "string", adding: ["enableWhen": ["flag"]]),
            Self.item("behavior", "string", adding: ["enableBehavior": true]),
            Self.item("several", "string", when: Self.condition("flag"), Self.condition("flag")),
            both,
            "not an item",
            ["type": "display"]
        ])
        #expect(enablement.items.map(\.problems) == [
            [], [.conditionsUnreadable], [], [.behaviorUnknown], [.behaviorMissing], [.conditionsAndExpression], []
        ])
        #expect(enablement.items.last?.path == "Questionnaire.item[7]")
        #expect(enablement.items[2].conditions.map(\.problems) == [[.questionUnknown, .operatorUnknown, .answerUnreadable]])
        // The item without a linkId has no instance.
        #expect(try enablement.occurrences(answeredBy: []).map(\.reason) == [
            .unconditional, .conditionUnknown, .conditionUnknown, .conditionUnknown, .conditionUnknown, .expressionUnknown
        ])
    }

    @Test(arguments: ["", "[]", #"{"resourceType": "Patient"}"#])
    func otherDataIsUnreadable(text: String) {
        #expect(throws: QuestionnaireEnablement.UnreadableQuestionnaire.self) {
            try QuestionnaireEnablement(questionnaire: Data(text.utf8))
        }
    }

    /// Each cycle is one list. An item within a group that has the same linkId is a different item, not a cycle.
    @Test
    func cyclesListTheItemsThatDependOnThemselves() throws {
        let enablement = try Self.enablement([
            Self.item("a", "boolean", when: Self.condition("b", "exists")),
            Self.item("b", "boolean", when: Self.condition("a", "exists")),
            Self.item("self", "boolean", when: Self.condition("self")),
            Self.item("outer", "group", when: Self.condition("inner"), item: [Self.item("inner", "boolean")]),
            Self.item("after", "display", when: Self.condition("a", "exists")),
            Self.item("mismatched", "boolean", when: Self.condition("mismatched", "=", "answerInteger", 1)),
            Self.item("same", "group", item: [Self.item("same", "string")])
        ])
        #expect(enablement.cycles == [[0, 1], [2], [3, 4]])
        let unanswered = try enablement.occurrences(answeredBy: [])
        #expect(unanswered.map(\.reason) == [
            .dependencyCycle, .dependencyCycle, .dependencyCycle, .dependencyCycle, .dependencyCycle,
            .conditionsNotMet, .conditionUnknown, .unconditional, .unconditional
        ])
        #expect(unanswered[0].conditions == [.init(outcome: nil, source: nil)])
        // With an answer, the outcome depends on whether the item in the cycle is enabled.
        let answered = try enablement.occurrences(answeredBy: Self.responseItems([Self.answered("a", ["valueBoolean": true])]))
        #expect(answered[5].reason == .conditionUnknown)
        #expect(answered[5].conditions == [.init(outcome: nil, source: 0)])
    }

    /// An unknown enclosing item leaves an item unknown, unless its own condition already hides it.
    @Test
    func anUnknownAncestorIsUnknownToItsItems() throws {
        let gated = Self.item("gated", "group", adding: ["extension": [Self.enableWhenExpression]], item: [
            Self.item("child", "string"), Self.item("hidden", "display", when: Self.condition("flag"))
        ])
        let occurrences = try Self.occurrences([Self.item("flag", "boolean"), gated], answers: [Self.answered("flag", ["valueBoolean": false])])
        #expect(occurrences.map(\.reason) == [.unconditional, .expressionUnknown, .ancestorUnknown, .conditionsNotMet])
    }
}
