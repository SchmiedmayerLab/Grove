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
import Synchronization
import Testing


/// The work of a thread and its result. The thread takes the work out before it signals, so that what the work captured is
/// released on the thread before the caller goes on, never after it, when the caller may have released the rest.
private final class ThreadWork<Value>: @unchecked Sendable {
    private var body: (() throws -> Value)?
    var result: Result<Value, any Error>?

    init(_ body: @escaping () throws -> Value) {
        self.body = body
    }

    func run() {
        guard let body else {
            return
        }
        self.body = nil
        result = Result { try body() }
    }
}


/// Runs `body` on a thread with a stack of `kilobytes`: by default what concurrent work of an app has on Apple platforms.
func onThread<Value>(withStack kilobytes: Int = 544, _ body: @escaping () throws -> Value) throws -> Value {
    let work = ThreadWork(body)
    let finished = DispatchSemaphore(value: 0)
    let thread = Thread {
        work.run()
        finished.signal()
    }
    thread.stackSize = kilobytes * 1024
    thread.start()
    finished.wait()
    return try #require(work.result).get()
}


/// How often one test's growing follow-up tasks were asked for.
private final class GrowingRecord: Hashable, @unchecked Sendable {
    var timesAsked = 0

    static func == (lhs: GrowingRecord, rhs: GrowingRecord) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

/// Follow-up tasks that are none the first time they are asked for, as in validation, and a level deeper without end
/// afterwards.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct GrowingConfig: QuestionKindConfig {
    let level: Int
    let record: GrowingRecord

    var followUpTasks: [GroveQuestionnaire.Questionnaire.Task] {
        record.timesAsked += 1
        guard record.timesAsked > 1 else {
            return []
        }
        let next = GrowingConfig(level: level + 1, record: record)
        return [.init(id: "q\(level + 1)", title: "Q", kind: .custom(GrowingKind.self, config: next))]
    }
}

/// A kind written into FHIR as a string question.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct GrowingKind: QuestionKindDefinitionWithFHIREncodingSupport {
    static func validate(response: QuestionnaireResponses.Response, for config: GrowingConfig) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }

    static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> QuestionnaireItemType {
        .string
    }

    static func fhirItemExtensions(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [Extension] {
        []
    }

    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [QuestionnaireResponseItemAnswer] {
        []
    }
}


/// Cases in which the form, the pair rules and the evaluation of enablement have to agree, and the limits that keep the
/// evaluation of large input short.
@Suite(.timeLimit(.minutes(1)))
struct EnablementConsistencyTests {
    private typealias JSONObject = [String: Any]
    private typealias Condition = GroveQuestionnaire.Questionnaire.Condition

    private static func item(_ linkId: String, _ type: String, when condition: JSONObject? = nil, adding members: JSONObject = [:]) -> JSONObject {
        var item = members
        item["linkId"] = linkId
        item["type"] = type
        item["text"] = linkId
        if let condition {
            item["enableWhen"] = [condition]
        }
        return item
    }

    private static func equals(_ question: String, _ key: String, _ value: Any, operation: String = "=") -> JSONObject {
        ["question": question, "operator": operation, key: value]
    }

    private static func resource(_ items: [JSONObject]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/consistency", "version": "1.0.0",
            "status": "active", "language": "en-US", "item": items
        ] as JSONObject)
    }

    private static func form(_ items: [JSONObject]) throws -> GroveQuestionnaire.Questionnaire {
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: resource(items))
        return try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
    }

    private static func evaluate(_ items: [JSONObject], answers: [JSONObject]) throws -> QuestionnaireEnablement.Evaluation {
        try QuestionnaireEnablement(questionnaire: resource(items)).evaluate(answers: JSONSerialization.data(withJSONObject: answers))
    }

    private static func issues(
        _ items: [JSONObject],
        answers: [JSONObject],
        evaluator: PairExpressionEvaluator? = nil
    ) throws -> [ValidationIssue] {
        let response = try JSONSerialization.data(withJSONObject: [
            "resourceType": "QuestionnaireResponse", "status": "completed", "language": "en-US",
            "questionnaire": "https://example.org/Questionnaire/consistency|1.0.0", "item": answers
        ] as JSONObject)
        return PairValidator(expressionEvaluator: evaluator).issues(
            questionnaire: try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: resource(items)),
            response: try JSONDecoder().decode(ModelsR4.QuestionnaireResponse.self, from: response)
        )
    }

    /// `depth` items in one another: questions as in ``nestedQuestions(_:)``, or groups around one question.
    private static func nested(_ type: String, _ depth: Int) -> JSONObject {
        guard type == "group" else {
            return nestedQuestions(depth)
        }
        return (0..<(depth - 1)).reversed().reduce(item("q\(depth - 1)", "boolean")) { child, level in
            item("q\(level)", "group", adding: ["item": [child]])
        }
    }

    /// Questions nested in one another, each enabled by the one that encloses it.
    private static func nestedQuestions(_ depth: Int) -> JSONObject {
        (0..<depth).reversed().reduce(JSONObject()) { child, level in
            item(
                "q\(level)",
                "boolean",
                when: level == 0 ? nil : equals("q\(level - 1)", "answerBoolean", true),
                adding: child.isEmpty ? [:] : ["item": [child]]
            )
        }
    }

    // MARK: Agreement

    /// A linkId that reads like a path does not take the place of the item at that path.
    /// In the second case, every `.` is part of a larger character.
    @Test(arguments: [("a", "b"), ("a\u{600}", "\u{301}b")])
    func omittedItemsWithSimilarPathsStayApart(group: String, child: String) throws {
        let required = "\(group).item.\(child)"
        let items = [
            Self.item("flag", "boolean"),
            Self.item(required, "string", adding: ["required": true]),
            Self.item(group, "group", adding: ["item": [Self.item(child, "string", when: Self.equals("flag", "answerBoolean", true))]])
        ]
        let issues = try Self.issues(items, answers: [["linkId": "flag", "answer": [["valueBoolean": false]]]])
        #expect(issues.filter { $0.code == .requiredItem }.map(\.message) == ["Required enabled item '\(required)' is missing."])
    }

    /// Link ids are the same only when their characters are: neither item stands in for the other.
    @Test
    func canonicallyEquivalentLinkIDsStayApart() throws {
        let composed = "\u{e9}", decomposed = "e\u{301}"
        let items = [
            Self.item("flag", "boolean"),
            Self.item(composed, "string", adding: ["required": true]),
            Self.item(decomposed, "string", when: Self.equals("flag", "answerBoolean", true)),
            Self.item("after", "string", when: Self.equals(composed, "answerBoolean", true, operation: "exists"))
        ]
        let flag: JSONObject = ["linkId": "flag", "answer": [["valueBoolean": false]]]
        let other: JSONObject = ["linkId": decomposed, "answer": [["valueString": "text"]]]
        for answers in [[flag], [flag, other]] {
            #expect(try Self.evaluate(items, answers: answers).occurrences.map(\.state) == [.enabled, .enabled, .disabled, .disabled])
            let issues = try Self.issues(items, answers: answers)
            #expect(issues.filter { $0.code == .requiredItem }.count == 1)
            #expect(issues.filter { $0.code == .itemDisabled }.count == answers.count - 1)
            #expect(!issues.contains { [.enableWhenEvaluation, .itemDuplicate, .itemUnknown].contains($0.code) })
        }
    }

    /// A number is no boolean, as in FHIR's JSON.
    @Test(arguments: [0, 1])
    func numbersAreNoBooleans(number: Int) throws {
        let flag = Self.item("flag", "boolean", adding: ["repeats": number, "required": number])
        let gated = Self.item("gated", "string", when: Self.equals("flag", "answerBoolean", number, operation: "exists"))
        let enablement = try QuestionnaireEnablement(questionnaire: Self.resource([flag, gated]))
        #expect(enablement.items.map(\.repeats) == [false, false])
        #expect(enablement.items.map(\.required) == [false, false])
        #expect(enablement.items[1].conditions.map(\.problems) == [[.answerUnreadable]])
        let evaluation = try Self.evaluate([flag, gated], answers: [["linkId": "flag", "answer": [["valueBoolean": number]]]])
        #expect(evaluation.occurrences.map(\.state) == [.enabled, .unknown])
        #expect(evaluation.answerProblems.map(\.kind) == [.valueInvalid])
    }

    /// Beside a condition that cannot be read, another one decides alone when it holds with `any` or fails with `all`.
    /// Otherwise the enablement is unknown, in the evaluation as in a completed response.
    @Test(arguments: ["any", "all"], [true, false, nil])
    func unreadableConditionsLeaveTheItemUnknown(behavior: String, other: Bool?) throws { // swiftlint:disable:this discouraged_optional_boolean
        let reason = ["url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"]
        let absent: JSONObject = ["extension": [reason]]
        let dose: JSONObject = ["value": 5, "system": "http://unitsofmeasure.org", "code": "mg"]
        let bound = dose.merging(["comparator": "<"]) { $1 }
        let unreadable: [JSONObject] = [
            ["question": "flag", "_operator": absent, "answerBoolean": true],
            ["question": "flag", "operator": "=", "_answerBoolean": absent],
            Self.equals("flag", "answerString", "yes", operation: "exists"),
            Self.equals("dose", "answerQuantity", bound)
        ]
        let readable = other.map { [Self.equals("flag", "answerBoolean", $0)] } ?? []
        let expected: Bool? = other == (behavior == "any") ? other : nil // swiftlint:disable:this discouraged_optional_boolean
        let answers: [JSONObject] = [
            ["linkId": "flag", "answer": [["valueBoolean": true]]],
            ["linkId": "dose", "answer": [["valueQuantity": dose]]],
            ["linkId": "gated", "answer": [["valueString": "text"]]]
        ]
        for condition in unreadable {
            for conditions in [[condition] + readable, readable + [condition]] {
                let gated = Self.item("gated", "string", adding: ["enableWhen": conditions, "enableBehavior": behavior])
                let items = [Self.item("flag", "boolean"), Self.item("dose", "quantity"), gated]
                #expect(try Self.evaluate(items, answers: answers).occurrences.last?.isEnabled == expected, "\(conditions)")
                let issues = try Self.issues(items, answers: answers)
                #expect(issues.contains { $0.code == .enableWhenEvaluation } == (expected == nil), "\(conditions)")
                #expect(issues.contains { $0.code == .itemDisabled } == (expected == false), "\(conditions)")
            }
        }
    }

    /// Codes compare by their characters as written, in the form as in the pair rules.
    @Test
    func codesCompareWithoutUnicodeNormalization() throws {
        let composed = ["system": "urn:test", "code": "caf\u{e9}"], decomposed = ["system": "urn:test", "code": "cafe\u{301}"]
        let items = [
            Self.item("place", "choice", adding: ["answerOption": [["valueCoding": composed, "initialSelected": true] as JSONObject]]),
            Self.item("same", "string", when: Self.equals("place", "answerCoding", composed)),
            Self.item("other", "string", when: Self.equals("place", "answerCoding", decomposed))
        ]
        let responses = QuestionnaireResponses(questionnaire: try Self.form(items))
        let enabled = responses.questionnaire.sections.flatMap(\.tasks).filter { responses.shouldEnable(task: $0) }.map(\.id)
        #expect(enabled == ["place", "same"])
        let evaluation = try Self.evaluate(items, answers: [["linkId": "place", "answer": [["valueCoding": composed]]]])
        #expect(evaluation.occurrences.map(\.state) == [.enabled, .enabled, .disabled])
    }

    /// The free text of an open choice does not satisfy an ordered condition, so the completed response is accepted.
    @Test
    func freeTextSatisfiesNoOrder() throws {
        let items = [
            Self.item("count", "open-choice", adding: ["answerOption": [["valueInteger": 1], ["valueInteger": 2]]]),
            Self.item("more", "string", when: Self.equals("count", "answerInteger", 1, operation: ">")),
            Self.item("one", "string", when: Self.equals("count", "answerInteger", 1))
        ]
        let answers: [JSONObject] = [["linkId": "count", "answer": [["valueString": "Other"]]]]
        #expect(try Self.evaluate(items, answers: answers).occurrences.map(\.state) == [.enabled, .disabled, .disabled])
        #expect(try !Self.issues(items, answers: answers).contains { $0.code == .enableWhenEvaluation })
        #expect(EnablementValue.test(.greaterThan, expected: .number(1), answers: [.string("Other")]) == .notMet)
        #expect(EnablementValue.test(.equal, expected: .number(1), answers: [.string("Other")]) == .notMet)
    }

    /// A choice can offer dates and times. A time is no date, so it does not equal a date, and it has no order to one, in
    /// the form and in the pair rules, as the guide's case `a-time-option-has-no-order-to-a-date` states.
    @Test(arguments: [("=", EnablementEvaluation.State.disabled), (">", .unknown), (">=", .unknown)])
    func aTimeSatisfiesNoConditionOnADate(operation: String, state: EnablementEvaluation.State) throws {
        let items = [
            Self.item("moment", "choice", adding: ["answerOption": [["valueDate": "2026-01-01"], ["valueTime": "12:00:00"]]]),
            Self.item("more", "string", when: Self.equals("moment", "answerDate", "2026-01-01", operation: operation))
        ]
        let answers: [JSONObject] = [["linkId": "moment", "answer": [["valueTime": "12:00:00"]]]]
        #expect(try Self.evaluate(items, answers: answers).occurrences.map(\.state) == [.enabled, state == .unknown ? .unknown : .disabled])
        let responses = QuestionnaireResponses(questionnaire: try Self.form(items))
        responses.responses["moment"] = .init(value: .choice(.init(selectedOptions: ["time|12:00:00"])))
        #expect(responses.evaluateEnablement().states == [.enabled, state])
        #expect((responses.firstUndecidedItem()?.id) == (state == .unknown ? "more" : nil))
    }

    /// A native time whose second is absent is the first second of its minute, with the fraction its digits or else its
    /// nanosecond state, in the form and as the export writes it.
    @Test(arguments: [(DateComponents(hour: 12, minute: 0, nanosecond: 500_000_000), ""), (DateComponents(hour: 12, minute: 0), "5")])
    func aTimeWithoutItsSecondKeepsItsFraction(components: DateComponents, fraction: String) throws {
        let items = [
            Self.item("start", "time"),
            Self.item("same", "string", when: Self.equals("start", "answerTime", "12:00:00.5")),
            Self.item("finer", "string", when: Self.equals("start", "answerTime", "12:00:00.50"))
        ]
        let responses = QuestionnaireResponses(questionnaire: try Self.form(items))
        responses.responses["start"] = .init(value: .date(components, secondFraction: fraction))
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled, .unknown])
        let written = try ModelsR4.QuestionnaireResponse(
            responses,
            status: .inProgress,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(written)) as? JSONObject)
        let start = (json["item"] as? [JSONObject])?.first { $0["linkId"] as? String == "start" }
        #expect((start?["answer"] as? [JSONObject])?.first?["valueTime"] as? String == "12:00:00.5")
    }

    /// A native value FHIR cannot write is no answer: the form compares it with nothing, and the export refuses it, by the
    /// same rule. Digits of a fraction need a time of day, which a date, a date and time without a full date, and a time
    /// without an hour lack; a day the calendar does not have and a nanosecond beyond a second are refused as well. A
    /// nanosecond on a date is left out.
    @Test(arguments: [
        ("date", "answerDate", "2026-12-03", DateComponents(year: 2026, month: 12, day: 3, second: 0), "5", false),
        ("dateTime", "answerDateTime", "2026-12", DateComponents(year: 2026, month: 12, second: 0), "5", false),
        ("dateTime", "answerDateTime", "2026-02", DateComponents(timeZone: .gmt, year: 2026, month: 2, day: 32, hour: 9, minute: 30, second: 0), "50", false),
        ("time", "answerTime", "00:00:00.5", DateComponents(minute: 0), "5", false),
        ("time", "answerTime", "00:00:00.5", DateComponents(), "5", false),
        ("time", "answerTime", "12:00:00.1", DateComponents(hour: 12, minute: 0, second: 0, nanosecond: 1_000_000_000), "", false),
        ("date", "answerDate", "2026-12-03", DateComponents(year: 2026, month: 12, day: 3, nanosecond: 500_000_000), "", true)
    ])
    func aValueFHIRCannotWriteIsNoAnswer( // swiftlint:disable:this function_parameter_count
        type: String,
        key: String,
        expected: String,
        components: DateComponents,
        fraction: String,
        isWritten: Bool
    ) throws {
        let items = [Self.item("start", type), Self.item("same", "string", when: Self.equals("start", key, expected))]
        let responses = QuestionnaireResponses(questionnaire: try Self.form(items))
        responses.responses["start"] = .init(value: .date(components, secondFraction: fraction))
        #expect(responses.evaluateEnablement().states == [.enabled, isWritten ? .enabled : .unknown])
        func export() throws -> ModelsR4.QuestionnaireResponse {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: .inProgress,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        if isWritten {
            let written = try export()
            #expect(written.item?.first?.answer?.first?.value == .date(FHIRPrimitive(try FHIRDate(expected))))
        } else {
            let error = #expect(throws: FHIRResponseConversionError.self) { try export() }
            #expect(error?.errorDescription?.hasSuffix("is no value FHIR can write") == true)
        }
    }

    /// A nanosecond on a date condition is left out, as on a date answer: the condition compares the day and is written
    /// as `answerDate`.
    @Test(arguments: [-1, 500_000_000])
    func aDateConditionLeavesOutItsNanosecond(nanosecond: Int) throws {
        let day = DateComponents(year: 2026, month: 3, day: 1, nanosecond: nanosecond)
        #expect(Condition.Temporal(day).secondFraction.isEmpty)
        #expect(try #require(Condition.Temporal(type: .date, components: day)).secondFraction.isEmpty)
        let url = try #require(URL(string: "https://example.org/fhir/Questionnaire/day"))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: url, version: "1.0.0", language: "en-US", title: "Day", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "day", title: "Day", kind: .dateTime(.init(style: .dateOnly))),
                    .init(
                        id: "same",
                        title: "Same",
                        kind: .boolean,
                        enabledCondition: .responseValueComparison(taskId: "day", operator: .equal, value: .date(day))
                    )
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["day"] = .init(value: .date(DateComponents(year: 2026, month: 3, day: 1)))
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled])
        let written = try ModelsR4.Questionnaire(questionnaire)
        let same = written.item?.first { $0.linkId.value?.string == "same" }
        #expect(same?.enableWhen?.first?.answer == .date(FHIRPrimitive(try FHIRDate("2026-03-01"))))
    }

    /// An integer beyond 32 bits is no FHIR integer, so no condition compares with it.
    @Test
    func anInvalidIntegerIsNotCompared() throws {
        let items = [Self.item("count", "integer"), Self.item("many", "string", when: Self.equals("count", "answerInteger", 0, operation: ">"))]
        let evaluation = try Self.evaluate(items, answers: [["linkId": "count", "answer": [["valueInteger": 2_147_483_648]]]])
        #expect(evaluation.answerProblems.map(\.kind) == [.valueInvalid])
        #expect(evaluation.occurrences.map(\.state) == [.enabled, .unknown])
    }

    /// The nanosecond of the components states the fraction, unless its digits are given, as an imported condition does.
    @Test
    func aConditionTimeKeepsItsFraction() throws {
        let components = DateComponents(hour: 12, minute: 0, second: 0, nanosecond: 500_000_000)
        #expect(try #require(Condition.Temporal(type: .time, components: components)).secondFraction == "5")
        #expect(try #require(Condition.Temporal(type: .time, components: components, secondFraction: "50")).secondFraction == "50")
        let items = [
            Self.item("start", "time", adding: ["initial": [["valueTime": "12:00:00.5"]]]),
            Self.item("same", "string", when: Self.equals("start", "answerTime", "12:00:00.5"))
        ]
        let responses = QuestionnaireResponses(questionnaire: try Self.form(items))
        #expect(responses.questionnaire.sections.flatMap(\.tasks).filter { responses.shouldEnable(task: $0) }.count == 2)
    }

    @Test(arguments: [("time", "answerTime", "12:00:00.500"), ("dateTime", "answerDateTime", "2026-01-01T12:00:00.500Z")])
    func aConditionKeepsTheDigitsOfItsFraction(type: String, key: String, value: String) throws {
        let questionnaire = try Self.form([Self.item("start", type), Self.item("same", "string", when: Self.equals("start", key, value))])
        let exported = try JSONEncoder().encode(ModelsR4.Questionnaire(questionnaire))
        let items = try #require((JSONSerialization.jsonObject(with: exported) as? JSONObject)?["item"] as? [JSONObject])
        #expect((items.last?["enableWhen"] as? [JSONObject])?.first?[key] as? String == value)
    }

    // MARK: Nested conditions

    /// Follow-up answers are exported beneath a selected option that is a coding; beneath an integer or string option, which
    /// has no items, the response is refused.
    @Test(arguments: ["coding", "integer", "string"])
    func followUpAnswersNeedACodedOption(kind: String) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let system = try #require(URL(string: "https://example.org/codes"))
        let option: Task.Kind.ChoiceConfig.Option = switch kind {
        case "integer": .init(id: "o", title: "Seven", answerValue: .integer(7))
        case "string": .init(id: "o", title: "Seven", answerValue: .string("seven"))
        default: .init(id: "o", title: "Seven", fhirCoding: .init(system: system, code: "seven"))
        }
        let pick = Task(id: "pick", title: "Pick", kind: .choice(.init(
            options: [option],
            allowsMultipleSelection: false,
            followUpTasks: [Task(id: "detail", title: "Detail", kind: .freeText(.init()))]
        )))
        let questionnaire = try GroveQuestionnaire.Questionnaire.validated(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/follow-ups",
                url: URL(string: "https://example.org/fhir/Questionnaire/follow-ups"),
                version: "1.0.0",
                language: "en-US",
                title: "Follow-ups",
                explainer: ""
            ),
            sections: [.init(id: "section", tasks: [pick])]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: ["o"])))
        let export = {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: .inProgress,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        // Without a follow-up answer, every option is exported with its value.
        let plain = try export().item?.first?.answer?.map(\.value)
        switch kind {
        case "integer":
            #expect(plain == [.integer(FHIRPrimitive(FHIRInteger(7)))])
        case "string":
            #expect(plain == [.string(FHIRPrimitive(ModelsR4.FHIRString("seven")))])
        default:
            guard plain?.count == 1, case .coding(let coding)?? = plain?.first else {
                Issue.record("Expected one coding")
                return
            }
            #expect(coding.system?.value?.url == system)
            #expect(coding.code?.value?.string == "seven")
        }
        responses.view(appending: .init().appending(taskId: "pick").appending(choiceOption: "o")).responses["detail"] = .init(value: .string("Detail"))
        if kind == "coding" {
            let answer = try #require(try export().item?.first?.answer?.first)
            guard case .coding(let coding) = answer.value else {
                Issue.record("Expected a coding")
                return
            }
            #expect(coding.system?.value?.url == system)
            #expect(coding.code?.value?.string == "seven")
            #expect(answer.item?.first?.linkId.value?.string == "detail")
            #expect(answer.item?.first?.answer?.first?.value == .string(FHIRPrimitive(ModelsR4.FHIRString("Detail"))))
        } else {
            let error = #expect(throws: FHIRResponseConversionError.self) {
                _ = try export()
            }
            #expect(error?.errorDescription == "Only an option with a coding holds follow-up answers ('o')")
        }
    }

    /// A date option that is not a date of the calendar is refused by validation, by the rule the form and the export
    /// use; a leap day of a leap year is a date.
    @Test(arguments: [
        (DateComponents(year: 2026, month: -1, day: 1), false),
        (DateComponents(year: 2026, month: 2, day: 300), false),
        (DateComponents(year: 2026, month: 2, day: 29), false),
        (DateComponents(year: 2026, month: 4, day: 31), false),
        (DateComponents(year: 0, month: 1, day: 1), false),
        (DateComponents(year: 2026, day: 15), false),
        (DateComponents(year: 2024, month: 2, day: 29), true)
    ])
    func aDateOptionThatIsNoDateIsRefused(components: DateComponents, isDate: Bool) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let tasks = [
            Task(id: "gated", title: "Gated", kind: .boolean, enabledCondition: .responseValueComparison(
                taskId: "day", operator: .notEqual, value: .SCMCOption(id: "d")
            )),
            Task(id: "day", title: "Day", kind: .choice(.init(
                options: [.init(id: "d", title: "Day", answerValue: .date(components))],
                allowsMultipleSelection: false
            )))
        ]
        func questionnaire() throws -> GroveQuestionnaire.Questionnaire {
            try GroveQuestionnaire.Questionnaire.validated(
                metadata: .init(
                    id: "https://example.org/fhir/Questionnaire/dates",
                    url: URL(string: "https://example.org/fhir/Questionnaire/dates"),
                    version: "1.0.0",
                    language: "en-US",
                    title: "Dates",
                    explainer: ""
                ),
                sections: [.init(id: "section", tasks: tasks)]
            )
        }
        guard isDate else {
            let error = #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.self) { try questionnaire() }
            #expect(error == .unwritableDateOrTime(taskId: "day"))
            return
        }
        let validated = try questionnaire()
        let written = try ModelsR4.Questionnaire(validated)
        let leapDay = ModelsR4.QuestionnaireItemAnswerOption.ValueX.date(FHIRPrimitive(FHIRDate("2024-02-29")))
        #expect(written.item?.first { $0.linkId.value?.string == "day" }?.answerOption?.map(\.value) == [leapDay])
        let condition = written.item?.first { $0.linkId.value?.string == "gated" }?.enableWhen?.first?.answer
        #expect(condition == .date(FHIRPrimitive(try FHIRDate("2024-02-29"))))
        // Without an answer, the answer is not the option; with the option selected, it is.
        let gated = try #require(validated.task(withId: "gated"))
        let responses = QuestionnaireResponses(questionnaire: validated)
        #expect(responses.shouldEnable(task: gated))
        responses.responses["day"] = .init(value: .choice(.init(selectedOptions: ["d"])))
        #expect(!responses.shouldEnable(task: gated))
        #expect(responses.evaluateEnablement().states == [.disabled, .enabled])
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// The follow-up tasks a custom kind computes after validation are never asked for: the export writes what validation
    /// read, also beneath ten groups, where more tasks would lie beyond the nesting limit.
    @Test(arguments: [0, 10])
    func followUpTasksComputedAfterValidationAreNotExported(groups: Int) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let record = GrowingRecord()
        let first = Task(
            id: "q1",
            title: "Q",
            kind: .custom(GrowingKind.self, config: GrowingConfig(level: 1, record: record)),
            groupPath: (0..<groups).map { Task.Group(id: "g\($0)") }
        )
        let questionnaire = try GroveQuestionnaire.Questionnaire.validated(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/growing",
                url: URL(string: "https://example.org/fhir/Questionnaire/growing"),
                version: "1.0.0",
                language: "en-US",
                title: "Growing",
                explainer: ""
            ),
            sections: [.init(id: "section", tasks: [first])]
        )
        let exported = try ModelsR4.Questionnaire(questionnaire)
        var item = try #require(exported.item?.first)
        for _ in 0..<groups {
            item = try #require(item.item?.first)
        }
        #expect(item.linkId.value?.string == "q1")
        #expect(item.item == nil)
        #expect(record.timesAsked == 1)
    }

    /// A condition names its question by its exact characters, as the form reads it: naming a choice in another
    /// normalization of its id, it is refused by the questionnaire's check; naming it exactly, it exports the option's value.
    @Test(arguments: ["\u{e9}", "e\u{301}"])
    func aConditionOnAnotherNormalizationOfAChoiceIsNotExported(reference: String) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let system = try #require(URL(string: "urn:colors"))
        let validated = {
            try GroveQuestionnaire.Questionnaire.validated(
                metadata: .init(
                    id: "https://example.org/fhir/Questionnaire/exact",
                    url: URL(string: "https://example.org/fhir/Questionnaire/exact"),
                    version: "1.0.0",
                    language: "en-US",
                    title: "Exact",
                    explainer: ""
                ),
                sections: [
                    .init(id: "section", tasks: [
                        Task(id: "\u{e9}", title: "Color", kind: .choice(.init(
                            options: [.init(id: "o1", title: "Red", fhirCoding: .init(system: system, code: "red"))],
                            allowsMultipleSelection: false
                        ))),
                        Task(id: "shown", title: "Shown", kind: .boolean, enabledCondition: .responseValueComparison(
                            taskId: reference, operator: .equal, value: .SCMCOption(id: "o1")
                        ))
                    ])
                ]
            )
        }
        guard reference.utf8.elementsEqual("\u{e9}".utf8) else {
            let error = #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.self) { _ = try validated() }
            guard case let .differentlyWrittenReference(written, owner)? = error else {
                Issue.record("The reference is refused as written otherwise")
                return
            }
            #expect(written.utf8.elementsEqual(reference.utf8) && owner == "shown")
            return
        }
        let exported = try ModelsR4.Questionnaire(try validated())
        let conditions = try #require(exported.item?.first { $0.linkId.value?.string == "shown" }?.enableWhen)
        #expect(conditions.count == 1)
        #expect(conditions.first?.question.value?.string.utf8.elementsEqual("\u{e9}".utf8) == true)
        guard case .coding(let coding)? = conditions.first?.answer else {
            Issue.record("The condition exports the option's coding")
            return
        }
        #expect(coding.system?.value?.url.absoluteString == "urn:colors")
        #expect(coding.code?.value?.string == "red")
    }

    /// A conditional section after questions outside any section group is imported again from its export, also when its id
    /// is the one the import gives the group it makes for those questions.
    @Test
    func aSectionNamedLikeAnImportedGroupRoundTrips() throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let questionnaire = try GroveQuestionnaire.Questionnaire.validated(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/sections",
                url: URL(string: "https://example.org/fhir/Questionnaire/sections"),
                version: "1.0.0",
                language: "en-US",
                title: "Sections",
                explainer: ""
            ),
            sections: [
                .init(id: "first", tasks: [Task(id: "gate", title: "Gate", kind: .boolean)]),
                .init(id: "___0", enabledCondition: .hasResponse(taskId: "gate"), tasks: [Task(id: "x", title: "X", kind: .boolean)])
            ]
        )
        let exported = try JSONEncoder().encode(ModelsR4.Questionnaire(questionnaire))
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: exported)
        let imported = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        #expect(imported.sections.map { $0.tasks.map(\.id) } == [["gate"], ["x"]])
        #expect(imported.sections.map(\.enabledCondition) == [.none, .hasResponse(taskId: "gate")])
        #expect(imported.sections.last?.fhirGroupId == "___0")
    }

    /// A questionnaire that nests as deep as the limit is imported again from its FHIR export with its structure, also when a
    /// section with a condition adds the level of its group, or a footer the level of its help item.
    @Test(arguments: ["parent", "group", "conditional section", "footer"])
    func aQuestionnaireAtTheLimitRoundTrips(kind: String) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let levels = GroveQuestionnaire.Questionnaire.maximumItemNesting
        let chain = { (first: Int) in
            [Task(id: "t\(first)", title: "T", kind: .boolean)]
                + (first + 1...levels).map { Task(id: "t\($0)", title: "T", kind: .boolean, parentTaskId: "t\($0 - 1)") }
        }
        let sections: [GroveQuestionnaire.Questionnaire.Section] = switch kind {
        case "parent":
            [.init(id: "section", tasks: chain(1))]
        case "group":
            [.init(id: "section", tasks: [Task(id: "t\(levels)", title: "T", kind: .boolean, groupPath: (1..<levels).map { Task.Group(id: "g\($0)") })])]
        case "footer":
            [.init(id: "section", tasks: [Task(id: "t\(levels)", title: "T", footer: "Help", kind: .boolean, groupPath: (2..<levels).map { Task.Group(id: "g\($0)") })])]
        default:
            [
                .init(id: "gate", tasks: [Task(id: "t1", title: "T", kind: .boolean)]),
                .init(id: "section", enabledCondition: .hasResponse(taskId: "t1"), tasks: chain(2))
            ]
        }
        let questionnaire = try GroveQuestionnaire.Questionnaire.validated(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/deep",
                url: URL(string: "https://example.org/fhir/Questionnaire/deep"),
                version: "1.0.0",
                language: "en-US",
                title: "Deep",
                explainer: ""
            ),
            sections: sections
        )
        let exported = try JSONEncoder().encode(ModelsR4.Questionnaire(questionnaire))
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: exported)
        let imported = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        // The import reads an outermost group as a section with that group, so the groups are compared with it.
        let structure = { (questionnaire: GroveQuestionnaire.Questionnaire) in
            questionnaire.sections.flatMap { section in
                section.tasks.map { task in
                    let groups = (section.fhirGroupId.map { [$0] } ?? []) + task.groupPath.map(\.id)
                    return "\(task.id) \(task.parentTaskId ?? "-") \(groups)"
                }
            }
        }
        #expect(structure(imported) == structure(questionnaire))
        #expect(imported.sections.map(\.enabledCondition) == questionnaire.sections.map(\.enabledCondition))
        if kind == "footer" {
            #expect(imported.task(withId: "t\(levels)")?.footer.base == "Help")
        }
    }

    /// A nested question keeps the condition it states; the questions enclosing it keep theirs.
    @Test
    func nestedQuestionsKeepTheirOwnConditions() throws {
        let tasks = try Self.form([Self.nestedQuestions(8)]).sections.flatMap(\.tasks)
        #expect(tasks.map(\.id) == (0..<8).map { "q\($0)" })
        for (level, task) in tasks.enumerated() {
            let expected: Condition = level == 0 ? .none : .responseValueComparison(taskId: "q\(level - 1)", operator: .equal, value: .bool(true))
            #expect(task.enabledCondition.simplified() == expected.simplified(), "q\(level)")
            #expect(task.parentTaskId == (level == 0 ? nil : "q\(level - 1)"))
        }
    }

    /// The form decides the enablement of every task again with each answer. Each level has two conditions of its own.
    @Test
    func answersToTheDeepestQuestionsAreDecidedQuickly() throws {
        let limit = GroveQuestionnaire.Questionnaire.maximumItemNesting
        let nested = (0..<limit).reversed().reduce(JSONObject()) { child, level in
            var item = Self.item("q\(level)", "boolean", adding: child.isEmpty ? [:] : ["item": [child]])
            item["enableBehavior"] = level.isMultiple(of: 2) ? "all" : "any"
            item["enableWhen"] = [
                Self.equals("first", "answerBoolean", true),
                Self.equals(level == 0 ? "second" : "q\(level - 1)", "answerBoolean", true)
            ]
            return item
        }
        let form = try Self.form([Self.item("first", "boolean"), Self.item("second", "boolean"), nested])
        let responses = QuestionnaireResponses(questionnaire: form)
        let tasks = form.sections.flatMap(\.tasks)
        for (answered, task) in tasks.enumerated() {
            let enabled = tasks.filter { responses.shouldEnable(task: $0) }.count
            #expect(enabled == max(2, answered + 1))
            responses.responses[task.id] = .init(value: .bool(true))
        }
    }

    @Test(arguments: ["boolean", "group"])
    func deeplyNestedItemsImportAndExport(type: String) throws {
        let limit = GroveQuestionnaire.Questionnaire.maximumItemNesting
        let (tasks, items) = try onThread {
            let questionnaire = try Self.form([Self.nested(type, limit)])
            return (questionnaire.sections.flatMap(\.tasks).count, try ModelsR4.Questionnaire(questionnaire).item?.count)
        }
        #expect(tasks == (type == "group" ? 1 : limit))
        #expect(items == 1)
    }

    @Test(arguments: [("boolean", 13), ("boolean", 31), ("group", 13), ("group", 32)])
    func itemsBeyondTheNestingLimitAreRefused(type: String, depth: Int) throws {
        let expected = "q\(GroveQuestionnaire.Questionnaire.maximumItemNesting)"
        #expect {
            try onThread { try Self.form([Self.item("first", "boolean"), Self.nested(type, depth)]) }
        } throws: { error in
            guard case GroveQuestionnaire.Questionnaire.ConversionError.itemNestedTooDeeply(let linkId) = error else {
                return false
            }
            return linkId == expected
        }
    }

    /// The pair rules and the enablement read a questionnaire as deep as FHIRModels decodes it, although the import refuses it:
    /// 32 levels of items, or 31 with conditions.
    @Test(arguments: [("group", 32), ("boolean", 31)])
    func theDeepestDecodableQuestionnaireIsEvaluated(type: String, depth: Int) throws {
        let (occurrences, codes) = try onThread {
            let items = [Self.nested(type, depth)]
            return (try Self.evaluate(items, answers: []).occurrences.count, try Self.issues(items, answers: []).map(\.code))
        }
        #expect(occurrences == depth)
        #expect(!codes.contains(.serialization))
    }

    /// The elements of a primitive list can carry metadata, which lies deeper than the deepest element FHIRModels counts.
    ///
    /// The encoder of FHIRModels needs more than the default stack for this many nested extensions in a debug build.
    @Test
    func metadataOfTheDeepestPrimitiveIsRead() throws {
        let name: JSONObject = ["url": "https://example.org/name", "valueHumanName": ["given": ["A"], "_given": [["id": "g", "extension": []] as JSONObject]] as JSONObject]
        let extensions = (0..<29).reduce(name) { child, _ in ["url": "https://example.org/nested", "extension": [child]] }
        var question = Self.item("only", "boolean")
        question["_text"] = ["extension": [extensions]]
        let items = [question]
        let occurrences = try onThread { try Self.evaluate(items, answers: []).occurrences.count }
        let (tasks, codes) = try onThread(withStack: 8192) {
            (try Self.form(items).sections.flatMap(\.tasks).count, try Self.issues(items, answers: []).map(\.code))
        }
        #expect(tasks == 1)
        #expect(occurrences == 1)
        #expect(!codes.contains(.serialization))
    }

    /// Help with a condition of its own beneath a conditional question exports its own condition; the question keeps
    /// its condition, which encloses the help.
    @Test
    func conditionalHelpBeneathAConditionalQuestionExports() throws {
        let help = Self.item("help", "display", when: Self.equals("smoke", "answerBoolean", true, operation: "!="))
        let questionnaire = try Self.form([
            Self.item("consent", "boolean"),
            Self.item("smoke", "boolean", when: Self.equals("consent", "answerBoolean", true), adding: ["item": [help]])
        ])
        let exported = try ModelsR4.Questionnaire(questionnaire)
        let conditions = exported.item?.last?.item?.first?.enableWhen ?? []
        #expect(conditions.compactMap { $0.question.value?.string } == ["smoke"])
        #expect(exported.item?.last?.enableWhen?.compactMap { $0.question.value?.string } == ["consent"])
    }

    // MARK: Limits

    /// The instances a response places can outnumber its own items by far, so the pair rules stop at a limit.
    @Test
    func tooManyInstancesAreRefused() throws {
        let children = (0..<400).map { Self.item("c\($0)", "string") }
        let items = [Self.item("round", "group", adding: ["repeats": true, "item": children])]
        let answers = Array(repeating: ["linkId": "round"] as JSONObject, count: 400)
        let issues = try Self.issues(items, answers: answers)
        #expect(issues.contains { $0.code == .enableWhenEvaluation && $0.path == "QuestionnaireResponse.item" })
        #expect(throws: QuestionnaireEnablement.EvaluationError.tooManyOccurrences) {
            try Self.evaluate(items, answers: answers)
        }
    }

    /// Beyond 500,000 steps the evaluation stops with the step limit, well before the occurrence limit: the public API
    /// throws, and the pair rules report the response as undecidable.
    @Test
    func theStepLimitStopsTheEvaluation() throws {
        let child = Self.item("child", "string", adding: ["enableWhen": [Self.equals("pick", "answerInteger", -1)]])
        let items = [Self.item("pick", "integer", adding: ["repeats": true, "item": [child]])]
        func answers(_ count: Int) -> [JSONObject] {
            [["linkId": "pick", "answer": (0..<count).map { ["valueInteger": $0] }]]
        }
        #expect(try Self.evaluate(items, answers: answers(5_000)).occurrences.count == 5_001)
        #expect(throws: QuestionnaireEnablement.EvaluationError.tooManyOccurrences) {
            try Self.evaluate(items, answers: answers(40_000))
        }
        let issues = try Self.issues(items, answers: answers(40_000))
        #expect(issues.contains { $0.code == .enableWhenEvaluation && $0.path == "QuestionnaireResponse.item" })
        let rules = PairEnableWhenRules(definitions: items)
        let placed = PairOccurrences(rules: rules.compiled, layout: PairLayout(rules), response: answers(40_000), expression: nil)
        #expect(placed.limit == .steps)
    }

    /// An item with many conditions beneath a repeating question has them once per answer. The evaluation reports each of
    /// them, so it refuses more than 100,000; the pair rules only need the outcome. The budget of steps is raised here, so
    /// that the limit of condition results is the one reached.
    @Test
    func tooManyConditionsAreNotReported() throws {
        let conditions = Array(repeating: ["question": "consent", "operator": "=", "answerBoolean": true] as JSONObject, count: 1001)
        let options = (0..<100).map { ["valueString": "o\($0)"] as JSONObject }
        let detail = Self.item("detail", "string", adding: ["enableWhen": conditions, "enableBehavior": "all"])
        let rules = PairEnableWhenRules(definitions: [
            Self.item("consent", "boolean"),
            Self.item("pick", "choice", adding: ["repeats": true, "answerOption": options, "item": [detail]])
        ])
        func occurrences(_ count: Int, reportsConditions: Bool) -> PairOccurrences {
            PairOccurrences(
                rules: rules.compiled,
                layout: PairLayout(rules),
                response: [
                    ["linkId": "consent", "answer": [["valueBoolean": true]]],
                    ["linkId": "pick", "answer": Array(options.prefix(count))]
                ],
                budget: .init(steps: 10_000_000),
                reportsConditions: reportsConditions,
                expression: nil
            )
        }
        #expect(occurrences(99, reportsConditions: true).occurrences.count == 101)
        #expect(!occurrences(99, reportsConditions: true).isTruncated)
        #expect(occurrences(100, reportsConditions: true).limit == .conditionResults)
        #expect(!occurrences(100, reportsConditions: false).isTruncated)
    }

    /// Placing ends at the limit: neither the answers and items after it nor any constraint is looked at.
    @Test
    func nothingIsCheckedBeyondTheLimit() throws {
        let constraint: JSONObject = [
            "url": "http://hl7.org/fhir/StructureDefinition/targetConstraint",
            "extension": [
                ["url": "key", "valueId": "limit"],
                ["url": "severity", "valueCode": "error"],
                ["url": "human", "valueString": "Limit"],
                ["url": "expression", "valueExpression": ["language": "text/fhirpath", "expression": "true"]]
            ] as [JSONObject]
        ]
        let children = (0..<400).map { Self.item("c\($0)", "string") }
        let items = [Self.item("round", "group", adding: ["repeats": true, "item": children, "extension": [constraint]])]
        let evaluated = Mutex(0)
        let evaluator = PairExpressionEvaluator { _, _ in
            evaluated.withLock { $0 += 1 }
            return true
        }
        let round: JSONObject = ["linkId": "round"]
        _ = try Self.issues(items, answers: [round], evaluator: evaluator)
        #expect(evaluated.withLock { $0 } == 1)
        _ = try Self.issues(items, answers: Array(repeating: round, count: 400), evaluator: evaluator)
        #expect(evaluated.withLock { $0 } == 1)

        let question = Self.item("q", "string", adding: ["item": [Self.item("child", "string")]])
        let answered: FHIRJSONObject = ["linkId": "q", "answer": [["valueString": "a"]]]
        let rules = PairEnableWhenRules(definitions: [question])
        func occurrences(_ maximum: Int) -> PairOccurrences {
            PairOccurrences(
                rules: rules.compiled,
                layout: PairLayout(rules),
                response: [answered, answered],
                budget: .init(occurrences: maximum)
            ) { _, _ in .unavailable }
        }
        #expect(try occurrences(2).writtenPaths().problems.map(\.kind) == [.itemDuplicate])
        #expect(occurrences(1).isTruncated)
        #expect(try occurrences(1).writtenPaths().problems.isEmpty)
    }

    /// Writing the paths of answers, and those of problems, spends the work the evaluation left: the smallest budget that
    /// evaluates the response leaves too little to write either.
    @Test(arguments: [false, true])
    func writingPathsIsWork(hasProblems: Bool) throws {
        let rules = PairEnableWhenRules(definitions: [Self.item("g", "group", adding: ["item": [Self.item("q", "string")]])])
        let question: FHIRJSONObject = hasProblems ? ["linkId": "q"] : ["linkId": "q", "answer": [["valueString": "a"]]]
        let unknown: [FHIRJSONObject] = hasProblems ? (0..<10).map { ["linkId": "other\($0)"] } : []
        let response: [FHIRJSONObject] = [["linkId": "g", "item": [question] + unknown]]
        func occurrences(_ steps: Int) -> PairOccurrences {
            PairOccurrences(rules: rules.compiled, layout: PairLayout(rules), response: response, budget: .init(steps: steps), expression: nil)
        }
        let written = try occurrences(1_000_000).writtenPaths()
        #expect(written.answers == [[], hasProblems ? [] : ["QuestionnaireResponse.item[0].item[0].answer[0]"]])
        #expect(written.problems.count == (hasProblems ? 10 : 0))
        let evaluates = try #require((1...1_000).first { !occurrences($0).isTruncated })
        let writes = try #require((evaluates...10_000).first { (try? occurrences($0).writtenPaths()) != nil })
        #expect(writes > evaluates)
    }

    /// An answer that does not count holds no evaluated items, so the expression of an item beneath it does not run, also
    /// not in the one slot its question then has, directly or within a group.
    @Test(arguments: [false, true])
    func noExpressionRunsBeneathAnAnswerThatDoesNotCount(isWithinGroup: Bool) throws {
        let expression: JSONObject = [
            "url": "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
            "valueExpression": ["language": "text/fhirpath", "expression": "%unknown"]
        ]
        let child = Self.item("child", "string", adding: ["extension": [expression]])
        let group = Self.item("g", "group", adding: ["item": [child]])
        let parent = Self.item("parent", "integer", adding: ["item": [isWithinGroup ? group : child]])
        let answer: JSONObject = ["linkId": "child", "answer": [["valueString": "text"]]]
        let answered: JSONObject = isWithinGroup ? ["linkId": "g", "item": [answer]] : answer
        let calls = Mutex(0)
        let evaluator = PairExpressionEvaluator { _, _ in
            calls.withLock { $0 += 1 }
            return true
        }
        let issues = try Self.issues([parent], answers: [["linkId": "parent", "answer": [["valueString": "wrong type", "item": [answered]]]]], evaluator: evaluator)
        #expect(calls.withLock { $0 } == 0)
        #expect(issues.contains { $0.code == .answerType })
        #expect(!issues.contains { [.expressionEvaluation, .enableWhenEvaluation].contains($0.code) })
    }

    /// Each reported condition result looks up its source's answers, which is a step of the work left after the evaluation;
    /// reading the results of each of the two occurrences is three more.
    @Test
    func reportedConditionResultsAreWork() throws {
        let condition: JSONObject = ["question": "q", "operator": "exists", "answerBoolean": true]
        let rules = PairEnableWhenRules(definitions: [
            Self.item("q", "string"),
            Self.item("other", "string", adding: ["enableWhen": Array(repeating: condition, count: 5), "enableBehavior": "any"])
        ])
        func occurrences(_ steps: Int) -> PairOccurrences {
            PairOccurrences(
                rules: rules.compiled,
                layout: PairLayout(rules),
                response: [],
                budget: .init(steps: steps),
                reportsConditions: true,
                expression: nil
            )
        }
        let evaluates = try #require((1...1_000).first { !occurrences($0).isTruncated })
        #expect(throws: EnablementLimit.steps) { try occurrences(evaluates + 10).writtenPaths() }
        #expect(try occurrences(evaluates + 11).writtenPaths().problems.isEmpty)
    }

    /// Each question of a long chain depends on the one before it; the chain is a cycle once the first depends on the last.
    @Test(arguments: [false, true])
    func longChainsAreCheckedForCycles(isClosed: Bool) throws {
        let count = 20_000
        let items = (0..<count).map { index in
            let source = index > 0 ? index - 1 : isClosed ? count - 1 : nil
            return Self.item("q\(index)", "boolean", when: source.map { Self.equals("q\($0)", "answerBoolean", true) })
        }
        let cycles = try QuestionnaireEnablement(questionnaire: Self.resource(items)).cycles
        #expect(cycles.map { $0.map(\.position) } == (isClosed ? [Array(0..<count)] : []))
    }

    @Test
    func theNestingLimitCountsOpenContainers() throws {
        func parses(_ json: String, _ limit: Int) -> Bool {
            (try? LosslessJSONValue(parsing: Data(json.utf8), maximumDepth: limit)) != nil
        }
        #expect(parses("[[],{}]", 2))
        #expect(!parses(#"[{"x":[]}]"#, 2))
        #expect(parses("1", 0))
        #expect(!parses("[]", 0))
        let deep = String(repeating: "[", count: 257) + String(repeating: "]", count: 257)
        #expect((try? LosslessJSONValue(parsing: Data(deep.utf8))) != nil)
    }

    /// Converting the parsed answers of the public API is work: each value, member and element is a step, and so is each
    /// 64 bytes of a member's name or a number's digits, also of answers no item takes.
    @Test
    func convertingTheAnswersIsWork() throws {
        let name = String(repeating: "n", count: 128)
        let digits = String(repeating: "1", count: 64)
        let parsed = try LosslessJSONValue(parsing: Data(#"[{"linkId":"unknown","answer":[{"\#(name)":\#(digits)},true]}]"#.utf8))
        var budget = EnablementBudget()
        _ = try PairRules.foundationValue(parsed, budget: &budget)
        // Array and its element, object and its two members, linkId, answer list and its two elements, answer and its
        // member, the member's value with two steps for its name and one for its digits, true.
        #expect(budget.spentSteps == 16)
        var small = EnablementBudget(steps: 15)
        #expect(throws: EnablementLimit.self) { try PairRules.foundationValue(parsed, budget: &small) }
    }
}
