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
import Observation
import Synchronization
import Testing


/// The form's enablement as the shared evaluator decides it: expressions, undecided items, the removal of answers of
/// disabled questions, the export of completed responses, and conditions of pages.
@Suite
struct FormEnablementTests {
    private typealias JSONObject = [String: Any]

    private struct FollowUpConfig: QuestionKindConfig {
        let followUpTasks: [GroveQuestionnaire.Questionnaire.Task]
    }

    private struct FollowUpKind: QuestionKindDefinition {
        static func validate(response: QuestionnaireResponses.Response, for config: FollowUpConfig) -> QuestionnaireResponses.ResponseValidationResult {
            .ok
        }
    }

    /// A kind whose comparison, once `mutatesOnNextCall` is set, changes the answer of `note` in `responses` once.
    private struct MutatingComparisonKind: QuestionKindDefinition {
        nonisolated(unsafe) static var responses: QuestionnaireResponses?
        nonisolated(unsafe) static var mutatesOnNextCall = false

        static func validate(
            response: QuestionnaireResponses.Response,
            for config: EmptyQuestionKindConfig
        ) -> QuestionnaireResponses.ResponseValidationResult {
            .ok
        }

        static func evaluateResponseValueComparison(
            for config: EmptyQuestionKindConfig,
            response: QuestionnaireResponses.Response.Value,
            operator: GroveQuestionnaire.Questionnaire.Condition.ComparisonOperator,
            value: GroveQuestionnaire.Questionnaire.Condition.Value
        ) -> Bool {
            if mutatesOnNextCall {
                mutatesOnNextCall = false
                responses?.responses["note"] = .init(value: .string("Changed"))
            }
            return true
        }
    }

    private static func item(_ linkId: String, _ type: String, adding members: JSONObject = [:]) -> JSONObject {
        var item = members
        item["linkId"] = linkId
        item["type"] = type
        item["text"] = linkId
        return item
    }

    private static func expression(_ text: String) -> JSONObject {
        let url = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
        return ["extension": [["url": url, "valueExpression": ["language": "text/fhirpath", "expression": text]] as JSONObject]]
    }

    private static func when(_ question: String, _ operation: String, _ key: String, _ value: Any) -> JSONObject {
        ["enableWhen": [["question": question, "operator": operation, key: value] as JSONObject]]
    }

    private static func questionnaire(_ items: [JSONObject], adding members: JSONObject = [:]) throws -> GroveQuestionnaire.Questionnaire {
        let resource: JSONObject = members.merging([
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/form-enablement", "version": "1.0.0",
            "status": "active", "language": "en-US", "item": items
        ]) { $1 }
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        return try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
    }

    private static func task(_ id: String, in responses: QuestionnaireResponses) throws -> GroveQuestionnaire.Questionnaire.Task {
        try #require(responses.questionnaire.task(withId: id))
    }

    /// The reason `body` refuses with, or `nil` when it succeeds or fails for another reason.
    private static func refusal(_ body: () throws -> some Any) -> String? {
        do {
            _ = try body()
            return nil
        } catch {
            return (error as? FHIRResponseConversionError)?.errorDescription
        }
    }

    /// Whether `reason` is the refusal of a response because whether item `id` is enabled cannot be decided.
    private static func isUndecided(_ id: String, _ reason: String?) -> Bool {
        reason?.hasPrefix("Whether item '\(id)' is enabled cannot be decided") == true
    }

    private static func export(
        _ responses: QuestionnaireResponses,
        status: QuestionnaireResponseStatus = .completed
    ) throws -> ModelsR4.QuestionnaireResponse {
        try ModelsR4.QuestionnaireResponse(
            responses,
            status: status,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
    }

    /// Makes the evaluations a submission makes: the check for an undecided item, which finds none, the removal of the
    /// answers of disabled questions, and the check again, which finds `undecided` after the removal, none for a successful
    /// submission. Returns how many evaluations it made.
    private static func countSubmissionEvaluations(_ responses: QuestionnaireResponses, undecided: String? = nil) -> Int {
        let evaluations = responses.enablementCache.evaluationCount
        #expect(responses.firstUndecidedItem() == nil)
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(responses.firstUndecidedItem()?.id == undecided)
        return responses.enablementCache.evaluationCount - evaluations
    }

    // MARK: Expressions

    /// Exactly one true enables; exactly one false or an empty result disables; every other result and a failure leave the
    /// enablement unknown.
    @Test(arguments: [
        ("true", EnablementEvaluation.State.enabled),
        ("false", .disabled),
        ("%resource.item.where(linkId = 'none')", .disabled),
        ("1", .unknown),
        ("'true'", .unknown),
        ("true | false", .unknown),
        ("%resource.item.notAFunction()", .unknown)
    ])
    func expressionResultsFollowTheGuide(expression: String, state: EnablementEvaluation.State) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("target", "boolean", adding: Self.expression(expression))
        ]))
        #expect(responses.evaluateEnablement().states == [state])
        #expect(responses.shouldEnable(task: try Self.task("target", in: responses)) == (state == .enabled))
        #expect((responses.firstUndecidedItem()?.id == "target") == (state == .unknown))
    }

    /// A URL question is exported as `url`, which the pair rules only test for existence, so a comparison with text is
    /// unknown in the form as well; existence still decides.
    @Test
    func aURLQuestionIsOnlyTestedForExistence() {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "site", title: "", kind: .freeText(.init(expectsURL: true))),
                    .init(id: "compared", title: "", kind: .boolean, enabledCondition: .responseValueComparison(
                        taskId: "site", operator: .equal, value: .string("https://example.org")
                    )),
                    .init(id: "answered", title: "", kind: .boolean, enabledCondition: .hasResponse(taskId: "site"))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["site"] = .init(value: .string("https://example.org"))
        #expect(responses.evaluateEnablement().states == [.enabled, .unknown, .enabled])
    }

    /// A boolean element with extensions and no value is no boolean, so the enablement stays unknown, as the pair rules
    /// decide it.
    @Test
    func aBooleanElementWithoutValueLeavesTheEnablementUnknown() throws {
        let absent: JSONObject = ["extension": [["url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"]]]
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("note", "string", adding: Self.expression("%qitem.required").merging(["_required": absent]) { $1 })
        ]))
        #expect(responses.evaluateEnablement().states == [.unknown])
        #expect(responses.firstUndecidedItem()?.id == "note")
    }

    /// A lookup answered from the kept evaluation still lets an observer see the change of an answer, here of a question
    /// nested beneath another, and the next lookup follows it.
    @Test
    func aKeptEvaluationStaysObservable() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("gate", "boolean", adding: [
                "item": [Self.item("nested", "boolean")]
            ]),
            Self.item("target", "boolean", adding: Self.when("nested", "=", "answerBoolean", true))
        ]))
        responses.responses["gate"] = .init(value: .bool(true))
        let target = try Self.task("target", in: responses)
        for answer in [true, false, true] {
            #expect(responses.shouldEnable(task: target) == !answer)
            let changes = Mutex(0)
            withObservationTracking {
                _ = responses.shouldEnable(task: target)
            } onChange: {
                changes.withLock { $0 += 1 }
            }
            responses.responses["nested"] = .init(value: .bool(answer))
            #expect(changes.withLock { $0 } == 1)
            #expect(responses.shouldEnable(task: target) == answer)
        }
    }

    /// Known limit: an expression that compares two time answers with each other compares their text, as FHIRPath reads
    /// an answer's value as a string; `12:00:00.000` and `12:00:00` differ, so the target is disabled. Core conditions
    /// compare the answers by value. Recorded in M3.1.
    @Test
    func knownLimitAnExpressionComparesTwoTimeAnswersAsText() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("first", "time", adding: ["initial": [["valueTime": "12:00:00.000"]]]),
            Self.item("second", "time", adding: ["initial": [["valueTime": "12:00:00"]]]),
            Self.item("target", "boolean", adding: Self.expression(
                "%resource.item.where(linkId = 'first').answer.value = %resource.item.where(linkId = 'second').answer.value"
            ))
        ]))
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled, .disabled])
    }

    /// An expression reads an answer whose fraction has only zeros as the whole second, since FHIRPath takes the seconds
    /// and their fraction as one value; the answer keeps its digits.
    @Test(arguments: [
        ("time", "valueTime", "12:00:00.000", "@T12:00:00"),
        ("dateTime", "valueDateTime", "2026-08-29T18:00:00.000+02:00", "@2026-08-29T16:00:00Z")
    ])
    func anExpressionReadsAFractionOfZerosAsTheWholeSecond(type: String, key: String, value: String, literal: String) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("moment", type, adding: ["initial": [[key: value]]]),
            Self.item("target", "boolean", adding: Self.expression("%resource.item.where(linkId = 'moment').answer.value = \(literal)"))
        ]))
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled])
        guard case .date(_, let secondFraction) = responses.responses["moment"].value else {
            Issue.record("Expected a date answer")
            return
        }
        #expect(secondFraction == "000")
    }

    /// Without an engine, an expression leaves the enablement unknown, and the item keeps the responses from being submitted.
    @Test
    func anExpressionWithoutEngineIsUnknown() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [.init(id: "section", tasks: [.init(id: "target", title: "Target", kind: .boolean, enabledCondition: .expression("true"))])]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(questionnaire.expressionEngine == nil)
        #expect(responses.evaluateEnablement().states == [.unknown])
        #expect(responses.firstUndecidedItem()?.title == "Target")
    }

    /// An enableWhenExpression without expression text leaves the enablement unknown, so the form refuses it, as the pair
    /// rules report it.
    @Test
    func anExpressionWithoutTextIsRefused() throws {
        let url = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
        let malformed: JSONObject = ["extension": [["url": url, "valueExpression": ["language": "text/fhirpath"]] as JSONObject]]
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/form-enablement", "version": "1.0.0",
            "status": "active", "language": "en-US", "item": [Self.item("note", "string", adding: malformed)]
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        do {
            _ = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
            Issue.record("The questionnaire was imported")
        } catch GroveQuestionnaire.Questionnaire.ConversionError.other(let message) {
            #expect(message == "Item 'note' has an enableWhenExpression without expression text")
        }
    }

    /// An item that an enclosing group disables stays disabled; its failing expression is not evaluated.
    @Test
    func anItemDisabledForAnotherReasonStaysDisabled() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("asked", "boolean"),
            Self.item("group", "group", adding: Self.when("asked", "=", "answerBoolean", true).merging([
                "item": [Self.item("target", "boolean", adding: Self.expression("%resource.item.notAFunction()"))]
            ]) { $1 })
        ]))
        responses.responses["asked"] = .init(value: .bool(false))
        #expect(responses.evaluateEnablement().states.last == .disabled)
        #expect(responses.firstUndecidedItem() == nil)
        #expect(responses.expressionFailures.isEmpty)
    }

    // MARK: Removing answers of disabled questions

    /// In a form with expressions, the answers are removed one at a time, in document order, each after a new evaluation.
    /// Removing the answer of `removed` disables `present` and enables `absent`, once before and once after it, and leaves
    /// `undecided` unknown.
    @Test
    func answersAreRemovedOneAtATimeWhereExpressionsReadThem() throws {
        let exists = "%resource.item.where(linkId = 'removed').answer.exists()"
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("gate", "boolean"),
            Self.item("absent-before", "boolean", adding: Self.expression("\(exists).not()")),
            Self.item("removed", "string", adding: Self.when("gate", "=", "answerBoolean", true)),
            Self.item("present", "boolean", adding: Self.expression(exists)),
            Self.item("absent-after", "boolean", adding: Self.expression("\(exists).not()")),
            Self.item("undecided", "boolean", adding: Self.expression("iif(\(exists), false, 1)"))
        ]))
        responses.responses["gate"] = .init(value: .bool(false))
        responses.responses["removed"] = .init(value: .string("Stored"))
        responses.responses["present"] = .init(value: .bool(true))
        #expect(try responses.shouldEnable(task: Self.task("present", in: responses)))
        #expect(try !responses.shouldEnable(task: Self.task("absent-before", in: responses)))
        #expect(responses.firstUndecidedItem() == nil)
        // The evaluation the lookups made, one after each of the two removals, and none for the checks around them.
        #expect(responses.enablementCache.evaluationCount == 1)
        #expect(Self.countSubmissionEvaluations(responses, undecided: "undecided") == 2)
        #expect(responses.responses["removed"].value == .none)
        #expect(responses.responses["present"].value == .none)
        #expect(try responses.shouldEnable(task: Self.task("absent-before", in: responses)))
        #expect(try responses.shouldEnable(task: Self.task("absent-after", in: responses)))
        #expect(responses.firstUndecidedItem()?.id == "undecided")
        #expect(responses.enablementCache.evaluationCount == 3)
    }

    /// The visit continues after a removed answer instead of starting over: `kept` is enabled while `first` or `second` is
    /// absent, so removing `first` disables it only until `second` is removed as well, and its answer stays.
    @Test
    func theRemovalContinuesAfterTheRemovedAnswer() throws {
        let answered = { (linkId: String) in "%resource.item.where(linkId = '\(linkId)').answer" }
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("gate", "boolean"),
            Self.item("kept", "string", adding: Self.expression("\(answered("first")).exists() or \(answered("second")).empty()")),
            Self.item("first", "string", adding: Self.when("gate", "=", "answerBoolean", true)),
            Self.item("second", "string", adding: Self.when("gate", "=", "answerBoolean", true))
        ]))
        responses.responses["gate"] = .init(value: .bool(false))
        responses.responses["kept"] = .init(value: .string("Kept"))
        responses.responses["first"] = .init(value: .string("First"))
        responses.responses["second"] = .init(value: .string("Second"))
        #expect(try responses.shouldEnable(task: Self.task("kept", in: responses)))
        // The checks and the first visit use the kept evaluation; each removal makes one more.
        #expect(Self.countSubmissionEvaluations(responses) == 2)
        #expect(responses.responses["kept"].value == .string("Kept"))
        #expect(responses.responses["first"].value == .none)
        #expect(responses.responses["second"].value == .none)
        #expect(try responses.shouldEnable(task: Self.task("kept", in: responses)))
    }

    /// Nothing to remove takes no evaluation beyond the one the checks share.
    @Test
    func submittingWithNothingToRemoveEvaluatesOnce() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("gate", "boolean"),
            Self.item("asked", "string", adding: Self.expression("%resource.item.where(linkId = 'gate').answer.value = true"))
        ]))
        responses.responses["gate"] = .init(value: .bool(true))
        responses.responses["asked"] = .init(value: .string("Asked"))
        #expect(Self.countSubmissionEvaluations(responses) == 1)
        #expect(responses.responses["asked"].value == .string("Asked"))
    }

    /// Without expressions, one evaluation decides every removal, and the containers of options that are no longer selected
    /// go too.
    @Test
    func answersAreRemovedInOneChangeWithoutExpressions() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(id: "first", title: "", kind: .freeText(.init()), enabledCondition: .responseValueComparison(
                        taskId: "gate", operator: .equal, value: .bool(true)
                    )),
                    .init(id: "second", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "first")),
                    .init(id: "rounds", title: "", kind: .choice(.init(
                        options: [.init(id: "a", title: "A"), .init(id: "b", title: "B")],
                        allowsMultipleSelection: false,
                        followUpTasks: [.init(id: "played", title: "", kind: .boolean)]
                    )))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["gate"] = .init(value: .bool(false))
        responses.responses["first"] = .init(value: .string("First"))
        responses.responses["second"] = .init(value: .string("Second"))
        responses.responses["rounds"] = .init(value: .choice(.init(selectedOptions: ["a"])))
        responses.view(appending: .init().appending(taskId: "rounds").appending(choiceOption: "a")).responses["played"] = .init(value: .bool(true))
        responses.responses["rounds"].value = .choice(.init(selectedOptions: ["b"]))
        // One evaluation for the first check and the removals, and one for the check after them.
        #expect(Self.countSubmissionEvaluations(responses) == 2)
        #expect(responses.responses["first"].value == .none)
        // An answer of a disabled question counts as absent, so the question it enables is disabled as well.
        #expect(responses.responses["second"].value == .none)
        #expect(responses.responses["rounds"].nestedResponses.isEmpty)
        #expect(responses.responses["rounds"].value == .choice(.init(selectedOptions: ["b"])))
    }

    /// Removing the last answer of a container of a custom kind removes the container, which moves what later items read:
    /// `summary` reads the unanswered `played` of `b` until `detail` is removed from it, then the answered one of `a`. Asking
    /// for no `played`, that disables it, and its answer goes in the same change; asking for one, that enables it, and its
    /// answer, disabled before, is kept.
    @Test(arguments: [true, false])
    func removingTheLastAnswerOfACustomContainerIsEvaluatedAgain(isNegated: Bool) throws {
        let played = GroveQuestionnaire.Questionnaire.Condition.hasResponse(taskId: "played")
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "custom", title: "", kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [
                        .init(id: "played", title: "", kind: .boolean),
                        .init(id: "detail", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "played"))
                    ]))),
                    .init(id: "summary", title: "", kind: .freeText(.init()), enabledCondition: isNegated ? .not(played) : played)
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["custom"] = .init(value: .string("entries"))
        let container = { (id: String) in
            responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: id))
        }
        container("a").responses["played"] = .init(value: .bool(true))
        container("b").responses["detail"] = .init(value: .string("Detail"))
        responses.responses["summary"] = .init(value: .string("Summary"))
        #expect(try responses.shouldEnable(task: Self.task("summary", in: responses)) == isNegated)
        // The first check uses the evaluation made for the lookup; one follows when the container went, and after removing
        // `summary` one more is made for the check after the removal, which otherwise uses the one before.
        #expect(Self.countSubmissionEvaluations(responses) == (isNegated ? 2 : 1))
        #expect(responses.responses["custom"].nestedResponses.keys.map(\.self) == [.choiceOption("a")])
        #expect(responses.responses["summary"].value == (isNegated ? .none : .string("Summary")))
        #expect(try responses.shouldEnable(task: Self.task("summary", in: responses)) == !isNegated)
        #expect(container("a").responses["played"].value == .bool(true))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// An answer left in a container only by a display, such as one a draft restored, does not keep the container: the
    /// displays' answers go first, the result is evaluated, and `summary`, which then reads the answered `played` of `a`,
    /// keeps its answer.
    @Test
    func aDisplaysAnswerDoesNotKeepAContainerDuringTheRemoval() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "custom", title: "", kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [
                        .init(id: "played", title: "", kind: .boolean),
                        .init(id: "detail", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "played")),
                        .init(id: "heading", title: "", kind: .instructional(""))
                    ]))),
                    .init(id: "summary", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "played"))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["custom"] = .init(value: .string("entries"))
        let container = { (id: String) in
            responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: id))
        }
        container("a").responses["played"] = .init(value: .bool(true))
        container("b").responses["detail"] = .init(value: .string("Detail"))
        container("b").responses["heading"] = .init(value: .string("Old heading"))
        responses.responses["summary"] = .init(value: .string("Summary"))
        #expect(try !responses.shouldEnable(task: Self.task("summary", in: responses)))
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(responses.responses["custom"].nestedResponses.keys.map(\.self) == [.choiceOption("a")])
        #expect(responses.responses["summary"].value == .string("Summary"))
        #expect(try responses.shouldEnable(task: Self.task("summary", in: responses)))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// On the one-at-a-time removal, which a calculation or an expression selects, the displays' answers also go before the
    /// first disabled answer: `summary` is disabled only while the answer of `heading` keeps the container `b`, and keeps
    /// its answer.
    @Test(arguments: ["calculation", "expression"])
    func aDisplaysAnswerGoesFirstInTheOneAtATimeRemoval(selectedBy trigger: String) throws {
        final class ConstantEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .true
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                .bool(true)
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                true
            }
        }
        let unrelated: GroveQuestionnaire.Questionnaire.Task = trigger == "calculation"
            ? .init(id: "total", title: "", kind: .boolean, isOptional: true, calculatedExpression: "true")
            : .init(id: "extra", title: "", kind: .boolean, isOptional: true, enabledCondition: .expression("true"))
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "custom", title: "", kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [
                        .init(id: "played", title: "", kind: .boolean),
                        .init(id: "detail", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "played")),
                        .init(id: "heading", title: "", kind: .instructional(""))
                    ]))),
                    .init(id: "summary", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "played")),
                    unrelated
                ])
            ]
        )
        questionnaire.expressionEngine = ConstantEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["custom"] = .init(value: .string("entries"))
        let container = { (id: String) in
            responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: id))
        }
        container("a").responses["played"] = .init(value: .bool(true))
        container("b").responses["heading"] = .init(value: .string("Old heading"))
        responses.responses["summary"] = .init(value: .string("Summary"))
        #expect(try !responses.shouldEnable(task: Self.task("summary", in: responses)))
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(responses.responses["custom"].nestedResponses.keys.map(\.self) == [.choiceOption("a")])
        #expect(responses.responses["summary"].value == .string("Summary"))
        #expect(try responses.shouldEnable(task: Self.task("summary", in: responses)))
    }

    /// A calculated answer of a custom kind that one pass empties and the next restores keeps its containers: `copy`
    /// follows `source` one pass late, and the answer is there while both agree. A change that ends empty removes them.
    @Test(arguments: [(QuestionnaireResponses.Response.Value.bool(false), true), (QuestionnaireResponses.Response.Value.none, false)])
    func aRecalculatedCustomAnswerThatReturnsKeepsItsContainers(newSource: QuestionnaireResponses.Response.Value, isKept: Bool) throws {
        final class LateEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                let source = responses.responses["source"].value
                guard expression == "custom" else {
                    return source
                }
                return source != .none && source == responses.responses["copy"].value ? .string("Present") : QuestionnaireResponses.Response.Value.none
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "source", title: "", kind: .boolean),
                    .init(id: "copy", title: "", kind: .boolean, calculatedExpression: "copy"),
                    .init(
                        id: "custom",
                        title: "",
                        kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [.init(id: "played", title: "", kind: .boolean)])),
                        calculatedExpression: "custom"
                    )
                ])
            ]
        )
        questionnaire.expressionEngine = LateEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["source"] = .init(value: .bool(true))
        #expect(responses.responses["custom"].value == .string("Present"))
        let container = responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: "a"))
        container.responses["played"] = .init(value: .bool(true))
        responses.responses["source"] = .init(value: newSource)
        #expect(responses.responses["custom"].value == (isKept ? .string("Present") : .none))
        #expect(container.responses["played"].value == (isKept ? .bool(true) : .none))
    }

    /// A calculated answer of a custom kind that changes, also only in its Unicode normalization, keeps the containers
    /// stored beneath it, which name no option; the removal that recalculates it keeps them too.
    @Test
    func aRecalculatedCustomAnswerKeepsItsContainers() throws {
        final class Calculation: QuestionnaireExpressionEngine, @unchecked Sendable {
            var value = "caf\u{e9}"

            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                .string(value)
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        let engine = Calculation()
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(
                        id: "custom",
                        title: "",
                        kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [.init(id: "played", title: "", kind: .boolean)])),
                        calculatedExpression: "calculation"
                    ),
                    .init(id: "other", title: "", kind: .freeText(.init()), isOptional: true),
                    .init(id: "gated", title: "", kind: .freeText(.init()), enabledCondition: .not(.hasResponse(taskId: "other")))
                ])
            ]
        )
        questionnaire.expressionEngine = engine
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        // The bytes of the calculated text, none without one.
        func calculated() -> [UInt8] {
            if case .string(let text) = responses.responses["custom"].value { Array(text.utf8) } else { [] }
        }
        // Any answer recalculates: the calculated answer is there before its container is.
        responses.responses["other"] = .init(value: .string("First"))
        #expect(calculated() == Array("caf\u{e9}".utf8))
        let container = responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: "a"))
        container.responses["played"] = .init(value: .bool(true))
        #expect(container.responses["played"].value == .bool(true))
        engine.value = "cafe\u{301}"
        responses.responses["other"] = .init(value: .string("Changed"))
        #expect(calculated() == Array("cafe\u{301}".utf8))
        #expect(container.responses["played"].value == .bool(true))
        // The removal of `gated` recalculates the answer, which changes again.
        responses.responses["gated"] = .init(value: .string("Removed"))
        engine.value = "caf\u{e9}"
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(responses.responses["gated"].value == .none)
        #expect(calculated() == Array("caf\u{e9}".utf8))
        #expect(container.responses["played"].value == .bool(true))
    }

    /// A choice without options offers codings, as the pair rules read it: a comparison with a coding is decided, and
    /// holds for `notEqual` while the choice is unanswered.
    @Test
    func aChoiceWithoutOptionsComparesCodings() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "choice", title: "", kind: .choice(.init(options: [], allowsMultipleSelection: false)), isOptional: true),
                    .init(id: "gated", title: "", kind: .boolean, enabledCondition: .responseValueComparison(
                        taskId: "choice", operator: .notEqual, value: .coding(system: "urn:s", code: "red")
                    ))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(try responses.shouldEnable(task: Self.task("gated", in: responses)))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// The evaluation made once a container went is guarded as every other one: a comparison that changes an answer while
    /// it is made stops the removal, which then changes nothing and keeps the changed answer.
    @Test
    func anAnswerChangedDuringTheEvaluationAfterARemovedContainerStopsTheRemoval() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "custom", title: "", kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [
                        .init(id: "played", title: "", kind: .boolean),
                        .init(id: "detail", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "played"))
                    ]))),
                    .init(id: "compared", title: "", kind: .custom(MutatingComparisonKind.self, config: EmptyQuestionKindConfig())),
                    .init(id: "watched", title: "", kind: .freeText(.init()), enabledCondition: .responseValueComparison(
                        taskId: "compared", operator: .equal, value: .string("x")
                    )),
                    .init(id: "note", title: "", kind: .freeText(.init()))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["custom"] = .init(value: .string("entries"))
        let container = { (id: String) in
            responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: id))
        }
        container("a").responses["played"] = .init(value: .bool(true))
        container("b").responses["detail"] = .init(value: .string("Detail"))
        responses.responses["compared"] = .init(value: .string("x"))
        #expect(responses.firstUndecidedItem() == nil)
        MutatingComparisonKind.responses = responses
        MutatingComparisonKind.mutatesOnNextCall = true
        defer {
            MutatingComparisonKind.responses = nil
            MutatingComparisonKind.mutatesOnNextCall = false
        }
        #expect(!responses.purgeResponsesToDisabledTasks())
        #expect(responses.responses["note"].value == .string("Changed"))
        #expect(container("b").responses["detail"].value == .string("Detail"))
    }

    /// Removing an unused container changes what an expression reads, so the removal goes on after it: `asked` is enabled
    /// while `rounds` holds the container of an option that is no longer selected, and its answer goes once the container
    /// has gone.
    @Test
    func removingAnUnusedContainerContinuesTheRemoval() throws {
        final class ContainerEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                nil
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                !responses.responses["rounds"].nestedResponses.isEmpty
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "rounds", title: "", kind: .choice(.init(
                        options: [.init(id: "a", title: "A"), .init(id: "b", title: "B")],
                        allowsMultipleSelection: false,
                        followUpTasks: [.init(id: "played", title: "", kind: .boolean)]
                    ))),
                    .init(id: "asked", title: "", kind: .freeText(.init()), enabledCondition: .expression("containers"))
                ])
            ]
        )
        questionnaire.expressionEngine = ContainerEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["rounds"] = .init(value: .choice(.init(selectedOptions: ["a"])))
        responses.view(appending: .init().appending(taskId: "rounds").appending(choiceOption: "a")).responses["played"] = .init(value: .bool(true))
        responses.responses["rounds"].value = .choice(.init(selectedOptions: ["b"]))
        responses.responses["asked"] = .init(value: .string("Asked"))
        #expect(try responses.shouldEnable(task: Self.task("asked", in: responses)))
        // The first check uses the evaluation made for the lookup; one follows when the container went, and one when the
        // answer went, which the last check uses.
        #expect(Self.countSubmissionEvaluations(responses) == 2)
        #expect(responses.responses["rounds"].nestedResponses.isEmpty)
        #expect(responses.responses["asked"].value == .none)
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// Unused containers go before any disabled answer, and the visit then starts again: the unused container of `rounds`,
    /// or the answer of a display that is all its container holds, goes first, which disables `A` and `C` while `A` is
    /// answered. Visited from the start, `A` goes first, which enables `C` again, so its answer stays; `B`, disabled by its
    /// gate, goes too.
    @Test(arguments: [false, true])
    func unusedContainersGoBeforeTheDisabledAnswers(holdsOnlyADisplay: Bool) throws {
        final class ContainerEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                nil
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                let hasContainer = !responses.responses["rounds"].nestedResponses.isEmpty
                return expression == "A" ? hasContainer : hasContainer || responses.responses["A"].value == .none
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(id: "rounds", title: "", kind: .choice(.init(
                        options: [.init(id: "a", title: "A"), .init(id: "b", title: "B")],
                        allowsMultipleSelection: false,
                        followUpTasks: [.init(id: "played", title: "", kind: .boolean), .init(id: "heading", title: "", kind: .instructional(""))]
                    ))),
                    .init(id: "A", title: "", kind: .freeText(.init()), enabledCondition: .expression("A")),
                    .init(id: "B", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
                    .init(id: "C", title: "", kind: .freeText(.init()), enabledCondition: .expression("C"))
                ])
            ]
        )
        questionnaire.expressionEngine = ContainerEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["rounds"] = .init(value: .choice(.init(selectedOptions: ["a"])))
        let container = responses.view(appending: .init().appending(taskId: "rounds").appending(choiceOption: "a"))
        if holdsOnlyADisplay {
            // As a restored draft can hold it: the option stays selected.
            container.responses["heading"] = .init(value: .string("Old heading"))
        } else {
            container.responses["played"] = .init(value: .bool(true))
            responses.responses["rounds"].value = .choice(.init(selectedOptions: ["b"]))
        }
        #expect(!responses.responses["rounds"].nestedResponses.isEmpty)
        for id in ["A", "B", "C"] {
            responses.responses[id] = .init(value: .string(id))
        }
        #expect(try responses.shouldEnable(task: Self.task("C", in: responses)))
        _ = Self.countSubmissionEvaluations(responses)
        #expect(responses.responses["rounds"].nestedResponses.isEmpty)
        #expect(responses.responses["A"].value == .none)
        #expect(responses.responses["B"].value == .none)
        #expect(responses.responses["C"].value == .string("C"))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// The containers of a removed answer count as removed containers: `B` is disabled by its gate, and its selected option
    /// holds an answered follow-up, which `A` and `C` read. Nothing goes before `B`, whose removal takes the container too,
    /// so the visit starts again, and `A` goes first, which enables `C` again, so its answer stays.
    @Test
    func theContainersOfARemovedAnswerStartTheVisitAgain() throws {
        final class OwnContainerEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                nil
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                let hasContainer = !responses.responses["B"].nestedResponses.isEmpty
                return expression == "A" ? hasContainer : hasContainer || responses.responses["A"].value == .none
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(id: "A", title: "", kind: .freeText(.init()), enabledCondition: .expression("A")),
                    .init(
                        id: "B",
                        title: "",
                        kind: .choice(.init(
                            options: [.init(id: "a", title: "A"), .init(id: "b", title: "B")],
                            allowsMultipleSelection: false,
                            followUpTasks: [.init(id: "played", title: "", kind: .boolean)]
                        )),
                        enabledCondition: .hasResponse(taskId: "gate")
                    ),
                    .init(id: "C", title: "", kind: .freeText(.init()), enabledCondition: .expression("C"))
                ])
            ]
        )
        questionnaire.expressionEngine = OwnContainerEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["B"] = .init(value: .choice(.init(selectedOptions: ["a"])))
        responses.view(appending: .init().appending(taskId: "B").appending(choiceOption: "a")).responses["played"] = .init(value: .bool(true))
        responses.responses["A"] = .init(value: .string("A"))
        responses.responses["C"] = .init(value: .string("C"))
        #expect(try responses.shouldEnable(task: Self.task("C", in: responses)))
        _ = Self.countSubmissionEvaluations(responses)
        #expect(responses.responses["B"].value == .none)
        #expect(responses.responses["B"].nestedResponses.isEmpty)
        #expect(responses.responses["A"].value == .none)
        #expect(responses.responses["C"].value == .string("C"))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// A form with a calculation removes answers one at a time: removing `P` and its follow-up makes the calculated `F`
    /// true, which enables `after` when it asks for a true `F`, so its answer, given while `F` was false, is kept. When
    /// `after` asks for a false `F`, the changed answer disables it, and its answer is removed too.
    @Test(arguments: [true, false])
    func aCalculatedAnswerThatChangesWithTheRemovalIsEvaluatedAgain(afterIsEnabledWhen: Bool) throws {
        final class AbsenceEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                .bool(responses.responses["P"].value == .none)
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(
                        id: "P",
                        title: "",
                        kind: .choice(.init(
                            options: [.init(id: "yes", title: "Yes")],
                            allowsMultipleSelection: false,
                            followUpTasks: [.init(id: "detail", title: "", kind: .freeText(.init()))]
                        )),
                        enabledCondition: .hasResponse(taskId: "gate")
                    ),
                    .init(id: "F", title: "", kind: .boolean, calculatedExpression: "P.empty()"),
                    .init(id: "after", title: "", kind: .freeText(.init()), enabledCondition: .responseValueComparison(
                        taskId: "F", operator: .equal, value: .bool(afterIsEnabledWhen)
                    ))
                ])
            ]
        )
        questionnaire.expressionEngine = AbsenceEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["P"] = .init(value: .choice(.init(selectedOptions: ["yes"])))
        responses.view(appending: .init().appending(taskId: "P").appending(choiceOption: "yes")).responses["detail"] = .init(value: .string("Detail"))
        responses.responses["after"] = .init(value: .string("After"))
        #expect(responses.responses["F"].value == .bool(false))
        #expect(try responses.shouldEnable(task: Self.task("after", in: responses)) == !afterIsEnabledWhen)
        _ = Self.countSubmissionEvaluations(responses)
        #expect(responses.responses["P"].value == .none)
        #expect(responses.responses["F"].value == .bool(true))
        #expect(try responses.shouldEnable(task: Self.task("after", in: responses)) == afterIsEnabledWhen)
        #expect(responses.responses["after"].value == (afterIsEnabledWhen ? .string("After") : .none))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// A calculation that deselects an option in one pass and selects it again in the next keeps the option's follow-up
    /// answer: `copy` follows `source` one pass late, and `result` is `yes` while both agree. A change that ends with the
    /// other option removes it.
    @Test(arguments: [(QuestionnaireResponses.Response.Value.bool(false), true), (QuestionnaireResponses.Response.Value.none, false)])
    func aRecalculationThatSelectsAnOptionAgainKeepsItsFollowUp(newSource: QuestionnaireResponses.Response.Value, isKept: Bool) throws {
        final class LateEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                let source = responses.responses["source"].value
                guard expression == "result" else {
                    return source
                }
                let agree = source != .none && source == responses.responses["copy"].value
                return .choice(.init(selectedOptions: [agree ? "yes" : "no"]))
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "source", title: "", kind: .boolean),
                    .init(id: "copy", title: "", kind: .boolean, calculatedExpression: "copy"),
                    .init(
                        id: "result",
                        title: "",
                        kind: .choice(.init(
                            options: [.init(id: "yes", title: "Yes"), .init(id: "no", title: "No")],
                            allowsMultipleSelection: false,
                            followUpTasks: [.init(id: "detail", title: "", kind: .freeText(.init()), isOptional: true)]
                        )),
                        calculatedExpression: "result"
                    )
                ])
            ]
        )
        questionnaire.expressionEngine = LateEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["source"] = .init(value: .bool(true))
        #expect(responses.responses["result"].value.choiceValue.selectedOptions == ["yes"])
        let detail = responses.view(appending: .init().appending(taskId: "result").appending(choiceOption: "yes"))
        detail.responses["detail"] = .init(value: .string("Keep"))
        responses.responses["source"] = .init(value: newSource)
        #expect(responses.responses["result"].value.choiceValue.selectedOptions == (isKept ? ["yes"] : ["no"]))
        #expect(detail.responses["detail"].value == (isKept ? .string("Keep") : .none))
    }

    /// A calculated answer that changes the number of occurrences before the removed answer starts the visit again: `Q`
    /// selects three options while `B` has an answer and one otherwise, so removing `B` moves `A` to where `B` was. `A` is
    /// removed before `C`, whose expression holds again once `A` is gone, so the answer of `C` is kept, as is the follow-up
    /// answer beneath `o1`, which stays selected, though the calculation then names it by its code `red`.
    @Test
    func aRecalculationThatMovesOccurrencesStartsTheVisitAgain() throws {
        final class ShiftingEngine: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                .choice(.init(selectedOptions: responses.responses["B"].value == .none ? ["red"] : ["o1", "o2", "o3"]))
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                responses.responses["B"].value != .none || responses.responses["A"].value == .none
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(
                        id: "Q",
                        title: "",
                        kind: .choice(.init(
                            options: [
                                .init(id: "o1", title: "o1", fhirCoding: .init(system: URL(string: "urn:colors"), code: "red")),
                                .init(id: "o2", title: "o2"),
                                .init(id: "o3", title: "o3")
                            ],
                            allowsMultipleSelection: true,
                            followUpTasks: [.init(id: "d", title: "", kind: .freeText(.init()), isOptional: true)]
                        )),
                        calculatedExpression: "q"
                    ),
                    .init(id: "B", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
                    .init(id: "A", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
                    .init(id: "C", title: "", kind: .freeText(.init()), enabledCondition: .expression("c"))
                ])
            ]
        )
        questionnaire.expressionEngine = ShiftingEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        for id in ["B", "A", "C"] {
            responses.responses[id] = .init(value: .string(id))
        }
        let kept = responses.view(appending: .init().appending(taskId: "Q").appending(choiceOption: "o1"))
        kept.responses["d"] = .init(value: .string("Keep"))
        #expect(responses.responses["Q"].value.choiceValue.selectedOptions.count == 3)
        #expect(try responses.shouldEnable(task: Self.task("C", in: responses)))
        _ = Self.countSubmissionEvaluations(responses)
        #expect(responses.responses["B"].value == .none)
        #expect(responses.responses["A"].value == .none)
        #expect(responses.responses["C"].value == .string("C"))
        // The follow-up answer of the option that stays selected is kept with it.
        #expect(responses.responses["Q"].value.choiceValue.selectedOptions == ["red"])
        #expect(kept.responses["d"].value == .string("Keep"))
    }

    /// A calculation that changes another answer while the answers are recalculated after a removal stops the removal, and
    /// the changed answer is kept.
    @Test
    func anAnswerChangedByACalculationDuringTheRemovalStopsIt() throws {
        final class ChangingEngine: QuestionnaireExpressionEngine, @unchecked Sendable {
            private var hasChanged = false

            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                guard responses.responses["P"].value == .none else {
                    return .bool(false)
                }
                if !hasChanged {
                    hasChanged = true
                    responses.responses["note"] = .init(value: .string("Changed"))
                }
                return .bool(true)
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(id: "P", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
                    .init(id: "F", title: "", kind: .boolean, calculatedExpression: "P.empty()"),
                    .init(id: "note", title: "", kind: .freeText(.init()))
                ])
            ]
        )
        questionnaire.expressionEngine = ChangingEngine()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["P"] = .init(value: .string("P"))
        #expect(responses.firstUndecidedItem() == nil)
        #expect(!responses.purgeResponsesToDisabledTasks())
        #expect(responses.responses["note"].value == .string("Changed"))
    }

    /// A selected token that names no option is an answer that cannot be read: it exists, and every comparison with it is
    /// unknown, so the question that depends on it keeps its answer.
    @Test(arguments: ["exists", "equal", "notEqual"])
    func anUnknownSelectedTokenIsAnUnreadableAnswer(condition: String) throws {
        typealias Condition = GroveQuestionnaire.Questionnaire.Condition
        let gate: Condition = switch condition {
        case "exists": .hasResponse(taskId: "color")
        case "equal": .responseValueComparison(taskId: "color", operator: .equal, value: .SCMCOption(id: "red"))
        default: .responseValueComparison(taskId: "color", operator: .notEqual, value: .SCMCOption(id: "red"))
        }
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "color", title: "Color", kind: .choice(.init(options: [.init(id: "red", title: "Red")], allowsMultipleSelection: false))),
                    .init(id: "more", title: "More", kind: .freeText(.init()), enabledCondition: gate)
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["color"] = .init(value: .choice(.init(selectedOptions: ["gone"])))
        responses.responses["more"] = .init(value: .string("More"))
        if condition == "exists" {
            #expect(try responses.shouldEnable(task: Self.task("more", in: responses)))
            #expect(responses.firstUndecidedItem() == nil)
            #expect(responses.purgeResponsesToDisabledTasks())
        } else {
            #expect(responses.firstUndecidedItem()?.id == "more")
            // The removal completes; an item whose enablement is unknown keeps its answer.
            #expect(responses.purgeResponsesToDisabledTasks())
        }
        #expect(responses.responses["more"].value == .string("More"))
        #expect(responses.responses["color"].value == .choice(.init(selectedOptions: ["gone"])))
    }

    /// Follow-up answers are stored under the id of their option, which the evaluation and the export read; a container
    /// under the option's code belongs to no option, also a code with the same characters as the id in another
    /// normalization, so the evaluation reads nothing in it and the removal takes it away, with the answer that depends on
    /// it. Beneath the id, the same answer is read, kept and exported.
    @Test(arguments: [("o1", "red", "red"), ("o1", "red", "o1"), ("\u{e9}", "e\u{301}", "e\u{301}")])
    func aContainerUnderAnOptionsCodeBelongsToNoOption(optionId: String, code: String, key: String) throws {
        let system = try #require(URL(string: "urn:colors"))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/containers",
                url: URL(string: "https://example.org/fhir/Questionnaire/containers"),
                version: "1.0.0",
                language: "en-US",
                title: "Containers",
                explainer: ""
            ),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "Q", title: "Q", kind: .choice(.init(
                        options: [.init(id: optionId, title: "Red", fhirCoding: .init(system: system, code: code))],
                        allowsMultipleSelection: false,
                        followUpTasks: [.init(id: "d", title: "D", kind: .freeText(.init()), isOptional: true)]
                    ))),
                    .init(id: "summary", title: "Summary", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "d"))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        var container = QuestionnaireResponses.Responses()
        container["d"] = .init(value: .string("Keep"))
        responses.responses["Q"] = .init(value: .choice(.init(selectedOptions: [optionId])), nestedResponses: [.choiceOption(key): container])
        responses.responses["summary"] = .init(value: .string("Summary"))
        let isUnderId = key.utf8.elementsEqual(optionId.utf8)
        #expect(try responses.shouldEnable(task: Self.task("summary", in: responses)) == isUnderId)
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(responses.responses["Q"].value.choiceValue.selectedOptions.map { Array($0.utf8) } == [Array(optionId.utf8)])
        let kept = responses.responses["Q"].nestedResponses
        #expect(kept.keys.map { key -> [UInt8] in
            guard case .choiceOption(let id) = key else {
                return []
            }
            return Array(id.utf8)
        } == (isUnderId ? [Array(optionId.utf8)] : []))
        #expect(kept[.choiceOption(optionId)]?["d"].value == (isUnderId ? .string("Keep") : nil))
        #expect(responses.responses["summary"].value == (isUnderId ? .string("Summary") : .none))
        let exported = try Self.export(responses)
        let items = exported.item ?? []
        #expect(items.map(\.linkId.value?.string) == (isUnderId ? ["Q", "summary"] : ["Q"]))
        #expect(items.map { $0.answer?.count ?? 0 } == (isUnderId ? [1, 1] : [1]))
        let answer = try #require(items.first?.answer?.first)
        guard case .coding(let coding) = answer.value else {
            Issue.record("The selection exports as its coding")
            return
        }
        #expect(coding.system?.value?.url == system)
        #expect(coding.code?.value?.string.utf8.elementsEqual(code.utf8) == true)
        // Without nested answers the answer has no item array at all; an empty one is not valid FHIR.
        #expect((answer.item == nil) == !isUnderId)
        let nested = answer.item ?? []
        #expect(nested.map(\.linkId.value?.string) == (isUnderId ? ["d"] : []))
        #expect(nested.map { $0.answer?.count ?? 0 } == (isUnderId ? [1] : []))
        #expect(nested.first?.answer?.first?.value == (isUnderId ? .string("Keep") : nil))
        #expect(items.dropFirst().first?.answer?.first?.value == (isUnderId ? .string("Summary") : nil))
    }

    /// A calculated text in another Unicode normalization than the stored one replaces it, so a condition on the calculated
    /// text as written holds.
    @Test
    func aCalculatedTextInAnotherNormalizationReplacesTheStoredOne() throws {
        final class DecomposedCalculation: QuestionnaireExpressionEngine {
            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                .string("cafe\u{301}")
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "calculated", title: "", kind: .freeText(.init()), calculatedExpression: "calculation"),
                    .init(id: "gated", title: "", kind: .freeText(.init()), enabledCondition: .responseValueComparison(
                        taskId: "calculated", operator: .equal, value: .string("cafe\u{301}")
                    ))
                ])
            ]
        )
        questionnaire.expressionEngine = DecomposedCalculation()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["calculated"] = .init(value: .string("caf\u{e9}"))
        guard case .string(let stored) = responses.responses["calculated"].value else {
            Issue.record("The calculated answer is a text")
            return
        }
        #expect(Array(stored.utf8) == Array("cafe\u{301}".utf8))
        #expect(try responses.shouldEnable(task: Self.task("gated", in: responses)))
    }

    /// The completed export reads only the outcome of an expression: the error one throws is replaced before the pair rules
    /// describe the failure, so it is not described; true and an empty result are read as they are.
    @Test
    func theExportDoesNotDescribeAThrownError() throws {
        final class Descriptions: @unchecked Sendable {
            var made = 0
        }
        struct CountedError: Error, CustomStringConvertible {
            let descriptions: Descriptions
            var description: String {
                descriptions.made += 1
                return "counted"
            }
        }
        let descriptions = Descriptions()
        let evaluator = PairExpressionEvaluator { expression, _ in
            switch expression {
            case "true": true
            case "empty": nil
            default: throw CountedError(descriptions: descriptions)
            }
        }.undescribingErrors()
        do {
            _ = try evaluator.evaluate("throws", path: "QuestionnaireResponse")
            Issue.record("The expression fails")
        } catch {
            #expect("\(error)" == "The expression failed.")
        }
        #expect(descriptions.made < 1)
        #expect(try evaluator.evaluate("true", path: "QuestionnaireResponse") == true)
        #expect(try evaluator.evaluate("empty", path: "QuestionnaireResponse") == nil)
    }

    /// An option whose id is any text, also one that looks like an internal name, holds its own follow-up answers: the
    /// free-text answer after it has none, so a later condition on the follow-up question reads the same as for any id.
    @Test(arguments: ["plain", "\u{1F}free-text"])
    func theFreeTextAnswerHoldsNoFollowUpAnswers(optionId: String) throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "pick", title: "Pick", kind: .choice(.init(
                        options: [.init(id: optionId, title: "Option")],
                        hasFreeTextOtherOption: true,
                        allowsMultipleSelection: true,
                        followUpTasks: [.init(id: "detail", title: "Detail", kind: .freeText(.init()))]
                    ))),
                    .init(id: "later", title: "Later", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "detail"))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: [optionId], freeTextOtherResponse: "Other")))
        responses.view(appending: .init().appending(taskId: "pick").appending(choiceOption: optionId)).responses["detail"] =
            .init(value: .string("Detail"))
        let evaluation = responses.evaluateEnablement()
        let form = responses.enablementRules
        let details = evaluation.items.indices.filter { form.items[evaluation.items[$0]].id == "detail" }
        #expect(details.map { evaluation.storage[$0] != nil } == [true, false])
        #expect(try !responses.shouldEnable(task: Self.task("later", in: responses)))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// A selection given as the bare code of an option names it in the form as in the exported response; a code that two
    /// options share names neither for certain, so what depends on it is unknown, and the export refuses it.
    @Test(arguments: [false, true])
    func aSelectedCodeNamesItsOptionAsTheExportDoes(isShared: Bool) throws {
        let systems = isShared ? ["https://example.org/colors", "https://example.org/shades"] : ["https://example.org/colors"]
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            [
                "linkId": "color", "text": "Color", "type": "choice",
                "answerOption": systems.map { ["valueCoding": ["system": $0, "code": "red"]] }
            ],
            [
                "linkId": "more", "text": "More", "type": "string",
                "enableWhen": [["question": "color", "operator": "=", "answerCoding": ["system": systems[0], "code": "red"]]]
            ]
        ]))
        responses.responses["color"] = .init(value: .choice(.init(selectedOptions: ["red"])))
        if isShared {
            #expect(responses.firstUndecidedItem()?.id == "more")
            let ids = systems.map { "\($0)|red" }.sorted()
            #expect(throws: ChoiceOptionResolver.ResolutionError.ambiguousCode(code: "red", optionIDs: ids)) {
                try Self.export(responses, status: .inProgress)
            }
        } else {
            #expect(try responses.shouldEnable(task: Self.task("more", in: responses)))
            let answer = try #require(try Self.export(responses).item?.first?.answer?.first)
            guard case .coding(let coding)? = answer.value else {
                Issue.record("Expected a valueCoding, got \(String(describing: answer.value))")
                return
            }
            #expect(coding.system?.value?.url.absoluteString == systems[0])
            #expect(coding.code?.value?.string == "red")
        }
    }

    // MARK: Completed export

    /// The completed export evaluates the response it builds: here `authored` and the status enable a group around a
    /// question whose enablement is unknown, which the export refuses. In progress, nothing enables the group.
    @Test(arguments: ["%resource.authored.exists()", "%resource.status != 'in-progress'"])
    func theCompletedExportEvaluatesTheResponseItBuilds(expression: String) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("day", "date", adding: ["initial": [["valueDate": "2026-08"]]]),
            Self.item("group", "group", adding: Self.expression(expression).merging([
                // A month has no order relative to a day of it.
                "item": [Self.item("target", "string", adding: Self.when("day", "<", "answerDate", "2026-08-15"))]
            ]) { $1 })
        ]))
        #expect(responses.firstUndecidedItem() == nil)
        #expect(try !responses.shouldEnable(task: Self.task("target", in: responses)))
        _ = try Self.export(responses, status: .inProgress)
        // The group is enabled; only the question inside it is undecided.
        #expect(Self.isUndecided("target", Self.refusal { try Self.export(responses) }))
        #expect(Self.isUndecided("target", Self.refusal { try Self.export(responses, status: .amended) }))
    }

    /// The completed export evaluates the questionnaire it exports: the imported one has the id `source` and no profile,
    /// the exported one has no id and the Grove profile, so these expressions enable the group around a question whose
    /// enablement is unknown in the exported pair, which the export refuses, although the form keeps the group disabled.
    @Test(arguments: ["%questionnaire.id.empty()", "%questionnaire.meta.profile.exists()"])
    func theCompletedExportEvaluatesTheQuestionnaireItExports(expression: String) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("day", "date", adding: ["initial": [["valueDate": "2026-08"]]]),
            Self.item("group", "group", adding: Self.expression(expression).merging([
                "item": [Self.item("target", "string", adding: Self.when("day", "<", "answerDate", "2026-08-15"))]
            ]) { $1 })
        ], adding: ["id": "source"]))
        #expect(responses.firstUndecidedItem() == nil)
        #expect(try !responses.shouldEnable(task: Self.task("target", in: responses)))
        _ = try Self.export(responses, status: .inProgress)
        #expect(Self.isUndecided("target", Self.refusal { try Self.export(responses) }))
        #expect(Self.isUndecided("target", Self.refusal { try Self.export(responses, status: .amended) }))
    }

    /// A pair is checked against the questionnaire it holds: with the repository id `source`, `%questionnaire.id.empty()`
    /// disables the group, so the completed and amended pair is built, which the response alone, written beside a
    /// questionnaire without an id, is not.
    @Test
    func thePairIsCheckedAgainstTheQuestionnaireItHolds() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("day", "date", adding: ["initial": [["valueDate": "2026-08"]]]),
            Self.item("group", "group", adding: Self.expression("%questionnaire.id.empty()").merging([
                "item": [Self.item("target", "string", adding: Self.when("day", "<", "answerDate", "2026-08-15"))]
            ]) { $1 })
        ]))
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            #expect(Self.isUndecided("target", Self.refusal { try Self.export(responses, status: status) }))
            func pair(repositoryID: RepositoryID?) throws -> ResourcePair {
                try ResourceBuilder().pair(
                    from: responses,
                    status: status,
                    questionnaireRepositoryID: repositoryID,
                    renderedIn: questionnaireResponseTestLocale,
                    authored: questionnaireResponseTestAuthoredAt,
                    authoredTimeZone: questionnaireResponseTestTimeZone
                )
            }
            let built = try pair(repositoryID: RepositoryID("source"))
            #expect(built.questionnaire.id?.value?.string == "source")
            #expect(built.response.status.value == status)
            #expect(Self.isUndecided("target", Self.refusal { try pair(repositoryID: nil) }))
        }
    }

    /// Only the FHIRPath engine reads the exported response, so the completed export counts an expression evaluated by
    /// another engine as unknown, also one that passes every call on to the FHIRPath engine.
    @Test
    func theCompletedExportRefusesExpressionsOfAnotherEngine() throws {
        final class Forwarding: QuestionnaireExpressionEngine {
            let engine: any QuestionnaireExpressionEngine

            init(_ engine: any QuestionnaireExpressionEngine) {
                self.engine = engine
            }

            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                try engine.evaluateBoolean(expression, scope: scope, in: responses)
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                try engine.evaluateValue(expression, for: task, in: responses)
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                try engine.evaluateEnablement(expression, scope: scope, in: responses)
            }
        }
        var questionnaire = try Self.questionnaire([
            Self.item("note", "string"),
            Self.item("group", "group", adding: Self.expression("%resource.authored.exists()").merging([
                "item": [Self.item("target", "string")]
            ]) { $1 })
        ])
        questionnaire.expressionEngine = try Forwarding(#require(questionnaire.expressionEngine))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        // While answering, the forwarded engine decides the group.
        #expect(responses.firstUndecidedItem() == nil)
        _ = try Self.export(responses, status: .inProgress)
        #expect(Self.isUndecided("group", Self.refusal { try Self.export(responses) }))
    }

    /// The completed export evaluates the response with its writer context: a group that the writer context enables holds
    /// a question whose enablement is unknown, and a group that it disables holds one only without it.
    @Test(arguments: [(".exists()", true), (".empty()", false)])
    func theCompletedExportEvaluatesTheWriterContext(test: String, refusesWithContext: Bool) throws {
        let url = QuestionnaireWriterContext.canonicalURL.value?.url.absoluteString ?? ""
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("day", "date", adding: ["initial": [["valueDate": "2026-08"]]]),
            Self.item("group", "group", adding: Self.expression("%resource.extension.where(url = '\(url)')\(test)").merging([
                // A month has no order relative to a day of it.
                "item": [Self.item("target", "string", adding: Self.when("day", "<", "answerDate", "2026-08-15"))]
            ]) { $1 })
        ]))
        let context = try QuestionnaireWriterContext(
            applicationIdentifier: BusinessIdentifier(system: "https://example.org/fhir/NamingSystem/application", value: "app"),
            applicationName: "App",
            applicationVersion: "1.0.0"
        )
        func export(with writerContext: QuestionnaireWriterContext?) throws -> ModelsR4.QuestionnaireResponse {
            try ResourceBuilder().response(
                from: responses,
                writerContext: writerContext,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        if refusesWithContext {
            #expect(Self.isUndecided("target", Self.refusal { try export(with: context) }))
            let exported = try export(with: nil)
            #expect(exported.extension?.contains { $0.url.value?.url.absoluteString == url } != true)
        } else {
            let exported = try export(with: context)
            #expect(exported.extension?.contains { $0.url.value?.url.absoluteString == url } == true)
            #expect(Self.isUndecided("target", Self.refusal { try export(with: nil) }))
        }
    }

    // MARK: Exact texts

    /// Two comparisons with canonically equivalent texts stay two, in either order: the composed answer equals only one of
    /// them, so the conjunction does not hold.
    @Test(arguments: [false, true])
    func canonicallyEquivalentValuesStayTwoConditions(isReversed: Bool) throws {
        let composed = "\u{e9}", decomposed = "e\u{301}"
        let values = isReversed ? [decomposed, composed] : [composed, decomposed]
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("source", "string"),
            Self.item("target", "string", adding: [
                "enableWhen": values.map { ["question": "source", "operator": "=", "answerString": $0] as JSONObject },
                "enableBehavior": "all"
            ])
        ]))
        let target = try Self.task("target", in: responses)
        guard case .all(let conditions) = target.enabledCondition else {
            Issue.record("Expected a conjunction, not \(target.enabledCondition)")
            return
        }
        #expect(conditions.count == 2)
        responses.responses["source"] = .init(value: .string(composed))
        #expect(!responses.shouldEnable(task: target))
        #expect(responses.isEnablementSettled(for: target))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// Expressions that differ only in canonically equivalent characters have results of their own, whichever comes first:
    /// the Kelvin sign does not match `^K$`. Their failures are recorded apart as well.
    @Test(arguments: [false, true])
    func canonicallyEquivalentExpressionsHaveTheirOwnResults(isReversed: Bool) throws {
        func constraint(_ expression: String) -> JSONObject {
            [
                "url": "http://hl7.org/fhir/StructureDefinition/targetConstraint",
                "extension": [
                    ["url": "expression", "valueExpression": ["language": "text/fhirpath", "expression": expression]] as JSONObject,
                    ["url": "human", "valueString": "Rejected by \(expression)"]
                ]
            ]
        }
        let matching = ["'K'.matches('^K$')", "'\u{212A}'.matches('^K$')"]
        let failing = ["'\u{e9}'.notAFunction()", "'e\u{301}'.notAFunction()"]
        /// The message that rejects the answer `K` to a question with the constraints of `expressions`, `nil` if it is valid,
        /// with the number of expressions that failed to evaluate.
        func rejection(_ expressions: [String]) throws -> (message: String?, failures: Int) {
            let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
                Self.item("code", "string", adding: ["extension": expressions.map(constraint)])
            ]))
            responses.responses["code"] = .init(value: .string("K"))
            switch responses.validateResponse(for: try Self.task("code", in: responses)) {
            case .ok:
                return (nil, responses.expressionFailures.count)
            case .invalid(let message):
                return (String(localized: message), responses.expressionFailures.count)
            case .incomplete:
                Issue.record("A constraint that does not hold makes the answer invalid, not incomplete")
                return ("incomplete", responses.expressionFailures.count)
            }
        }
        // Each alone: the ASCII constraint holds, and the Kelvin sign's rejects the answer; together, in either order, the
        // Kelvin sign's rejects it. Nothing fails to evaluate. The messages are compared by their scalars.
        let kelvin = Array("Rejected by \(matching[1])".unicodeScalars)
        let ascii = try rejection([matching[0]])
        #expect(ascii.message == nil && ascii.failures == 0)
        for expressions in [[matching[1]], isReversed ? matching.reversed() : matching] {
            let rejected = try rejection(expressions)
            #expect(rejected.message.map { Array($0.unicodeScalars) } == kelvin)
            #expect(rejected.failures == 0)
        }
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("failing", "string", adding: ["extension": (isReversed ? failing.reversed() : failing).map(constraint)])
        ]))
        responses.responses["failing"] = .init(value: .string("K"))
        _ = responses.validateResponse(for: try Self.task("failing", in: responses))
        // Text equality is canonical, so the recorded expressions are compared by their scalars.
        let recorded = responses.expressionFailures.map { Array($0.expression.unicodeScalars) }
        #expect(recorded.count == 2)
        #expect(Set(recorded) == Set(failing.map { Array($0.unicodeScalars) }))
    }

    // MARK: Placement

    /// A question beneath an attachment question occurs beneath each attachment; the form stores it beneath the first.
    @Test
    func aNestedQuestionOccursBeneathEachAttachment() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("files", "attachment", adding: ["repeats": true, "item": [Self.item("caption", "string")]]),
            Self.item("captioned", "boolean", adding: Self.when("caption", "exists", "answerBoolean", true))
        ]))
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let attachments = try ["first.txt", "second.txt"].map { name in
            let url = directory.appending(path: name)
            try Data(name.utf8).write(to: url)
            return try QuestionnaireResponses.CollectedAttachment(url: url)
        }
        responses.responses["files"] = .init(value: .attachments(attachments))
        responses.responses["caption"] = .init(value: .string("Caption"))
        let evaluation = responses.evaluateEnablement()
        let form = responses.enablementRules
        let captions = evaluation.items.indices.filter { form.items[evaluation.items[$0]].id == "caption" }
        #expect(captions.count == 2)
        #expect(captions.map { evaluation.states[$0] } == [.enabled, .enabled])
        #expect(captions.map { evaluation.storage[$0] != nil } == [true, false])
        // The condition reads the nearest preceding caption, beneath the second attachment, which has no answer.
        #expect(try !responses.shouldEnable(task: Self.task("captioned", in: responses)))
        #expect(responses.firstUndecidedItem() == nil)
    }

    // MARK: Containers

    /// An empty container of a custom kind that a view asks about is a scope: `summary` reads the stored container's
    /// `played`, also in the evaluation with the empty one, so the follow-up in the empty container that reads `summary`
    /// is enabled. The evaluation is kept for the revision.
    @Test
    func anEmptyCustomContainerDoesNotChangeWhatItemsOutsideRead() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "custom", title: "", kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [
                        .init(id: "played", title: "", kind: .boolean),
                        .init(id: "note", title: "", kind: .boolean, enabledCondition: .hasResponse(taskId: "summary"))
                    ]))),
                    .init(id: "summary", title: "", kind: .boolean, enabledCondition: .responseValueComparison(
                        taskId: "played", operator: .equal, value: .bool(true)
                    ))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["custom"] = .init(value: .string("entries"))
        let container = { (id: String) in
            responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: id))
        }
        container("a").responses["played"] = .init(value: .bool(true))
        responses.responses["summary"] = .init(value: .bool(true))
        let summary = try Self.task("summary", in: responses)
        let note = try #require(questionnaire.task(at: ["custom", "note"]))
        #expect(responses.shouldEnable(task: summary))
        let evaluations = responses.enablementCache.evaluationCount
        #expect(container("b").shouldEnable(task: note))
        #expect(container("b").shouldEnable(task: note))
        #expect(responses.enablementCache.evaluationCount - evaluations == 1)
        #expect(responses.shouldEnable(task: summary))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// The items in an empty container of a custom kind are evaluated alone, reading what the evaluation of the answers
    /// decided: the expression of `summary` outside it runs once, and a lookup the engine makes while the container is
    /// evaluated is answered by none, also for an item whose evaluation is kept.
    @Test
    func anEmptyCustomContainerReadsTheFinishedEvaluation() throws {
        final class CountingEngine: QuestionnaireExpressionEngine {
            let calls = Mutex<[String]>([])
            let lookups = Mutex<[Bool]>([])
            let summary = Mutex<GroveQuestionnaire.Questionnaire.Task?>(nil)

            func evaluateBoolean(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(
                _ expression: String,
                for task: GroveQuestionnaire.Questionnaire.Task,
                in responses: QuestionnaireResponses
            ) throws -> QuestionnaireResponses.Response.Value? {
                nil
            }

            func evaluateEnablement(
                _ expression: String,
                scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                calls.withLock { $0.append(expression) }
                if expression == "inner", let summary = summary.withLock({ $0 }) {
                    let enabled = responses.root.shouldEnable(task: summary)
                    lookups.withLock { $0.append(enabled) }
                }
                return true
            }
        }
        let engine = CountingEngine()
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "custom", title: "", kind: .custom(FollowUpKind.self, config: FollowUpConfig(followUpTasks: [
                        .init(id: "played", title: "", kind: .boolean, enabledCondition: .expression("inner"))
                    ]))),
                    .init(id: "summary", title: "", kind: .boolean, enabledCondition: .expression("outer"))
                ])
            ]
        )
        questionnaire.expressionEngine = engine
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["custom"] = .init(value: .string("entries"))
        let summary = try Self.task("summary", in: responses)
        let played = try #require(questionnaire.task(at: ["custom", "played"]))
        engine.summary.withLock { $0 = summary }
        #expect(responses.shouldEnable(task: summary))
        // The evaluation of the answers has an occurrence of `played` without a container.
        #expect(engine.calls.withLock { $0 } == ["inner", "outer"])
        let evaluations = responses.enablementCache.evaluationCount
        let empty = responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: "b"))
        #expect(empty.shouldEnable(task: played))
        #expect(empty.isEnablementSettled(for: played))
        #expect(engine.calls.withLock { $0 } == ["inner", "outer", "inner"])
        #expect(engine.lookups.withLock { $0 } == [false, false])
        #expect(responses.enablementCache.evaluationCount - evaluations == 1)
    }

    /// The container of an option that is not selected holds no occurrence, and asking about it evaluates nothing.
    @Test
    func anUnselectedOptionIsNotEvaluated() throws {
        let options = (0..<100).map { GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option(id: "o\($0)", title: "Option") }
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "pick", title: "", kind: .choice(.init(
                        options: options,
                        allowsMultipleSelection: true,
                        followUpTasks: [.init(id: "detail", title: "", kind: .boolean)]
                    )))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: ["o0"])))
        let detail = try #require(questionnaire.task(at: ["pick", "detail"]))
        let view = { (id: String) in responses.view(appending: .init().appending(taskId: "pick").appending(choiceOption: id)) }
        #expect(view("o0").shouldEnable(task: detail))
        for option in options.dropFirst() {
            #expect(!view(option.id).shouldEnable(task: detail))
            #expect(view(option.id).isEnablementSettled(for: detail))
        }
        #expect(responses.enablementCache.evaluationCount == 1)
        #expect(responses.enablementCache.observed.isEmpty)
    }

    // MARK: Pages

    /// A page keeps its own condition: its tasks state none of it, and the export states it on the page's group.
    @Test
    func aPageKeepsItsCondition() throws {
        let gate = GroveQuestionnaire.Questionnaire.Condition.responseValueComparison(taskId: "gate", operator: .equal, value: .bool(true))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "pages",
                url: URL(string: "https://example.org/Questionnaire/pages"),
                version: "1.0.0",
                language: "en-US",
                title: "",
                explainer: ""
            ),
            sections: [
                .init(id: "first", tasks: [.init(id: "gate", title: "Gate", kind: .boolean)]),
                .init(id: "second", enabledCondition: gate, tasks: [.init(id: "inside", title: "Inside", kind: .boolean)])
            ]
        )
        let page = try #require(questionnaire.sections.last)
        #expect(page.fhirGroupId == "second")
        #expect(page.tasks.first?.enabledCondition == GroveQuestionnaire.Questionnaire.Condition.none)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let inside = try Self.task("inside", in: responses)
        #expect(!responses.shouldEnable(task: inside))
        responses.responses["gate"] = .init(value: .bool(true))
        #expect(responses.shouldEnable(task: inside))
        let exported = try ModelsR4.Questionnaire(questionnaire)
        let group = try #require(exported.item?.last)
        #expect(group.linkId.value?.string == "second")
        #expect(group.type.value == .group)
        #expect(group.enableWhen?.first?.question.value?.string == "gate")
        #expect(group.item?.first?.enableWhen == nil)
        let imported = try GroveQuestionnaire.Questionnaire(exported, clock: questionnaireResponseTestClock)
        #expect(imported.sections.last?.enabledCondition == gate)
        #expect(imported.sections.last?.tasks.first?.enabledCondition == GroveQuestionnaire.Questionnaire.Condition.none)
    }
}
