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

    private static func questionnaire(_ tasks: [Task]) -> GroveQuestionnaire.Questionnaire {
        GroveQuestionnaire.Questionnaire(metadata: .init(id: "", url: nil, title: "", explainer: ""), sections: [.init(id: "section", tasks: tasks)])
    }

    private static func options(_ count: Int) -> [Task.Kind.ChoiceConfig.Option] {
        (0..<count).map { .init(id: "o\($0)", title: "Option", answerValue: .integer($0 + 1)) }
    }

    /// Evaluates the answers `repetitions` times, with the rules compiled before, and returns the processor time.
    private static func evaluationTime(of responses: QuestionnaireResponses, repetitions: Int) throws -> (steps: Int, time: Swift.Duration) {
        _ = responses.enablementRules
        var steps = 0
        let time = try ExpressionPerformanceTests.processorTime {
            for _ in 0..<repetitions {
                steps += responses.evaluateEnablement().spentSteps
            }
        }
        return (steps, time)
    }

    /// A choice with a great many options and one selected reads only that one: the time stays within the budget of its
    /// steps, eight ProMotion frames for each 10,000.
    @Test
    func aSparseSelectionReadsOnlyTheSelectedOptions() throws {
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "pick", title: "", kind: .choice(.init(
                options: Self.options(200_000),
                allowsMultipleSelection: true,
                followUpTasks: [.init(id: "detail", title: "", kind: .boolean)]
            ))),
            .init(id: "picked", title: "", kind: .boolean, enabledCondition: .responseValueComparison(
                taskId: "pick", operator: .equal, value: .SCMCOption(id: "o199999")
            ))
        ]))
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: ["o199999"])))
        let evaluation = responses.evaluateEnablement()
        #expect(!evaluation.isBeyondLimit)
        #expect(evaluation.states == [.enabled, .enabled, .enabled])
        let (steps, time) = try Self.evaluationTime(of: responses, repetitions: 200)
        let budget = ExpressionPerformanceTests.frame * 8 * steps / 10_000
        #expect(time < budget, "\(steps) steps took \(time)")
    }

    /// The containers a custom kind stores are paid for before they are read and put in order, so too many of them end the
    /// evaluation at once.
    @Test
    func theContainersOfACustomKindArePaidForBeforeTheyAreRead() throws {
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "custom", title: "", kind: .custom(ContainersKind.self, config: Config(followUpTasks: [
                .init(id: "played", title: "", kind: .boolean)
            ])))
        ]))
        var response = QuestionnaireResponses.Response(value: .string("entries"))
        var container = QuestionnaireResponses.Responses()
        container["played"] = .init(value: .bool(true))
        for index in 0..<100_000 {
            response.nestedResponses[.choiceOption("c\(index)")] = container
        }
        responses.responses["custom"] = response
        #expect(responses.evaluateEnablement().isBeyondLimit)
        let time = try ExpressionPerformanceTests.processorTime {
            for _ in 0..<20 {
                _ = responses.evaluateEnablement()
            }
        }
        #expect(time < ExpressionPerformanceTests.frame * 8, "20 evaluations took \(time)")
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
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: Set(Self.options(100_000).map(\.id)))))
        #expect(responses.evaluateEnablement().isBeyondLimit)
        for task in questionnaire.sections.flatMap(\.tasks) {
            #expect(!responses.shouldEnable(task: task))
            #expect(!responses.isEnablementSettled(for: task))
        }
        #expect(responses.firstUndecidedItem()?.id == "first")
        // Nothing is removed while the evaluation is past the limit.
        responses.purgeResponsesToDisabledTasks()
        #expect(responses.responses["first"].value == .bool(true))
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
        let questionnaire = Self.questionnaire([
            .init(id: "target", title: "", kind: .boolean, enabledCondition: .all([.expression("false"), .expression("empty")]))
        ])
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let evaluation = responses.evaluateEnablement { text, _ in
            text == "false" ? .value(false) : .empty
        }
        #expect(evaluation.states == [.disabled])
        #expect(evaluation.settled == [true])
    }

    /// Tasks nested beneath each other, groups within groups and follow-up tasks beneath follow-up tasks are added without
    /// recursion, also on a thread with a small stack. Conditions are simplified recursively, as a Swift condition compares
    /// and hashes itself, and are compiled without recursion after that.
    @Test
    func deepStructuresNeedNoDeepStack() throws {
        let depth = 3_000
        var chain: [Task] = [.init(id: "n0", title: "", kind: .boolean)]
        for index in 1..<depth {
            chain.append(.init(id: "n\(index)", title: "", kind: .boolean, parentTaskId: "n\(index - 1)"))
        }
        let groups = (0..<depth).map { Task.Group(id: "g\($0)") }
        // Other code walks follow-up tasks recursively, so they nest less deeply here.
        let followUpDepth = 200
        var followUp = Task(id: "f\(followUpDepth)", title: "", kind: .boolean)
        for index in (0..<followUpDepth).reversed() {
            followUp = Task(id: "f\(index)", title: "", kind: .choice(.init(
                options: [.init(id: "yes", title: "Yes")],
                allowsMultipleSelection: false,
                followUpTasks: [followUp]
            )))
        }
        let questionnaire = Self.questionnaire(chain + [.init(id: "grouped", title: "", kind: .boolean, groupPath: groups), followUp])
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["n0"] = .init(value: .bool(true))
        nonisolated(unsafe) let evaluated = responses
        let (rules, asked, deepest) = try onThread(withStack: 256) {
            (evaluated.enablementRules.items.count, evaluated.shouldEnable(task: chain[1]), evaluated.shouldEnable(task: chain[depth - 1]))
        }
        #expect(rules == depth + depth + 1 + followUpDepth + 1)
        #expect(asked)
        // Beneath the unanswered second task.
        #expect(!deepest)
    }
}
