//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
import Testing


/// An engine whose `enableWhenExpression` results `result` gives for each text; `nil` stands for a failure.
private final class ScriptedEngine: QuestionnaireExpressionEngine {
    struct Refused: Error {}

    let result: @Sendable (String) -> Bool?? // swiftlint:disable:this discouraged_optional_boolean

    init(_ result: @escaping @Sendable (String) -> Bool??) { // swiftlint:disable:this discouraged_optional_boolean
        self.result = result
    }

    func evaluateBoolean(
        _ expression: String,
        scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
        in responses: QuestionnaireResponses
    ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
        throw Refused()
    }

    func evaluateValue(
        _ expression: String,
        for task: GroveQuestionnaire.Questionnaire.Task,
        in responses: QuestionnaireResponses
    ) throws -> QuestionnaireResponses.Response.Value? {
        throw Refused()
    }

    func evaluateEnablement(
        _ expression: String,
        scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
        in responses: QuestionnaireResponses
    ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        guard let result = result(expression) else {
            throw Refused()
        }
        return result
    }
}


/// The work of the form's translation of its answers and rules: what the response holds is paid for before it is read, the
/// options of a choice are compiled once, and deep structures are added without recursion.
@Suite(.timeLimit(.minutes(2)))
struct FormEnablementWorkTests {
    private typealias Task = GroveQuestionnaire.Questionnaire.Task
    private typealias Condition = GroveQuestionnaire.Questionnaire.Condition

    private struct Config: QuestionKindConfig {
        let followUpTasks: [Task]
    }

    private struct ContainersKind: QuestionKindDefinition {
        static func validate(response: QuestionnaireResponses.Response, for config: Config) -> QuestionnaireResponses.ResponseValidationResult {
            .ok
        }
    }

    /// A custom config that counts how often its follow-up tasks are asked for.
    private struct CountingConfig: QuestionKindConfig {
        nonisolated(unsafe) static var calls = 0

        var followUpTasks: [Task] {
            Self.calls += 1
            return [.init(id: "played", title: "", kind: .boolean)]
        }
    }

    private struct CountingKind: QuestionKindDefinition {
        static func validate(response: QuestionnaireResponses.Response, for config: CountingConfig) -> QuestionnaireResponses.ResponseValidationResult {
            .ok
        }
    }

    /// What a custom config does with the responses each time it is asked for its follow-up tasks, one for each test.
    private final class FollowUpCallback: Hashable, @unchecked Sendable {
        weak var target: QuestionnaireResponses?
        var action: ((QuestionnaireResponses) -> Void)?
        var calls = 0

        static func == (lhs: FollowUpCallback, rhs: FollowUpCallback) -> Bool {
            lhs === rhs
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(self))
        }
    }

    /// A custom config with a fixed follow-up task, whose callback runs each time it is asked for it.
    private struct CallbackConfig: QuestionKindConfig {
        let callback: FollowUpCallback

        var followUpTasks: [Task] {
            callback.calls += 1
            // A bound on the calls, so that a callback that starts the same work again fails instead of not ending.
            if let target = callback.target, callback.calls < 100 {
                callback.action?(target)
            }
            return [.init(id: "played", title: "", kind: .boolean)]
        }
    }

    private struct CallbackKind: QuestionKindDefinition {
        static func validate(response: QuestionnaireResponses.Response, for config: CallbackConfig) -> QuestionnaireResponses.ResponseValidationResult {
            .ok
        }
    }

    private static func questionnaire(_ tasks: [Task]) -> GroveQuestionnaire.Questionnaire {
        GroveQuestionnaire.Questionnaire(metadata: .init(id: "", url: nil, title: "", explainer: ""), sections: [.init(id: "section", tasks: tasks)])
    }

    private static func options(_ count: Int) -> [Task.Kind.ChoiceConfig.Option] {
        (0..<count).map { .init(id: "o\($0)", title: "Option", answerValue: .integer($0 + 1)) }
    }

    /// The responses that select the last of `count` options of a choice with a follow-up task.
    private static func sparseSelection(of count: Int) -> QuestionnaireResponses {
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "pick", title: "", kind: .choice(.init(
                options: Self.options(count),
                allowsMultipleSelection: true,
                followUpTasks: [.init(id: "detail", title: "", kind: .boolean)]
            ))),
            .init(id: "picked", title: "", kind: .boolean, enabledCondition: .responseValueComparison(
                taskId: "pick", operator: .equal, value: .SCMCOption(id: "o\(count - 1)")
            ))
        ]))
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: ["o\(count - 1)"])))
        return responses
    }

    /// The responses of a questionnaire with a custom kind whose follow-up tasks run `callback`, a disabled answered
    /// question `B`, and an expression, which makes the removal go one answer at a time.
    private static func callbackResponses(_ callback: FollowUpCallback) -> QuestionnaireResponses {
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "custom", title: "", kind: .custom(CallbackKind.self, config: CallbackConfig(callback: callback))),
            .init(id: "gate", title: "", kind: .boolean),
            .init(id: "B", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
            .init(id: "note", title: "", kind: .freeText(.init())),
            .init(id: "X", title: "", kind: .boolean, enabledCondition: .expression("true"))
        ]))
        var response = QuestionnaireResponses.Response(value: .string("entries"))
        var container = QuestionnaireResponses.Responses()
        container["played"] = .init(value: .bool(true))
        response.nestedResponses[.choiceOption("c")] = container
        responses.responses["custom"] = response
        responses.responses["B"] = .init(value: .string("B"))
        responses.responses["note"] = .init(value: .string("Old"))
        return responses
    }

    /// The responses of a custom kind that stores `count` containers.
    private static func containers(_ count: Int) -> QuestionnaireResponses {
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "custom", title: "", kind: .custom(ContainersKind.self, config: Config(followUpTasks: [
                .init(id: "played", title: "", kind: .boolean)
            ])))
        ]))
        var response = QuestionnaireResponses.Response(value: .string("entries"))
        var container = QuestionnaireResponses.Responses()
        container["played"] = .init(value: .bool(true))
        for index in 0..<count {
            response.nestedResponses[.choiceOption("c\(index)")] = container
        }
        responses.responses["custom"] = response
        return responses
    }

    /// Whether a task has follow-up tasks is compiled once: evaluating the answers again asks a custom config for none.
    @Test
    func anEvaluationAsksNoConfigForItsFollowUpTasks() {
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "custom", title: "", kind: .custom(CountingKind.self, config: CountingConfig()))
        ]))
        var response = QuestionnaireResponses.Response(value: .string("entries"))
        var container = QuestionnaireResponses.Responses()
        container["played"] = .init(value: .bool(true))
        response.nestedResponses[.choiceOption("c")] = container
        responses.responses["custom"] = response
        _ = responses.evaluateEnablement()
        let calls = CountingConfig.calls
        _ = responses.evaluateEnablement()
        _ = responses.evaluateEnablement()
        #expect(CountingConfig.calls == calls)
    }

    /// A custom config is asked for its follow-up tasks once, when the questionnaire is checked: compiling the rules,
    /// evaluating, removing answers and looking up an undecided item read what it gave then, so a callback that would
    /// change the answers, remove answers or look up the enablement never runs.
    @Test
    func aFollowUpListIsNotAskedForAfterTheCheck() {
        let callback = FollowUpCallback()
        let responses = Self.callbackResponses(callback)
        #expect(callback.calls == 1)
        var actions = 0
        callback.target = responses
        callback.action = { target in
            actions += 1
            target.responses["note"] = .init(value: .string("New"))
            _ = target.purgeResponsesToDisabledTasks()
            _ = target.firstUndecidedItem()
        }
        // `X`'s expression has no engine, so it is the undecided item.
        #expect(responses.firstUndecidedItem()?.id == "X")
        #expect(responses.purgeResponsesToDisabledTasks())
        _ = responses.evaluateEnablement()
        #expect(actions == 0)
        #expect(callback.calls == 1)
        #expect(responses.responses["note"].value == .string("Old"))
        #expect(responses.responses["B"].value == .none)
        #expect(responses.responses["custom"].nestedResponses[.choiceOption("c")]?["played"].value == .bool(true))
    }

    /// A removal asked for while one runs, by a calculation recalculated when an answer is removed, does nothing.
    @Test
    func aRemovalDuringTheRemovalDoesNothing() {
        final class RemovingEngine: QuestionnaireExpressionEngine, @unchecked Sendable {
            var nested: [Bool] = []
            var isArmed = false

            func evaluateBoolean(
                _ expression: String,
                scope: Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(_ expression: String, for task: Task, in responses: QuestionnaireResponses) throws -> QuestionnaireResponses.Response.Value? {
                if isArmed, nested.count < 100 {
                    nested.append(responses.root.purgeResponsesToDisabledTasks())
                }
                return .bool(true)
            }

            func evaluateEnablement(
                _ expression: String,
                scope: Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        let engine = RemovingEngine()
        var questionnaire = Self.questionnaire([
            .init(id: "gate", title: "", kind: .boolean),
            .init(id: "B", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
            .init(id: "total", title: "", kind: .boolean, calculatedExpression: "true")
        ])
        questionnaire.expressionEngine = engine
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["B"] = .init(value: .string("B"))
        engine.isArmed = true
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(!engine.nested.isEmpty)
        #expect(engine.nested.allSatisfy { !$0 })
        #expect(responses.responses["B"].value == .none)
    }

    /// Each selected token that names no option is an answer of its own, with an occurrence of the follow-up tasks without
    /// answers, as each selected option has.
    @Test(arguments: [["gone1"], ["gone1", "gone2"], ["a", "gone1", "gone2"]])
    func eachUnreadableTokenIsAnAnswer(tokens: [String]) throws {
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "color", title: "", kind: .choice(.init(
                options: [.init(id: "a", title: "A")],
                allowsMultipleSelection: true,
                followUpTasks: [
                    .init(id: "detail", title: "", kind: .boolean),
                    .init(id: "echo", title: "", kind: .boolean, enabledCondition: .responseValueComparison(
                        taskId: "detail", operator: .equal, value: .bool(true)
                    ))
                ]
            )))
        ]))
        responses.responses["color"] = .init(value: .choice(.init(selectedOptions: Set(tokens))))
        let isASelected = tokens.contains("a")
        let container = QuestionnaireResponses.ResponsesPath().appending(taskId: "color").appending(choiceOption: "a")
        if isASelected {
            responses.view(appending: container).responses["detail"] = .init(value: .bool(true))
        }
        let evaluation = responses.evaluateEnablement()
        #expect(!evaluation.isBeyondLimit)
        // The question, and one follow-up occurrence pair for each token; only the option's has stored answers, which come
        // first, in the order of the options. Only there is `detail` answered, so only there is `echo` enabled.
        let unreadable = tokens.count - (isASelected ? 1 : 0)
        let pairs = (isASelected ? [[EnablementEvaluation.State.enabled, .enabled]] : [])
            + Array(repeating: [EnablementEvaluation.State.enabled, .disabled], count: unreadable)
        #expect(evaluation.states == [.enabled] + pairs.flatMap(\.self))
        let details = evaluation.items.indices.filter { responses.enablementRules.items[evaluation.items[$0]].id == "detail" }
        #expect(details.count == tokens.count)
        #expect(details.map { evaluation.storage[$0] } == (isASelected ? [container] : []) + Array(repeating: nil, count: unreadable))
        let detail = try #require(responses.questionnaire.task(at: ["color", "detail"]))
        if isASelected {
            #expect(evaluation.lookup[.init(path: container, taskId: "detail")] == details.first)
            #expect(responses.view(appending: container).shouldEnable(task: detail))
        } else {
            #expect(!evaluation.lookup.keys.contains { $0.taskId == "detail" })
        }
    }

    /// A required follow-up question of a hidden question, or of a question in a hidden section, is hidden too, so it is
    /// never missing.
    @Test(arguments: [false, true])
    func aFollowUpOfAHiddenQuestionIsNeverMissing(isSectionHidden: Bool) throws {
        let kind = Task.Kind.choice(.init(
            options: [.init(id: "yes", title: "Yes")],
            allowsMultipleSelection: false,
            followUpTasks: [.init(id: "F", title: "", kind: .boolean)]
        ))
        let choice = Task(id: "P", title: "", kind: kind, isHidden: !isSectionHidden)
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "hidden", tasks: [choice], isHidden: isSectionHidden),
                .init(id: "visible", tasks: [.init(id: "X", title: "", kind: .boolean, enabledCondition: .isMissingResponse(taskId: "F"))])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["P"] = .init(value: .choice(.init(selectedOptions: ["yes"])))
        let evaluation = responses.evaluateEnablement()
        let target = try #require(evaluation.lookup[.init(path: .init(), taskId: "X")])
        let followUp = try #require(evaluation.lookup[.init(path: .init().appending(taskId: "P").appending(choiceOption: "yes"), taskId: "F")])
        #expect(evaluation.states[followUp] == .enabled)
        #expect(evaluation.states[target] == .disabled)
    }

    /// A choice with a great many options and one selected reads only that one: the evaluation takes as many steps as with
    /// a hundred times fewer options.
    @Test
    func aSparseSelectionReadsOnlyTheSelectedOptions() {
        let few = Self.sparseSelection(of: 2_000).evaluateEnablement()
        let many = Self.sparseSelection(of: 200_000).evaluateEnablement()
        #expect(!many.isBeyondLimit)
        #expect(many.states == [.enabled, .enabled, .enabled])
        #expect(many.spentSteps == few.spentSteps)
    }

    /// The containers a custom kind stores are paid for before they are read and put in order, so too many of them end the
    /// evaluation at once: twice as many containers take no further step.
    @Test
    func theContainersOfACustomKindArePaidForBeforeTheyAreRead() {
        let evaluation = Self.containers(100_000).evaluateEnablement()
        let twice = Self.containers(200_000).evaluateEnablement()
        #expect(evaluation.isBeyondLimit)
        #expect(twice.isBeyondLimit)
        #expect(evaluation.spentSteps < 100)
        #expect(twice.spentSteps == evaluation.spentSteps)
    }

    /// A quantity answer finds its unit option by its code, also among a great many: the last of them gives the system the
    /// condition states, and finding it costs as many steps among a hundred times more options.
    @Test
    func aQuantityFindsItsUnitAmongManyOptions() {
        let system = URL(string: "http://unitsofmeasure.org")
        func evaluation(options: Int) -> FormEnablement {
            let units = (0..<options).map { index in
                let isLast = index == options - 1
                return Task.Kind.NumericTaskConfig.UnitOption(display: "Unit", system: isLast ? system : nil, code: isLast ? "target" : "u\(index)")
            }
            let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
                .init(id: "amount", title: "", kind: .numeric(.init(inputMode: .numberPad(.decimal), valueKind: .quantity, unitOptions: units))),
                .init(id: "target", title: "", kind: .boolean, enabledCondition: .responseValueComparison(
                    taskId: "amount", operator: .equal, value: .quantity(value: 2, system: system, code: "target")
                ))
            ]))
            responses.responses["amount"] = .init(value: .quantity(2, unitCode: "target"))
            return responses.evaluateEnablement()
        }
        let few = evaluation(options: 1_000)
        let many = evaluation(options: 100_000)
        #expect(few.states == [.enabled, .enabled])
        #expect(many.states == [.enabled, .enabled])
        #expect(many.spentSteps == few.spentSteps)
    }

    /// The measurement that keeps the removal in one change: removing the answers of 1,000 questions that a gate disables
    /// one at a time, as a form with a calculation does, takes an evaluation for each and one after the last, which together
    /// cost more than the step cap of one evaluation; without a calculation the answers go in one change, after one
    /// evaluation.
    @Test(arguments: [false, true])
    func removingManyAnswersOneAtATimeExceedsTheCap(hasCalculation: Bool) {
        final class ConstantCalculation: QuestionnaireExpressionEngine, @unchecked Sendable {
            /// How often the calculated value was asked for.
            var calculations = 0

            func evaluateBoolean(
                _ expression: String,
                scope: Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(_ expression: String, for task: Task, in responses: QuestionnaireResponses) throws -> QuestionnaireResponses.Response.Value? {
                calculations += 1
                return .bool(true)
            }

            func evaluateEnablement(
                _ expression: String,
                scope: Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                nil
            }
        }
        let count = 1_000
        var tasks: [Task] = [.init(id: "gate", title: "", kind: .boolean)]
        tasks += (0..<count).map { Task(id: "q\($0)", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")) }
        if hasCalculation {
            tasks.append(.init(id: "total", title: "", kind: .boolean, calculatedExpression: "true"))
        }
        var questionnaire = Self.questionnaire(tasks)
        let engine = ConstantCalculation()
        questionnaire.expressionEngine = engine
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        for index in 0..<count {
            responses.responses["q\(index)"] = .init(value: .string("Answer"))
        }
        #expect(responses.responses["total"].value == (hasCalculation ? .bool(true) : .none))
        let before = responses.enablementCache.evaluationCount
        let calculationsBefore = engine.calculations
        #expect(responses.purgeResponsesToDisabledTasks())
        let evaluations = responses.enablementCache.evaluationCount - before
        #expect(responses.responses["total"].value == (hasCalculation ? .bool(true) : .none))
        // Each removal recalculates the answer, which is what keeps them one at a time.
        #expect((engine.calculations - calculationsBefore >= count) == hasCalculation)
        #expect((0..<count).allSatisfy { responses.responses["q\($0)"].value == .none })
        // The last evaluation reads the fewest answers, so it bounds the cost of each.
        let leastSteps = responses.evaluateEnablement().spentSteps
        if hasCalculation {
            // One evaluation finds each removal, and at most one more finds none: no container goes and the calculated
            // answer stays the same, so no visit starts again.
            #expect((count...count + 1).contains(evaluations))
            #expect(count * leastSteps > EnablementBudget.maximumSteps)
        } else {
            #expect(evaluations == 1)
        }
    }

    /// The task that stands for every item while an evaluation is made is found when the responses are made, before any
    /// evaluation, so a lookup during the first evaluation walks no sections.
    @Test
    func theFirstTaskIsFoundBeforeAnyEvaluation() {
        let empty = (0..<1_000).map { Questionnaire.Section(id: "empty\($0)", tasks: []) }
        let questionnaire = Questionnaire(
            metadata: .init(id: "first", url: nil, title: "", explainer: ""),
            sections: empty + [.init(id: "asked", tasks: [.init(id: "first", title: "First", kind: .boolean)])]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(responses.enablementCache.firstTask?.id == "first")
        #expect(responses.enablementCache.form == nil)
    }

    /// Putting the containers of a custom kind in order compares their ids, so each 64 bytes of an id is paid for.
    @Test
    func longContainerIdsArePaidFor() {
        let prefix = String(repeating: "c", count: 64_000)
        func steps(_ prefix: String) -> Int {
            let responses = Self.containers(0)
            var response = QuestionnaireResponses.Response(value: .string("entries"))
            var container = QuestionnaireResponses.Responses()
            container["played"] = .init(value: .bool(true))
            for id in ["a", "b"] {
                response.nestedResponses[.choiceOption(prefix + id)] = container
            }
            responses.responses["custom"] = response
            return responses.evaluateEnablement().spentSteps
        }
        // Each id is charged as often as the reading of two containers, three times, then once for the path of its container
        // and once for the lookup of the answer in it.
        #expect(steps(prefix) - steps("") == 2 * 1_000 * (3 + 1 + 1))
    }

    /// The digits of a stored fraction are checked when the answer is read, so each 64 bytes are paid for, also on a question
    /// no condition reads.
    @Test
    func longSecondFractionsArePaidFor() {
        func steps(_ fraction: String) -> Int {
            let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
                .init(id: "at", title: "", kind: .dateTime(.init(style: .timeOnly)))
            ]))
            responses.responses["at"] = .init(value: .date(DateComponents(hour: 12, minute: 0, second: 0), secondFraction: fraction))
            return responses.evaluateEnablement().spentSteps
        }
        #expect(steps(String(repeating: "0", count: 64_000)) - steps("0") == 1_000)
    }

    /// A selected option is hashed by its id before it is found, so each 64 bytes of the id is paid for, also without a
    /// follow-up whose path would pay for it.
    @Test
    func longSelectedOptionIdsArePaidFor() {
        func steps(_ id: String) -> Int {
            let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
                .init(id: "pick", title: "", kind: .choice(.init(options: [.init(id: id, title: "Long")], allowsMultipleSelection: false)))
            ]))
            responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: [id])))
            return responses.evaluateEnablement().spentSteps
        }
        #expect(steps(String(repeating: "o", count: 64_000)) - steps("o") == 1_000)
    }

    /// An error an expression throws is described once, after the evaluation that met it, outside its steps: a later
    /// expression of the same evaluation finds it not yet described, evaluating again describes nothing, and the outcome
    /// the evaluation reads carries no description.
    @Test
    func aThrownErrorIsDescribedOnceAfterTheEvaluation() {
        final class Descriptions: @unchecked Sendable {
            var count = 0
        }
        struct CountedError: Error, CustomStringConvertible {
            let descriptions: Descriptions
            var description: String {
                descriptions.count += 1
                return "counted"
            }
        }
        final class ThrowingEngine: QuestionnaireExpressionEngine, @unchecked Sendable {
            let descriptions = Descriptions()
            /// The descriptions made before the later expression was evaluated, each time it was.
            var countsSeenLater: [Int] = []

            func evaluateBoolean(
                _ expression: String,
                scope: Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Questionnaire.ExpressionBoolean {
                .false
            }

            func evaluateValue(_ expression: String, for task: Task, in responses: QuestionnaireResponses) throws -> QuestionnaireResponses.Response.Value? {
                nil
            }

            func evaluateEnablement(
                _ expression: String,
                scope: Questionnaire.ExpressionScope,
                in responses: QuestionnaireResponses
            ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
                guard expression == "throwing" else {
                    countsSeenLater.append(descriptions.count)
                    return true
                }
                throw CountedError(descriptions: descriptions)
            }
        }
        let engine = ThrowingEngine()
        var questionnaire = Self.questionnaire([
            .init(id: "q", title: "", kind: .boolean, enabledCondition: .expression("throwing")),
            .init(id: "later", title: "", kind: .boolean, enabledCondition: .expression("later"))
        ])
        questionnaire.expressionEngine = engine
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let first = responses.evaluateEnablement()
        #expect(first.states == [.unknown, .enabled])
        #expect(engine.countsSeenLater == [0])
        #expect(engine.descriptions.count == 1)
        _ = responses.evaluateEnablement()
        #expect(engine.countsSeenLater == [0, 1])
        #expect(engine.descriptions.count == 1)
        #expect(responses.expressionFailures.map(\.reason) == ["counted"])
    }

    /// The text of an expression is read again to record its failure, so each 64 bytes of it is paid for.
    @Test
    func longExpressionsArePaidFor() {
        func steps(_ expression: String) -> Int {
            var questionnaire = Self.questionnaire([
                .init(id: "asked", title: "", kind: .boolean, enabledCondition: .expression(expression))
            ])
            questionnaire.expressionEngine = ScriptedEngine { _ in nil }
            return QuestionnaireResponses(questionnaire: questionnaire).evaluateEnablement().spentSteps
        }
        #expect(steps(String(repeating: "e", count: 64_000)) - steps("e") == 1_000)
    }

    /// An empty container of a custom kind has limits of its own: with the evaluation of the answers a step short of the
    /// limit, the follow-up task in it is still evaluated, enabled and settled.
    @Test
    func anEmptyCustomContainerHasLimitsOfItsOwn() throws {
        func responses(_ count: Int) -> QuestionnaireResponses {
            let responses = QuestionnaireResponses(questionnaire: Self.questionnaire(
                (0..<count).map { Task(id: "t\($0)", title: "", kind: .boolean) } + [
                    .init(id: "custom", title: "", kind: .custom(ContainersKind.self, config: Config(followUpTasks: [
                        .init(id: "played", title: "", kind: .boolean)
                    ])))
                ]
            ))
            responses.responses["custom"] = .init(value: .string("entries"))
            responses.view(appending: .init().appending(taskId: "custom").appending(choiceOption: "a")).responses["played"] = .init(value: .bool(true))
            return responses
        }
        let base = responses(0).evaluateEnablement().spentSteps
        let perTask = responses(1).evaluateEnablement().spentSteps - base
        let full = responses((EnablementBudget.maximumSteps - base) / perTask)
        let evaluation = full.evaluateEnablement()
        #expect(!evaluation.isBeyondLimit)
        #expect(evaluation.spentSteps > EnablementBudget.maximumSteps - perTask)
        let played = try #require(full.questionnaire.task(at: ["custom", "played"]))
        let empty = full.view(appending: .init().appending(taskId: "custom").appending(choiceOption: "b"))
        #expect(empty.shouldEnable(task: played))
        #expect(empty.isEnablementSettled(for: played))
    }

    /// Follow-up tasks of selected options nested as deep as a questionnaire allows are read, evaluated and removed: the
    /// deepest answer is disabled and goes, with the container that held it.
    @Test
    func theDeepestSelectedFollowUpsAreEvaluatedAndRemoved() {
        let depth = GroveQuestionnaire.Questionnaire.maximumItemNesting - 1
        var task = Task(id: "c\(depth)", title: "", kind: .freeText(.init()), enabledCondition: .not(.hasResponse(taskId: "c0")))
        var response = QuestionnaireResponses.Response(value: .string("Deepest"))
        var container = QuestionnaireResponses.Responses()
        container["c\(depth)"] = response
        for index in (0..<depth).reversed() {
            task = Task(id: "c\(index)", title: "", kind: .choice(.init(
                options: [.init(id: "yes", title: "Yes")],
                allowsMultipleSelection: false,
                followUpTasks: [task]
            )))
            response = .init(value: .choice(.init(selectedOptions: ["yes"])), nestedResponses: [.choiceOption("yes"): container])
            container = .init()
            container["c\(index)"] = response
        }
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([task]))
        responses.responses = container
        let evaluation = responses.evaluateEnablement()
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(!evaluation.isBeyondLimit)
        #expect(evaluation.states.count == depth + 1)
        #expect(evaluation.states.dropLast().allSatisfy { $0 == .enabled })
        #expect(evaluation.states.last == .disabled)
        // Every enabled choice keeps its selection and the container beneath it, except the deepest container, which held
        // only the disabled answer.
        var path = QuestionnaireResponses.ResponsesPath()
        for index in 0..<depth {
            let stored = responses.responses[path.appending(taskId: "c\(index)")]
            #expect(stored.value == .choice(.init(selectedOptions: ["yes"])))
            #expect(Array(stored.nestedResponses.keys) == (index < depth - 1 ? [.choiceOption("yes")] : []))
            path = path.appending(taskId: "c\(index)").appending(choiceOption: "yes")
        }
    }

    /// Past the limit, every item is unknown and the responses cannot be submitted.
    @Test
    func beyondTheLimitEveryItemIsUnknown() throws {
        let questionnaire = Self.questionnaire([
            .init(id: "first", title: "First", kind: .boolean),
            .init(id: "pick", title: "", kind: .choice(.init(options: Self.options(100_000), allowsMultipleSelection: true)))
        ])
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["first"] = .init(value: .bool(true))
        let selection = Set(Self.options(100_000).map(\.id))
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: selection)))
        #expect(responses.evaluateEnablement().isBeyondLimit)
        for task in questionnaire.sections.flatMap(\.tasks) {
            #expect(!responses.shouldEnable(task: task))
            #expect(!responses.isEnablementSettled(for: task))
        }
        #expect(responses.firstUndecidedItem()?.id == "first")
        // Nothing is removed while the evaluation is past the limit.
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(responses.responses["first"].value == .bool(true))
        #expect(responses.responses["pick"].value.choiceValue.selectedOptions == selection)
    }

    /// A negated ordered comparison is a test of the form; beneath each of a thousand answers it reads the same answers,
    /// which it compares once.
    @Test
    func aNegatedOrderedComparisonIsMadeOncePerSource() throws {
        let options = Self.options(1_000)
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "parent", title: "", kind: .choice(.init(options: options, allowsMultipleSelection: true))),
            .init(
                id: "child",
                title: "",
                kind: .boolean,
                enabledCondition: .not(.responseValueComparison(taskId: "parent", operator: .greaterThan, value: .integer(1_000))),
                parentTaskId: "parent"
            )
        ]))
        responses.responses["parent"] = .init(value: .choice(.init(selectedOptions: Set(options.map(\.id)))))
        let evaluation = responses.evaluateEnablement()
        #expect(!evaluation.isBeyondLimit)
        #expect(evaluation.states.count == 1_001)
        #expect(evaluation.states.allSatisfy { $0 == .enabled })
    }

    /// The limit on reported condition results is the API's: a form whose second question has more nodes than it counts
    /// decides its first question.
    @Test
    func theFormCountsNoReportedConditionResults() throws {
        let references = Set((0..<100_000).map { Condition.hasResponse(taskId: "missing\($0)") })
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "first", title: "", kind: .boolean),
            .init(id: "second", title: "", kind: .boolean, enabledCondition: .any(references))
        ]))
        let evaluation = responses.evaluateEnablement()
        #expect(!evaluation.isBeyondLimit)
        #expect(evaluation.states == [.enabled, .unknown])
    }

    /// A settled expression that does not hold settles a conjunction, also beside an expression with an empty result.
    @Test
    func anEmptyExpressionLeavesOnlyItsOwnPartUnsettled() throws {
        var questionnaire = Self.questionnaire([
            .init(id: "target", title: "", kind: .boolean, enabledCondition: .all([.expression("false"), .expression("empty")]))
        ])
        questionnaire.expressionEngine = ScriptedEngine { text in text == "false" ? false : .some(nil) }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let evaluation = responses.evaluateEnablement()
        #expect(evaluation.states == [.disabled])
        #expect(evaluation.settled == [true])
    }

    /// Tasks nested beneath each other, groups within groups and follow-up tasks beneath follow-up tasks, each as deep as a
    /// questionnaire allows, are compiled and evaluated.
    @Test
    func theDeepestStructuresAreEvaluated() throws {
        let depth = GroveQuestionnaire.Questionnaire.maximumItemNesting
        var chain: [Task] = [.init(id: "n0", title: "", kind: .boolean)]
        for index in 1..<depth {
            chain.append(.init(id: "n\(index)", title: "", kind: .boolean, parentTaskId: "n\(index - 1)"))
        }
        let groups = (0..<(depth - 1)).map { Task.Group(id: "g\($0)") }
        var followUp = Task(id: "f\(depth - 1)", title: "", kind: .boolean)
        for index in (0..<(depth - 1)).reversed() {
            followUp = Task(id: "f\(index)", title: "", kind: .choice(.init(
                options: [.init(id: "yes", title: "Yes")],
                allowsMultipleSelection: false,
                followUpTasks: [followUp]
            )))
        }
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire(
            chain + [.init(id: "grouped", title: "", kind: .boolean, groupPath: groups), followUp]
        ))
        responses.responses["n0"] = .init(value: .bool(true))
        #expect(responses.enablementRules.items.count == depth + (depth - 1) + 1 + depth)
        #expect(responses.shouldEnable(task: chain[1]))
        // Beneath the unanswered second task, decided as disabled.
        let evaluation = responses.evaluateEnablement()
        let deepest = try #require(evaluation.lookup[.init(path: .init(), taskId: chain[depth - 1].id)])
        #expect(evaluation.states[deepest] == .disabled)
        // Answering the second task can still enable it.
        #expect(!responses.isEnablementSettled(for: chain[depth - 1]))
    }
}
