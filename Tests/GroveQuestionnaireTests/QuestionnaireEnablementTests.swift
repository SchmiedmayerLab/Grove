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


// Every test reads ancestors and placements; the limit turns an endless walk into a failure.
@Suite(.timeLimit(.minutes(1)))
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

    private static func evaluate(_ enablement: QuestionnaireEnablement, _ answers: [Any] = []) throws -> QuestionnaireEnablement.Evaluation {
        try enablement.evaluate(answers: JSONSerialization.data(withJSONObject: answers))
    }

    private static func occurrences(_ items: [Any], answers: [Any] = []) throws -> [QuestionnaireEnablement.Occurrence] {
        try evaluate(enablement(items), answers).occurrences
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
        #expect(enablement.items[2].conditions.map(\.questionID) == [enablement.items[1].id])
        #expect(enablement.cycles.isEmpty)
        #expect(enablement.items.map { $0.parentID.map { enablement[$0].linkID } } == [nil, "round", "round", nil])
        #expect(enablement.items.map(\.linkID) == ["round", "played", "score", "summary"])
        #expect(enablement.items.map(\.type) == ["group", "boolean", "integer", "display"])
        #expect(enablement.items.map(\.repeats) == [true, false, false, false])
        let evaluation = try Self.evaluate(enablement, [
            ["linkId": "round", "item": [Self.answered("played", ["valueBoolean": true]), Self.answered("score", ["valueInteger": 8])]],
            ["linkId": "round", "item": [Self.answered("played", ["valueBoolean": false]), Self.answered("score", ["valueInteger": 9])]]
        ])
        let occurrences = evaluation.occurrences
        #expect(occurrences.map { enablement[$0.itemID].linkID } == ["round", "played", "score", "round", "played", "score", "summary"])
        #expect(occurrences.map { $0.parentID.map { evaluation[$0].repetition } } == [nil, 0, 0, nil, 1, 1, nil])
        #expect(Set(occurrences.map(\.id)).count == 7)
        #expect(occurrences.map(\.repetition) == [0, 0, 0, 1, 0, 0, 0])
        #expect(occurrences.map(\.reason) == [
            .unconditional, .unconditional, .conditionsMet, .unconditional, .unconditional, .conditionsNotMet, .conditionsNotMet
        ])
        #expect(occurrences[2].answers == ["QuestionnaireResponse.item[0].item[1].answer[0]"])
        #expect(occurrences[2].conditions == [.init(
            outcome: .met, sourceID: occurrences[1].id, answers: ["QuestionnaireResponse.item[0].item[0].answer[0]"]
        )])
        // The last instance of the score is the nearest one, and its answer counts as absent.
        #expect(occurrences[6].conditions == [.init(outcome: .notMet, sourceID: occurrences[5].id, answers: [])])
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
        #expect(occurrences[1].conditions == [.init(
            outcome: isAnswered ? .notMet : .met, sourceID: occurrences[0].id, answers: isAnswered ? ["QuestionnaireResponse.item[0].answer[0]"] : []
        )])
        #expect(occurrences[1...4].map(\.answerIndex) == [0, 0, nil, 0])
    }

    /// A display beneath a question is shown with it, also before an answer, while its own conditions hold.
    @Test(arguments: [nil, true, false])
    func helpTextFollowsItsQuestionAndItsConditions(answer: Bool?) throws { // swiftlint:disable:this discouraged_optional_boolean
        let items = [
            Self.item("parent", "boolean", item: [
                Self.help("help"),
                Self.help("help-button", control: "help-button"),
                Self.help("conditional", when: Self.condition("parent", "=", "answerBoolean", false)),
                Self.help("unless-yes", when: Self.condition("parent", "!=", "answerBoolean", true)),
                Self.help("flyover", control: "flyover"),
                Self.item("group", "group", item: [Self.help("group-help")])
            ])
        ]
        let answers = answer.map { [Self.answered("parent", ["valueBoolean": $0])] } ?? []
        let isEnabled = try Self.occurrences(items, answers: answers).map(\.isEnabled)
        // A group beneath the question waits for an answer, and so does everything inside it.
        #expect(isEnabled == [true, true, true, answer == false, answer != true, true, answer != nil, answer != nil])
    }

    /// The form shows a display beneath a question while its own conditions hold, also before an answer, and help without
    /// a condition as the footer.
    @Test
    func theFormHidesHelpWhoseConditionFails() throws {
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/help", "status": "active",
            "item": [Self.item("parent", "boolean", item: [
                Self.help("help"),
                Self.help("conditional", when: Self.condition("parent", "=", "answerBoolean", false)),
                Self.help("unless-yes", when: Self.condition("parent", "!=", "answerBoolean", true)),
                Self.item("note", "display")
            ])]
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource)),
            clock: questionnaireResponseTestClock
        )
        let tasks = questionnaire.sections.flatMap(\.tasks)
        #expect(tasks.map(\.id) == ["parent", "conditional", "unless-yes", "note"])
        #expect(tasks.first?.footer.base == "help")
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(tasks.dropFirst().map { responses.shouldEnable(task: $0) } == [false, true, true])
        for answer in [true, false] {
            responses.responses["parent"] = .init(value: .bool(answer))
            #expect(tasks.dropFirst().map { responses.shouldEnable(task: $0) } == [!answer, !answer, true])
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

    private static func quantity(_ value: String, code: String? = nil, unit: String? = nil, comparator: String? = nil) -> String {
        let members = [
            ("code", code), ("system", code == nil ? nil : ucum), ("unit", unit), ("comparator", comparator)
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
        let occurrences = try enablement.evaluate(answers: Data(answers.utf8)).occurrences
        let outcome: QuestionnaireEnablement.Condition.Outcome = switch comparison.outcome {
        case true?: .met
        case false?: .notMet
        case nil: .unknown
        }
        #expect(enablement.items[1].conditions.map(\.problems) == [[]])
        #expect(occurrences.count == 2)
        #expect(occurrences.last?.conditions == [
            .init(outcome: outcome, sourceID: occurrences[0].id, answers: ["QuestionnaireResponse.item[0].answer[0]"])
        ])
        #expect(occurrences.last?.isEnabled == comparison.outcome)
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
            (Self.condition("dose", "=", "answerQuantity", ["value": 5, "code": "mg"]), [.answerUnitWithoutSystem]),
            (
                Self.condition("dose", ">", "answerQuantity", ["value": 5, "comparator": "<", "system": Self.ucum, "code": "mg"]),
                [.answerWithComparator]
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
        let reasons = try Self.evaluate(enablement).occurrences.suffix(cases.count).map(\.reason)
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
        #expect(enablement.structureProblems == [.init(path: "Questionnaire.item[6]", kind: .itemNotObject)])
        #expect(enablement.expressions == [.init(
            path: "Questionnaire.item[5].extension[0]",
            url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
        )])
        #expect(enablement.items[2].conditions.map(\.problems) == [[.questionUnknown, .operatorUnknown, .answerUnreadable]])
        // The item without a linkId has no instance.
        #expect(try Self.evaluate(enablement).occurrences.map(\.reason) == [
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
        #expect(enablement.cycles.map { $0.map { enablement[$0].linkID } } == [["a", "b"], ["self"], ["outer", "inner"]])
        let unanswered = try Self.evaluate(enablement).occurrences
        #expect(unanswered.map(\.reason) == [
            .dependencyCycle, .dependencyCycle, .dependencyCycle, .dependencyCycle, .dependencyCycle,
            .conditionsNotMet, .conditionUnknown, .unconditional, .unconditional
        ])
        #expect(unanswered[0].conditions == [.init(outcome: .unknown, sourceID: nil, answers: [])])
        // With an answer, the outcome depends on whether the item in the cycle is enabled.
        let answered = try Self.evaluate(enablement, [Self.answered("a", ["valueBoolean": true])]).occurrences
        #expect(answered[5].reason == .conditionUnknown)
        #expect(answered[5].conditions == [.init(outcome: .unknown, sourceID: answered[0].id, answers: ["QuestionnaireResponse.item[0].answer[0]"])])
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

    // MARK: Answers

    /// Each part of the answers that does not count is reported, and only the answers that count are evaluated.
    @Test
    func answersThatDoNotCountAreReported() throws {
        let enablement = try Self.enablement([
            Self.item("visit", "group", item: [Self.item("note", "display"), Self.item("count", "integer", item: [Self.item("why", "string")])]),
            Self.item("flag", "boolean"),
            Self.item("day", "date")
        ])
        let evaluation = try Self.evaluate(enablement, [
            ["linkId": "visit", "answer": [["valueBoolean": true]], "item": [
                ["linkId": "note", "answer": [["valueString": "x"]]],
                [
                    "linkId": "count",
                    "answer": [
                        ["valueInteger": 1, "item": [["linkId": "why", "answer": [["valueString": "first"]]]]],
                        ["valueInteger": 2, "item": [["linkId": "why"]]]
                    ],
                    "item": [["linkId": "why"]]
                ]
            ]],
            ["linkId": "visit"],
            ["linkId": "flag", "answer": [["valueString": "yes"], ["valueBoolean": true, "valueString": "no"], ["valueBoolean": false]]],
            ["linkId": "flag"],
            ["linkId": "day", "answer": [["valueDate": "2026-02-29"]]],
            ["linkId": "unknown"]
        ])
        typealias Problem = QuestionnaireEnablement.AnswerProblem
        #expect(evaluation.answerProblems == [
            Problem(path: "QuestionnaireResponse.item[5]", kind: .itemUnknown),
            Problem(path: "QuestionnaireResponse.item[0].answer[0]", kind: .answerOnGroup),
            Problem(path: "QuestionnaireResponse.item[0].item[0].answer[0]", kind: .notAnswerable),
            Problem(path: "QuestionnaireResponse.item[0].item[1].item[0]", kind: .itemsOutsideAnswer),
            Problem(path: "QuestionnaireResponse.item[0].item[1].answer[1]", kind: .answerRepeated),
            Problem(path: "QuestionnaireResponse.item[0].item[1].answer[1].item[0]", kind: .itemsNotEvaluated),
            Problem(path: "QuestionnaireResponse.item[1]", kind: .instanceRepeated),
            Problem(path: "QuestionnaireResponse.item[2].answer[0].valueString", kind: .answerType),
            Problem(path: "QuestionnaireResponse.item[2].answer[1]", kind: .valueCount),
            Problem(path: "QuestionnaireResponse.item[3]", kind: .itemDuplicate),
            Problem(path: "QuestionnaireResponse.item[4].answer[0].valueDate", kind: .valueInvalid)
        ])
        let answers = evaluation.occurrences.map(\.answers)
        #expect(answers == [
            [], [], ["QuestionnaireResponse.item[0].item[1].answer[0]"],
            ["QuestionnaireResponse.item[0].item[1].answer[0].item[0].answer[0]"],
            ["QuestionnaireResponse.item[2].answer[2]"], ["QuestionnaireResponse.item[4].answer[0]"]
        ])
        // The nested item is placed beneath the first answer only, which is the one that counts.
        #expect(evaluation.occurrences[3].parentID == evaluation.occurrences[2].id)
    }

    @Test
    func answersBeyondTheLimitAreRefused() throws {
        let enablement = try Self.enablement([Self.item("round", "group", adding: ["repeats": true], item: [Self.item("score", "integer")])])
        let rounds = Array(repeating: ["linkId": "round"], count: 3)
        #expect(try enablement.evaluate(answers: JSONSerialization.data(withJSONObject: rounds), maximumOccurrences: 6).occurrences.count == 6)
        #expect(throws: QuestionnaireEnablement.EvaluationError.tooManyOccurrences) {
            try enablement.evaluate(answers: JSONSerialization.data(withJSONObject: rounds), maximumOccurrences: 5)
        }
        #expect(throws: QuestionnaireEnablement.EvaluationError.unreadableAnswers) {
            try enablement.evaluate(answers: Data(#"{"linkId": "round"}"#.utf8))
        }
    }

    /// A caller can lower the limit of 100,000 instances, not raise it.
    @Test
    func theLimitCannotBeRaised() throws {
        let enablement = try Self.enablement([Self.item("round", "group", adding: ["repeats": true], item: [Self.item("score", "integer")])])
        let rounds = try JSONSerialization.data(withJSONObject: Array(repeating: ["linkId": "round"], count: 50_001))
        #expect(throws: QuestionnaireEnablement.EvaluationError.tooManyOccurrences) {
            try enablement.evaluate(answers: rounds, maximumOccurrences: 200_000)
        }
    }

    @Test
    func deeplyNestedJSONIsUnreadable() throws {
        let depth = QuestionnaireEnablement.maximumNesting
        let deep = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        #expect(throws: QuestionnaireEnablement.UnreadableQuestionnaire.self) {
            try QuestionnaireEnablement(questionnaire: Data(#"{"resourceType": "Questionnaire", "item": \#(deep)}"#.utf8))
        }
        let enablement = try Self.enablement([])
        #expect(throws: QuestionnaireEnablement.EvaluationError.unreadableAnswers) {
            try enablement.evaluate(answers: Data("[\(deep)]".utf8))
        }
        let sendable: any Sendable = enablement
        #expect(sendable is QuestionnaireEnablement)
    }

    // MARK: Warnings

    /// A condition states its parts as written, and warns where it may not decide as its author intends.
    @Test
    func conditionsStateTheirPartsAndWarnings() throws {
        let enablement = try Self.enablement([
            Self.item("color", "choice", adding: ["answerOption": [["valueCoding": ["code": "red"]], ["valueCoding": ["system": "s", "code": "b"]]]]),
            Self.item("red", "display", when: Self.condition("color", "=", "answerCoding", ["code": "red"])),
            Self.item("visit", "group", adding: ["repeats": true], item: [
                Self.item("early", "display", when: Self.condition("late")),
                Self.item("late", "boolean")
            ]),
            Self.item("summary", "display", when: Self.condition("late"))
        ])
        #expect(enablement.items[0].warnings == [.optionCodingWithoutSystem(option: 0)])
        let red = try #require(enablement.items[1].conditions.first)
        #expect(red.questionLinkID == "color")
        #expect(red.operator == "=")
        #expect(red.answer?.name == "answerCoding")
        #expect(red.answer.map { String(decoding: $0.json, as: UTF8.self) } == #"{"code":"red"}"#)
        #expect(red.warnings == [.codingWithoutSystem])
        #expect(enablement.items[3].conditions.map(\.warnings) == [[.questionFollowsInRepeatContext]])
        #expect(enablement.items[5].conditions.map(\.warnings) == [[.questionRepeatsOutsideContext]])
        #expect(enablement.items.map(\.text) == ["color", "red", "visit", "early", "late", "summary"])
    }
}
