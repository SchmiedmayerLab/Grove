//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// What an item's `enableWhenExpression` gives.
package enum EnablementExpressionResult: Sendable {
    /// Exactly one boolean.
    case value(Bool)
    /// No value, which is not true.
    case empty
    /// Nothing evaluates expressions.
    case unavailable
    /// The evaluation failed, or its result is neither empty nor exactly one boolean. No reason when the expression itself
    /// is malformed, which is reported elsewhere.
    case failed(reason: String?)

    var outcome: EnablementOutcome {
        switch self {
        case .value(let holds): .init(holds)
        case .empty: .notMet
        case .unavailable, .failed: .unknown
        }
    }
}


/// Which occurrences of the items of a form are enabled, and why.
///
/// An item beneath a question is enabled only while the question has an answer, since a response nests it beneath one;
/// any answer counts, also one without a value. This decides before the item's own conditions or a dependency cycle.
/// The exception is a display beneath the question, such as its help text, which is shown with the question while its
/// own conditions hold.
package struct EnablementEvaluation: Sendable {
    package enum State: Sendable {
        case enabled
        case disabled
        case unknown
    }

    /// What decides whether an occurrence is enabled.
    package enum Reason: Sendable {
        case unconditional
        case conditionsMet
        case conditionsNotMet
        case ancestorDisabled
        /// The enclosing question has no answer to nest the item beneath.
        case parentUnanswered
        /// The item's own conditions hold or it has none, but whether an enclosing item is enabled is unknown.
        case ancestorUnknown
        case conditionUnknown
        case expressionUnknown
        case dependencyCycle

        package var state: State {
            switch self {
            case .unconditional, .conditionsMet: .enabled
            case .conditionsNotMet, .ancestorDisabled, .parentUnanswered: .disabled
            case .ancestorUnknown, .conditionUnknown, .expressionUnknown, .dependencyCycle: .unknown
            }
        }
    }

    /// What one condition gives.
    package struct Result: Sendable {
        package let outcome: EnablementOutcome
        /// The occurrence of the question it reads.
        package var source: Int?
        /// Whether it reads the answers of that occurrence, which count as absent while the question is disabled.
        package var readsAnswers = false
    }

    private struct Comparison: Hashable {
        let item: Int
        let node: Int
        let source: Int
    }

    /// What decides each occurrence.
    package private(set) var reasons: [Reason]
    /// The results of the conditions of each occurrence, if they are reported.
    package private(set) var conditions: [[Result]]
    private var isEvaluated: [Bool]
    /// Many occurrences can read the same answers, so each comparison is made once.
    private var comparisons: [Comparison: EnablementOutcome] = [:]

    /// - parameters:
    ///   - reportsConditions: Whether ``conditions`` is filled.
    ///   - expression: The result of the expression of an occurrence's item. It is not asked about an occurrence that an
    ///     enclosing item already disables.
    package init(
        rules: EnablementRules,
        placement: EnablementPlacement,
        reportsConditions: Bool,
        budget: inout EnablementBudget,
        expression: (Int) -> EnablementExpressionResult
    ) throws(EnablementLimit) {
        let count = placement.occurrences.count
        if reportsConditions {
            for occurrence in placement.occurrences {
                try budget.spend(conditionResults: rules.items[occurrence.item].conditionCount)
            }
        }
        reasons = Array(repeating: .dependencyCycle, count: count)
        conditions = Array(repeating: [], count: reportsConditions ? count : 0)
        isEvaluated = Array(repeating: false, count: count)
        for index in placement.occurrences.indices {
            try evaluate(index, rules: rules, placement: placement, reportsConditions: reportsConditions, budget: &budget, expression: expression)
        }
        comparisons = [:]
    }

    /// What decides an occurrence of `item` whose condition has `outcome`, or which has none.
    private static func reason(of item: EnablementRules.Item, outcome: EnablementOutcome?) -> Reason {
        guard !item.isCyclic else {
            return .dependencyCycle
        }
        switch outcome {
        case nil: return .unconditional
        case .met: return .conditionsMet
        case .notMet: return .conditionsNotMet
        case .unknown:
            if case .expression = item.nodes.last {
                return .expressionUnknown
            }
            return .conditionUnknown
        }
    }

    /// Evaluates the occurrence after everything it depends on.
    ///
    /// The pending occurrences are kept in an array: one call per dependency overflows the stack of a background thread
    /// for a long chain of conditions. An occurrence that is still open when it is read again forms a reference cycle
    /// and stays unknown to its reader.
    private mutating func evaluate( // swiftlint:disable:this function_parameter_count
        _ index: Int,
        rules: EnablementRules,
        placement: EnablementPlacement,
        reportsConditions: Bool,
        budget: inout EnablementBudget,
        expression: (Int) -> EnablementExpressionResult
    ) throws(EnablementLimit) {
        var pending = [index]
        var open: Set<Int> = []
        while let current = pending.last {
            try budget.spend()
            guard !isEvaluated[current] else {
                pending.removeLast()
                continue
            }
            let occurrence = placement.occurrences[current]
            let item = rules.items[occurrence.item]
            if open.insert(current).inserted {
                let waiting = pending.count
                if let parent = occurrence.parent, !isEvaluated[parent], !open.contains(parent) {
                    pending.append(parent)
                }
                if !item.isCyclic {
                    for case let .comparison(question, _, _) in item.nodes {
                        try budget.spend()
                        if let source = try placement.source(of: question, from: current, budget: &budget), !isEvaluated[source],
                           !open.contains(source) {
                            pending.append(source)
                        }
                    }
                }
                guard pending.count == waiting else {
                    continue
                }
            }
            let enclosing = enclosingReason(of: occurrence, rules: rules, placement: placement)
            if reportsConditions || enclosing?.state != .disabled {
                let own = try ownReason(
                    of: current,
                    item: item,
                    placement: placement,
                    reportsConditions: reportsConditions,
                    budget: &budget
                ) { enclosing?.state == .disabled ? .empty : expression(current) }
                reasons[current] = enclosing.flatMap { $0.state == .disabled || own.state == .enabled ? $0 : nil } ?? own
            } else if let enclosing {
                reasons[current] = enclosing
            }
            isEvaluated[current] = true
            pending.removeLast()
        }
    }

    /// Why the items enclosing the occurrence do not leave the decision to its own conditions; `nil` when they do.
    private func enclosingReason(
        of occurrence: EnablementPlacement.Occurrence,
        rules: EnablementRules,
        placement: EnablementPlacement
    ) -> Reason? {
        guard let parent = occurrence.parent else {
            return nil
        }
        let enclosing = placement.occurrences[parent]
        let state = reasons[parent].state
        if state == .disabled {
            return .ancestorDisabled
        }
        if rules.items[enclosing.item].kind != .group, !enclosing.isAnswered, rules.items[occurrence.item].kind != .display {
            return .parentUnanswered
        }
        return state == .unknown ? .ancestorUnknown : nil
    }

    /// What decides the occurrence's own enablement, apart from its enclosing items.
    private mutating func ownReason( // swiftlint:disable:this function_parameter_count
        of index: Int,
        item: EnablementRules.Item,
        placement: EnablementPlacement,
        reportsConditions: Bool,
        budget: inout EnablementBudget,
        expression: () -> EnablementExpressionResult
    ) throws(EnablementLimit) -> Reason {
        var results: [Result] = []
        results.reserveCapacity(item.nodes.count)
        for (position, node) in item.nodes.enumerated() {
            try budget.spend()
            switch node {
            case .unknown:
                results.append(Result(outcome: .unknown))
            case let .comparison(question, operation, expected):
                guard !item.isCyclic, let source = try placement.source(of: question, from: index, budget: &budget) else {
                    results.append(Result(outcome: .unknown))
                    continue
                }
                let key = Comparison(item: placement.occurrences[index].item, node: position, source: source)
                results.append(try compare(key, placement.occurrences[source].values, operation, expected, budget: &budget))
            case .expression:
                results.append(Result(outcome: item.isCyclic ? .unknown : expression().outcome))
            case .all(let operands):
                try budget.spend(steps: operands.count)
                results.append(Result(outcome: .all(operands.lazy.map { results[$0].outcome })))
            case .any(let operands):
                try budget.spend(steps: operands.count)
                results.append(Result(outcome: .any(operands.lazy.map { results[$0].outcome })))
            }
        }
        if reportsConditions {
            conditions[index] = Array(results.prefix(item.conditionCount))
        }
        return Self.reason(of: item, outcome: results.last?.outcome)
    }

    private mutating func compare(
        _ comparison: Comparison,
        _ answers: [EnablementValue],
        _ operation: EnablementOperator,
        _ expected: EnablementValue,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> Result {
        let state = reasons[comparison.source].state
        // The answers of a disabled question count as absent, since a response omits it.
        let withoutAnswers = EnablementValue.test(operation, expected: expected, answers: [])
        guard state != .disabled else {
            return Result(outcome: withoutAnswers, source: comparison.source)
        }
        let withAnswers: EnablementOutcome
        if let known = comparisons[comparison] {
            withAnswers = known
        } else {
            try budget.spend(steps: answers.count)
            withAnswers = EnablementValue.test(operation, expected: expected, answers: answers)
            comparisons[comparison] = withAnswers
        }
        // While the question's own state is unknown, the outcome is known when it does not depend on that state.
        let isKnown = state == .enabled || withAnswers == withoutAnswers
        return Result(outcome: isKnown ? withAnswers : .unknown, source: comparison.source, readsAnswers: true)
    }
}
