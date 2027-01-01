//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// The answers of a form, read in document order for the placement of its items.
///
/// A form holds one instance of each item. A question has a slot for each answer, or one without any; the follow-up tasks of
/// a selected option are stored in its container, and the tasks nested beneath a question are stored next to it, beneath
/// its first answer. A custom kind has a slot for each container it stores.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FormAnswers: EnablementAnswers {
    struct Container {
        /// Where the follow-up tasks of the slot's option are stored.
        var followUps: QuestionnaireResponses.ResponsesPath?
        /// Where the other items are stored.
        var flat: QuestionnaireResponses.ResponsesPath?
        /// Where the expressions of the items without storage are evaluated.
        var scope: QuestionnaireResponses.ResponsesPath
    }

    struct Key: Hashable {
        let path: QuestionnaireResponses.ResponsesPath
        let taskId: Questionnaire.Task.ID
    }

    private let responses: QuestionnaireResponses.Responses
    private let form: FormEnablementRules
    /// A container of a custom kind that holds nothing yet, which a view asks about.
    private let observed: QuestionnaireResponses.ResponsesPath?
    /// Where each occurrence is stored, if it is.
    private(set) var storage: [QuestionnaireResponses.ResponsesPath?] = []
    /// Where the expressions of each occurrence are evaluated.
    private(set) var scopes: [QuestionnaireResponses.ResponsesPath] = []
    /// The occurrence of each stored task.
    private(set) var lookup: [Key: Int] = [:]

    init(_ responses: QuestionnaireResponses.Responses, form: FormEnablementRules, observing observed: QuestionnaireResponses.ResponsesPath?) {
        self.responses = responses
        self.form = form
        self.observed = observed
    }

    func open(_ container: Container, for items: [Int], budget: inout EnablementBudget) -> Container {
        container
    }

    func instanceCount(of item: Int, in level: Container) -> Int {
        1
    }

    mutating func instance(
        _ position: Int,
        of item: Int,
        in level: Container,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementInstance<Container> {
        let path = form.isFollowUp[item] ? level.followUps : level.flat
        storage.append(path)
        scopes.append(path ?? level.scope)
        guard case .task(let task) = form.items[item] else {
            return EnablementInstance(values: [], isAnswered: true, slots: [.init(answerIndex: nil, container: level)])
        }
        guard let path else {
            let empty = Container(followUps: nil, flat: nil, scope: level.scope)
            return EnablementInstance(values: [], isAnswered: false, slots: [.init(answerIndex: nil, container: empty)])
        }
        lookup[Key(path: path, taskId: task.id)] = storage.count - 1
        let response = responses[path][task.id]
        let values = EnablementValue.answers(of: response.value, for: task)
        // Each answer read is a step.
        try budget.spend(steps: values.count)
        let isAnswered = if case .instructional = task.kind.variant { true } else { response.value != .none }
        let options = task.kind.followUpTasks.isEmpty ? [] : followUpContainers(of: task, response: response, at: path)
        let slotCount = if case .custom = task.kind.variant { max(options.count, 1) } else { max(values.count, 1) }
        let slots = (0..<slotCount).map { index in
            let followUps = index < options.count
                ? path.appending(taskId: task.id).appending(choiceOption: options[index])
                : nil
            return EnablementInstance<Container>.Slot(
                answerIndex: index < values.count ? index : nil,
                container: Container(followUps: followUps, flat: index == 0 ? path : nil, scope: followUps ?? path)
            )
        }
        return EnablementInstance(values: values, isAnswered: isAnswered, slots: slots)
    }

    func close(_ item: Int, in level: Container, budget: inout EnablementBudget) {}

    /// The follow-up containers of the task, in the order of its answers: a choice has one for each selected option, in
    /// the order of the options, and one for its free text, which holds nothing. A custom kind has the containers it
    /// stores, by their ids, and the one a view asks about.
    private func followUpContainers(
        of task: Questionnaire.Task,
        response: QuestionnaireResponses.Response,
        at path: QuestionnaireResponses.ResponsesPath
    ) -> [Questionnaire.Task.Kind.ChoiceConfig.Option.ID] {
        switch task.kind.variant {
        case .choice(let config):
            let choice = response.value.choiceValue
            return config.options.map(\.id).filter { choice.selectedOptions.contains($0) }
                + (choice.freeTextOtherResponse == nil ? [] : [QuestionnaireResponses.freeTextContainerId])
        case .custom:
            var ids = response.nestedResponses.keys.map { identifier in
                switch identifier {
                case .choiceOption(let optionId): optionId
                }
            }
            if let observed, observed.count == path.count + 2, observed.starts(with: path),
               observed[path.count] == .task(task.id), case .choiceOption(let id) = observed[path.count + 1], !ids.contains(id) {
                ids.append(id)
            }
            return ids.sorted()
        case .instructional, .boolean, .freeText, .dateTime, .numeric, .fileAttachment:
            return []
        }
    }
}


/// The tests of a form other than expressions, for one placement of its answers.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct Tests {
    let form: FormEnablementRules
    let placement: EnablementPlacement
    let storage: [QuestionnaireResponses.ResponsesPath?]
    let responses: QuestionnaireResponses.Responses

    func outcome(
        of test: FormEnablementRules.Test,
        _ request: EnablementTest,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementOutcome {
        let source = request.readsAnswers ? request.source : nil
        switch test {
        case let .kindComparison(operation, value):
            try budget.spend()
            // The kind compares the answer of an enabled question; no answer equals the value.
            guard let source, let path = storage[source], case .task(let task) = form.items[placement.occurrences[source].item],
                  case let .custom(questionKind, config) = task.kind.variant else {
                return .init(operation == .notEqual)
            }
            let response = responses[path][task.id].value
            return .init(questionKind.evaluateResponseValueComparison(for: config, response: response, operator: operation, value: value))
        case let .comparison(operation, expected):
            let values = source.map { placement.occurrences[$0].values } ?? []
            return try EnablementValue.test(operation, expected: expected, answers: values) { answer throws(EnablementLimit) in
                try budget.spend(steps: 1 + min(answer.textLength, expected.textLength) / 64)
            }
        case .missingResponse:
            return source.map { placement.occurrences[$0].isAnswered } == false ? .met : .notMet
        case .expression:
            return .unknown
        }
    }
}


/// What enableWhen evaluation derives from the questionnaire and the answers, kept on the root.
@available(iOS 18, macOS 15, watchOS 11, *)
struct EnablementCache {
    /// The rules, which the questionnaire alone decides.
    var form: FormEnablementRules?
    /// The evaluations for `revision`: of the answers, and of the containers of a custom kind that hold nothing yet.
    var evaluation: FormEnablement?
    var observed: [QuestionnaireResponses.ResponsesPath: FormEnablement] = [:]
    var revision: QuestionnaireResponses.Revision?
    var isEvaluating = false
    /// How many evaluations of the answers have been made.
    var evaluationCount = 0
}


/// Which occurrences of the items of a form are enabled, for one revision of its answers.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FormEnablement {
    /// The item of each occurrence, in document order.
    let items: [Int]
    let states: [EnablementEvaluation.State]
    /// Whether the enablement of each occurrence can no longer change with answers not yet given.
    let settled: [Bool]
    let storage: [QuestionnaireResponses.ResponsesPath?]
    let lookup: [FormAnswers.Key: Int]
    /// Whether the evaluation exceeded a limit, which leaves every enablement unknown.
    let isBeyondLimit: Bool

    /// The first occurrence whose enablement is unknown, in document order.
    var firstUnknown: Int? {
        isBeyondLimit ? nil : states.firstIndex(of: .unknown)
    }

    /// Evaluates the answers once.
    ///
    /// - parameters:
    ///   - observed: A container of a custom kind that holds nothing yet, which becomes an occurrence.
    ///   - expression: The result of an expression stated by the item with the id, evaluated in the container at the path.
    init(
        form: FormEnablementRules,
        responses: QuestionnaireResponses.Responses,
        observing observed: QuestionnaireResponses.ResponsesPath? = nil,
        expression: (String, String, QuestionnaireResponses.ResponsesPath) -> EnablementExpressionResult
    ) {
        var budget = EnablementBudget()
        var answers = FormAnswers(responses, form: form, observing: observed)
        do {
            let placement = try EnablementPlacement(
                rules: form.rules,
                answers: &answers,
                root: .init(followUps: nil, flat: .init(), scope: .init()),
                budget: &budget
            )
            var emptyExpressions: Set<Int> = []
            let scopes = answers.scopes
            let tests = Tests(form: form, placement: placement, storage: answers.storage, responses: responses)
            let evaluation = try EnablementEvaluation(
                rules: form.rules,
                placement: placement,
                reportsConditions: true,
                budget: &budget,
                expression: { _, _ in .unavailable }
            ) { request, budget throws(EnablementLimit) in
                let (test, isNegated) = form.tests[request.key]
                let outcome: EnablementOutcome
                if case .expression(let text) = test {
                    try budget.spend()
                    let result = expression(text, form.items[placement.occurrences[request.occurrence].item].id, scopes[request.occurrence])
                    if case .empty = result {
                        emptyExpressions.insert(request.occurrence)
                    }
                    outcome = result.outcome
                } else {
                    outcome = try tests.outcome(of: test, request, budget: &budget)
                }
                return isNegated ? !outcome : outcome
            }
            items = placement.occurrences.map(\.item)
            states = evaluation.reasons.map(\.state)
            settled = Self.settledness(of: evaluation, placement: placement, rules: form.rules, emptyExpressions: emptyExpressions)
            storage = answers.storage
            lookup = answers.lookup
            isBeyondLimit = false
        } catch {
            items = []
            states = []
            settled = []
            storage = []
            lookup = [:]
            isBeyondLimit = true
        }
    }

    /// Whether the enablement of each occurrence can still change with answers not yet given, in one pass over the results
    /// in the order they were decided.
    ///
    /// An answer of an enabled question settles what a condition reads of it, and so does a question being ruled out for
    /// good. An unanswered enabled question is unsettled, and so is an expression with an empty result. One settled part
    /// that does not hold settles an occurrence; otherwise every part has to be settled.
    private static func settledness(
        of evaluation: EnablementEvaluation,
        placement: EnablementPlacement,
        rules: EnablementRules,
        emptyExpressions: Set<Int>
    ) -> [Bool] {
        var settled = Array(repeating: false, count: placement.occurrences.count)
        func isSourceSettled(_ source: Int) -> Bool {
            evaluation.reasons[source].state == .enabled ? placement.occurrences[source].isAnswered : settled[source]
        }
        /// An enclosing question that is enabled and unanswered can still be answered.
        func enclosingPart(of occurrence: Int, parent: Int) -> (outcome: EnablementOutcome, isSettled: Bool) {
            let state = evaluation.reasons[parent].state
            if rules.items[placement.occurrences[parent].item].kind != .group, rules.items[placement.occurrences[occurrence].item].kind != .display,
               !placement.occurrences[parent].isAnswered {
                return (.notMet, state != .enabled && settled[parent])
            }
            return (state == .enabled ? .met : state == .disabled ? .notMet : .unknown, settled[parent])
        }
        for occurrence in evaluation.order {
            let item = rules.items[placement.occurrences[occurrence].item]
            var parts: [(outcome: EnablementOutcome, isSettled: Bool)] = []
            if let parent = placement.occurrences[occurrence].parent {
                parts.append(enclosingPart(of: occurrence, parent: parent))
            }
            let results = evaluation.conditions[occurrence]
            var nodes: [Bool] = []
            for (node, result) in zip(item.nodes, results) {
                let decided = nodes
                func decides(_ operands: [Int], by decisive: EnablementOutcome) -> Bool {
                    operands.contains { decided[$0] && results[$0].outcome == decisive } || operands.allSatisfy { decided[$0] }
                }
                let isSettled = switch node {
                case .unknown, .expression: true
                case .comparison, .test(.some, _): result.source.map(isSourceSettled) ?? true
                case .test(nil, _): !emptyExpressions.contains(occurrence)
                case .all(let operands): decides(operands, by: .notMet)
                case .any(let operands): decides(operands, by: .met)
                }
                nodes.append(isSettled)
            }
            if let last = results.last {
                parts.append((last.outcome, nodes.last ?? true))
            }
            settled[occurrence] = parts.contains { $0.isSettled && $0.outcome == .notMet } || parts.allSatisfy(\.isSettled)
        }
        return settled
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionKindDefinition {
    fileprivate static func evaluateResponseValueComparison(
        for config: any QuestionKindConfig,
        response: QuestionnaireResponses.Response.Value,
        operator: Questionnaire.Condition.ComparisonOperator,
        value: Questionnaire.Condition.Value
    ) -> Bool {
        guard let config = config as? Config else {
            return false
        }
        return self.evaluateResponseValueComparison(for: config, response: response, operator: `operator`, value: value)
    }
}
