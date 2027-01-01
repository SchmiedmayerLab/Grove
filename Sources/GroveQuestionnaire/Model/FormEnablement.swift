//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// The tests of a form for one placement of its answers. A test other than an expression depends only on the answers of
/// its source, so many occurrences share its outcome.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct Tests {
    /// A test with the source whose answers it reads, if it reads any.
    struct Key: Hashable {
        let key: Int
        let source: Int?
    }

    /// An expression of an occurrence.
    struct ExpressionKey: Hashable {
        let occurrence: Int
        let key: Int
    }

    let form: FormEnablementRules
    let placement: EnablementPlacement
    let scopes: [QuestionnaireResponses.ResponsesPath]
    /// The response of each stored occurrence of a custom kind.
    let customResponses: [Int: QuestionnaireResponses.Response.Value]
    let expression: (String, String, QuestionnaireResponses.ResponsesPath) -> EnablementExpressionResult
    /// The expressions with an empty result.
    private(set) var emptyExpressions: Set<ExpressionKey> = []
    private var outcomes: [Key: EnablementOutcome] = [:]

    init(
        form: FormEnablementRules,
        placement: EnablementPlacement,
        answers: FormAnswers,
        expression: @escaping (String, String, QuestionnaireResponses.ResponsesPath) -> EnablementExpressionResult
    ) {
        self.form = form
        self.placement = placement
        self.scopes = answers.scopes
        self.customResponses = answers.customResponses
        self.expression = expression
    }

    /// The outcome of the test, negated if it is; reading a kept outcome is a step, and so is an expression.
    mutating func outcome(of request: EnablementTest, budget: inout EnablementBudget) throws(EnablementLimit) -> EnablementOutcome {
        let (test, isNegated) = form.tests[request.key]
        try budget.spend()
        let outcome: EnablementOutcome
        if case .expression(let text) = test {
            let itemId = form.items[placement.occurrences[request.occurrence].item].id
            // The text and the item's id are read again to record a failure, each 64 bytes a step.
            try budget.spend(steps: (text.utf8.count + itemId.utf8.count) / 64)
            let result = expression(text, itemId, scopes[request.occurrence])
            if case .empty = result {
                emptyExpressions.insert(ExpressionKey(occurrence: request.occurrence, key: request.key))
            }
            outcome = result.outcome
        } else {
            let source = request.readsAnswers ? request.source : nil
            let key = Key(key: request.key, source: source)
            if let known = outcomes[key] {
                outcome = known
            } else {
                outcome = try self.outcome(of: test, source: source, budget: &budget)
                outcomes[key] = outcome
            }
        }
        return isNegated ? !outcome : outcome
    }

    private func outcome(
        of test: FormEnablementRules.Test,
        source: Int?,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementOutcome {
        switch test {
        case let .kindComparison(operation, value):
            try budget.spend()
            // The kind compares the answer of an enabled question; no answer equals the value.
            guard let source, let response = customResponses[source], case .task(let task) = form.items[placement.occurrences[source].item],
                  case let .custom(questionKind, config) = task.kind.variant else {
                return .init(operation == .notEqual)
            }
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
    /// Whether an evaluation, or the compilation of the rules, is being made; a lookup meanwhile is answered by none.
    var isEvaluating = false
    /// Whether the rules are being compiled, which can ask a custom kind for its follow-up tasks.
    var isCompiling = false
    /// Whether the answers of disabled questions are being removed; a removal asked for meanwhile does nothing.
    var isRemoving = false
    /// The id and title of the questionnaire's first task, found once, which stands for every item while an evaluation is
    /// being made; `.some(nil)` for a questionnaire without a task.
    var firstTask: (id: String, title: Questionnaire.LocalizedText)??
    /// How many evaluations of the answers have been made.
    var evaluationCount = 0
}


/// Which occurrences of the items of a form are enabled, for one revision of its answers.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FormEnablement {
    private struct Kept {
        let placement: EnablementPlacement
        let evaluation: EnablementEvaluation
        let answers: FormAnswers
    }

    /// The item of each occurrence, in document order.
    let items: [Int]
    let states: [EnablementEvaluation.State]
    /// Whether the enablement of each occurrence can no longer change with answers not yet given.
    let settled: [Bool]
    let storage: [QuestionnaireResponses.ResponsesPath?]
    let lookup: [FormAnswers.Key: Int]
    /// Whether the evaluation exceeded a limit, which leaves every enablement unknown.
    let isBeyondLimit: Bool
    /// The steps the evaluation spent.
    let spentSteps: Int
    /// What an evaluation of the answers keeps to evaluate a container of a custom kind that holds nothing yet.
    private let kept: Kept?

    /// The first occurrence whose enablement is unknown, in document order.
    var firstUnknown: Int? {
        isBeyondLimit ? nil : states.firstIndex(of: .unknown)
    }

    /// Evaluates the answers once.
    ///
    /// - parameter expression: The result of an expression stated by the item with the id, evaluated in the container at the
    ///   path.
    init(
        form: FormEnablementRules,
        responses: QuestionnaireResponses.Responses,
        expression: @escaping (String, String, QuestionnaireResponses.ResponsesPath) -> EnablementExpressionResult
    ) {
        var budget = EnablementBudget()
        var answers = FormAnswers(form: form)
        do {
            guard !form.isBeyondNesting else {
                throw EnablementLimit.steps
            }
            let placement = try EnablementPlacement(
                rules: form.rules,
                answers: &answers,
                root: .init(followUps: nil, flat: .init(path: .init(), answers: responses, bytes: 0), scope: .init()),
                budget: &budget
            )
            var tests = Tests(form: form, placement: placement, answers: answers, expression: expression)
            let evaluation = try EnablementEvaluation(
                rules: form.rules,
                placement: placement,
                reportsConditions: false,
                retainsResults: true,
                budget: &budget,
                expression: { _, _ in .unavailable }
            ) { request, budget throws(EnablementLimit) in
                try tests.outcome(of: request, budget: &budget)
            }
            items = placement.occurrences.map(\.item)
            states = evaluation.reasons.map(\.state)
            settled = Self.settledness(of: evaluation, placement: placement, rules: form.rules, emptyExpressions: tests.emptyExpressions)
            storage = answers.storage
            lookup = answers.lookup
            isBeyondLimit = false
            kept = Kept(placement: placement, evaluation: evaluation, answers: answers)
        } catch {
            items = []
            states = []
            settled = []
            storage = []
            lookup = [:]
            isBeyondLimit = true
            kept = nil
        }
        spentSteps = budget.spentSteps
    }

    /// Evaluates the items beneath the occurrence `owner` of a custom kind in `observed`, a container of it that holds nothing
    /// yet, as a scope of their own, reading what the evaluation of the answers, `base`, decided for every other item. The
    /// result holds only the items in the container, with limits of their own, and takes no part in completion.
    init(
        extending base: FormEnablement,
        beneath owner: Int,
        observing observed: QuestionnaireResponses.ResponsesPath,
        form: FormEnablementRules,
        expression: @escaping (String, String, QuestionnaireResponses.ResponsesPath) -> EnablementExpressionResult
    ) {
        var budget = EnablementBudget()
        do {
            guard let kept = base.kept, case .choiceOption(let id)? = observed.last else {
                throw EnablementLimit.steps
            }
            var answers = try FormAnswers(continuing: kept.answers, budget: &budget)
            let container = try FormAnswers.Stored(empty: observed, budget: &budget)
            let placement = try EnablementPlacement(
                extending: kept.placement,
                beneath: owner,
                in: .init(answerIndex: nil, container: .init(followUps: container, flat: nil, scope: observed), isScope: true),
                before: try Self.insertion(of: id, beneath: owner, in: kept, budget: &budget),
                rules: form.rules,
                answers: &answers,
                budget: &budget
            )
            var tests = Tests(form: form, placement: placement, answers: answers, expression: expression)
            let evaluation = try EnablementEvaluation(
                extending: kept.evaluation,
                rules: form.rules,
                placement: placement,
                budget: &budget
            ) { request, budget throws(EnablementLimit) in
                try tests.outcome(of: request, budget: &budget)
            }
            let start = kept.placement.occurrences.count
            let settled = Self.settledness(
                of: evaluation,
                placement: placement,
                rules: form.rules,
                emptyExpressions: tests.emptyExpressions,
                settled: base.settled
            )
            items = placement.occurrences[start...].map(\.item)
            states = evaluation.reasons[start...].map(\.state)
            self.settled = Array(settled[start...])
            storage = Array(answers.storage[start...])
            lookup = answers.lookup.mapValues { $0 - start }
            isBeyondLimit = false
        } catch {
            items = []
            states = []
            settled = []
            storage = []
            lookup = [:]
            isBeyondLimit = true
        }
        kept = nil
        spentSteps = budget.spentSteps
    }

    /// The occurrence before which the container `id` of `owner` lies: the first item in a container of the owner whose id
    /// comes after it, or the end of the owner. Each item beneath the owner that is looked at is a step, and so is each 64
    /// bytes of an id compared.
    private static func insertion(
        of id: Questionnaire.Task.Kind.ChoiceConfig.Option.ID,
        beneath owner: Int,
        in kept: Kept,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> Int {
        let occurrences = kept.placement.occurrences
        guard let path = kept.answers.storage[owner], case .task(let task) = kept.answers.form.items[occurrences[owner].item] else {
            return occurrences[owner].end
        }
        let depth = path.count + 2
        var index = owner + 1
        while index < occurrences[owner].end {
            try budget.spend()
            let scope = kept.answers.scopes[index]
            // The first item of each stored container is one of the follow-up tasks stored in it.
            if occurrences[index].parent == owner, scope.count == depth, scope[path.count] == .task(task.id),
               case .choiceOption(let other) = scope[depth - 1] {
                try budget.spend(steps: min(other.utf8.count, id.utf8.count) / 64)
                if other > id {
                    return index
                }
            }
            index = occurrences[index].end
        }
        return occurrences[owner].end
    }

    /// Whether the enablement of each occurrence can still change with answers not yet given, in one pass over the results
    /// in the order they were decided.
    ///
    /// An answer of an enabled question settles what a condition reads of it, and so does a question being ruled out for
    /// good. An unanswered enabled question is unsettled, and so is an expression with an empty result. One settled part
    /// that does not hold settles an occurrence; otherwise every part has to be settled.
    ///
    /// - parameter base: Whether each occurrence of a finished evaluation that this one extends is settled.
    private static func settledness(
        of evaluation: EnablementEvaluation,
        placement: EnablementPlacement,
        rules: EnablementRules,
        emptyExpressions: Set<Tests.ExpressionKey>,
        settled base: [Bool] = []
    ) -> [Bool] {
        var settled = base + Array(repeating: false, count: placement.occurrences.count - base.count)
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
            // The nodes are passed for the call alone, so that no copy of them is alive while one is appended, which would
            // copy them all.
            func decides(_ operands: [Int], by decisive: EnablementOutcome, in nodes: [Bool]) -> Bool {
                operands.contains { nodes[$0] && results[$0].outcome == decisive } || operands.allSatisfy { nodes[$0] }
            }
            for (node, result) in zip(item.nodes, results) {
                let isSettled = switch node {
                case .unknown, .expression: true
                case .comparison, .test(.some, _): result.source.map(isSourceSettled) ?? true
                case .test(nil, let key): !emptyExpressions.contains(Tests.ExpressionKey(occurrence: occurrence, key: key))
                case .all(let operands): decides(operands, by: .notMet, in: nodes)
                case .any(let operands): decides(operands, by: .met, in: nodes)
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


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// The id and title of the questionnaire's first task, found once for the root.
    var firstTask: (id: String, title: Questionnaire.LocalizedText)? {
        let root = root
        if let firstTask = root.enablementCache.firstTask {
            return firstTask
        }
        let firstTask = root.questionnaire.sections.lazy.flatMap(\.tasks).first.map { (id: $0.id, title: $0.title) }
        root.enablementCache.firstTask = .some(firstTask)
        return firstTask
    }
}
