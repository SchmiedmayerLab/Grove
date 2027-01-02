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


/// A test of ``EnablementRules/Node/test(question:key:)`` for one occurrence.
package struct EnablementTest {
    package let key: Int
    /// The occurrence whose condition makes the test.
    package let occurrence: Int
    /// The occurrence of the question the test reads, if it reads one.
    package let source: Int?
    /// Whether the test reads the answers of `source`; they count as absent while it is disabled.
    package let readsAnswers: Bool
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
    /// The occurrences in the order they were decided, each after the occurrences it depends on, apart from a cycle.
    package private(set) var order: [Int] = []
    private var isEvaluated: [Bool]
    /// Many occurrences can read the same answers, so each comparison is made once.
    private var comparisons: [Comparison: EnablementOutcome] = [:]
    /// Whether ``conditions`` keeps the results of every node.
    private var retainsEveryResult = false

    /// - parameters:
    ///   - reportsConditions: Whether ``conditions`` is filled with the results of the item's conditions, which count
    ///     towards the limit of reported results.
    ///   - retainsResults: Whether ``conditions`` is filled with the results of every node instead, for the caller's own
    ///     use; they count towards no limit but the steps.
    ///   - expression: The result of the expression of an occurrence's item, which may spend from the budget. It is not
    ///     asked about an occurrence that an enclosing item already disables.
    ///   - test: The outcome of a test of the caller, which may spend from the budget. It is not asked about an occurrence
    ///     that an enclosing item disables, nor about a question in a dependency cycle.
    package init(
        rules: EnablementRules,
        placement: EnablementPlacement,
        reportsConditions: Bool,
        retainsResults: Bool = false,
        budget: inout EnablementBudget,
        expression: (Int, inout EnablementBudget) throws(EnablementLimit) -> EnablementExpressionResult,
        test: (EnablementTest, inout EnablementBudget) throws(EnablementLimit) -> EnablementOutcome = { _, _ in .unknown }
    ) throws(EnablementLimit) {
        let count = placement.occurrences.count
        if reportsConditions {
            for occurrence in placement.occurrences {
                try budget.spend(conditionResults: rules.items[occurrence.item].conditionCount)
            }
        }
        let keepsResults = reportsConditions || retainsResults
        retainsEveryResult = retainsResults
        reasons = Array(repeating: .dependencyCycle, count: count)
        conditions = Array(repeating: [], count: keepsResults ? count : 0)
        isEvaluated = Array(repeating: false, count: count)
        for index in placement.occurrences.indices {
            try evaluate(
                index,
                rules: rules,
                placement: placement,
                reportsConditions: keepsResults,
                budget: &budget,
                expression: expression,
                test: test
            )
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

    /// Met if the outcome of any operand is, negated if asked, unknown if none is met and any is unknown, and otherwise not
    /// met. Each operand read is a step; the first that is met decides.
    private static func any(
        of operands: [Int],
        in results: [Result],
        negated: Bool,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementOutcome {
        var outcome = EnablementOutcome.notMet
        for operand in operands {
            try budget.spend()
            switch negated ? !results[operand].outcome : results[operand].outcome {
            case .met: return .met
            case .unknown: outcome = .unknown
            case .notMet: break
            }
        }
        return outcome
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
        expression: (Int, inout EnablementBudget) throws(EnablementLimit) -> EnablementExpressionResult,
        test: (EnablementTest, inout EnablementBudget) throws(EnablementLimit) -> EnablementOutcome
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
                try appendDependencies(of: current, item: item, placement: placement, open: open, to: &pending, budget: &budget)
                guard pending.count == waiting else {
                    continue
                }
            }
            let enclosing = try enclosingReason(of: occurrence, rules: rules, placement: placement, budget: &budget)
            if reportsConditions || enclosing?.state != .disabled {
                let own = try ownReason(
                    of: current,
                    item: item,
                    placement: placement,
                    reportsConditions: reportsConditions,
                    budget: &budget
                ) { budget throws(EnablementLimit) in
                    if enclosing?.state == .disabled {
                        return .empty
                    }
                    return try expression(current, &budget)
                } test: { request, budget throws(EnablementLimit) in
                    if enclosing?.state == .disabled {
                        return .unknown
                    }
                    return try test(request, &budget)
                }
                reasons[current] = enclosing.flatMap { $0.state == .disabled || own.state == .enabled ? $0 : nil } ?? own
            } else if let enclosing {
                reasons[current] = enclosing
            }
            isEvaluated[current] = true
            order.append(current)
            pending.removeLast()
        }
    }

    /// Appends the enclosing occurrence and the sources of the conditions that are neither evaluated nor open. Every
    /// node of the item's condition is a step, also one that reads no question, and so is each look at whether an
    /// occurrence is evaluated or open.
    private func appendDependencies( // swiftlint:disable:this function_parameter_count
        of current: Int,
        item: EnablementRules.Item,
        placement: EnablementPlacement,
        open: Set<Int>,
        to pending: inout [Int],
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        if let parent = placement.occurrences[current].parent, try awaits(parent, open: open, budget: &budget) {
            pending.append(parent)
        }
        guard !item.isCyclic else {
            return
        }
        for node in item.nodes {
            try budget.spend()
            let question: Int
            switch node {
            case .comparison(let read, _, _), .test(let read?, _):
                question = read
            case .unknown, .expression, .test, .all, .any:
                continue
            }
            if let source = try placement.source(of: question, from: current, budget: &budget), try awaits(source, open: open, budget: &budget) {
                pending.append(source)
            }
        }
    }

    /// Why the items enclosing the occurrence do not leave the decision to its own conditions; `nil` when they do. Reading
    /// the enclosing occurrence's state is a step.
    private func enclosingReason(
        of occurrence: EnablementPlacement.Occurrence,
        rules: EnablementRules,
        placement: EnablementPlacement,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> Reason? {
        guard let parent = occurrence.parent else {
            return nil
        }
        try budget.spend()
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
        expression: (inout EnablementBudget) throws(EnablementLimit) -> EnablementExpressionResult,
        test: (EnablementTest, inout EnablementBudget) throws(EnablementLimit) -> EnablementOutcome
    ) throws(EnablementLimit) -> Reason {
        // Reading which item the occurrence is, for the kept comparisons, is a step.
        try budget.spend()
        let itemID = placement.occurrences[index].item
        var results: [Result] = []
        // Each node costs a step, so no more results than the steps left are reserved.
        results.reserveCapacity(min(item.nodes.count, budget.remainingSteps))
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
                let key = Comparison(item: itemID, node: position, source: source)
                results.append(try compare(key, placement: placement, operation, expected, budget: &budget))
            case .expression:
                // The expression of an item in a cycle still runs, so that its failure is known; the cycle decides.
                let outcome = try expression(&budget).outcome
                results.append(Result(outcome: item.isCyclic ? .unknown : outcome))
            case let .test(question, key):
                results.append(try self.test(key, of: question, from: index, item: item, placement: placement, budget: &budget, test))
            case .all(let operands):
                results.append(Result(outcome: !(try Self.any(of: operands, in: results, negated: true, budget: &budget))))
            case .any(let operands):
                results.append(Result(outcome: try Self.any(of: operands, in: results, negated: false, budget: &budget)))
            }
        }
        if reportsConditions {
            conditions[index] = retainsEveryResult ? results : Array(results.prefix(item.conditionCount))
        }
        return Self.reason(of: item, outcome: results.last?.outcome)
    }
}


extension EnablementEvaluation {
    private mutating func compare(
        _ comparison: Comparison,
        placement: EnablementPlacement,
        _ operation: EnablementOperator,
        _ expected: EnablementValue,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> Result {
        // Reading the source's state is a step, and so is reading a kept outcome.
        try budget.spend()
        let state = reasons[comparison.source].state
        // The answers of a disabled question count as absent, since a response omits it.
        let withoutAnswers = EnablementValue.test(operation, expected: expected, answers: [])
        guard state != .disabled else {
            return Result(outcome: withoutAnswers, source: comparison.source)
        }
        let withAnswers: EnablementOutcome
        try budget.spend()
        if let known = comparisons[comparison] {
            withAnswers = known
        } else {
            // Reading the source's answers is a step.
            try budget.spend()
            let answers = placement.occurrences[comparison.source].values
            // A comparison is a step, and one more for each 64 bytes of text it may read.
            withAnswers = try EnablementValue.test(operation, expected: expected, answers: answers) { answer throws(EnablementLimit) in
                try budget.spend(steps: 1 + min(answer.textLength, expected.textLength) / 64)
            }
            comparisons[comparison] = withAnswers
        }
        // While the question's own state is unknown, the outcome is known when it does not depend on that state.
        let isKnown = state == .enabled || withAnswers == withoutAnswers
        return Result(outcome: isKnown ? withAnswers : .unknown, source: comparison.source, readsAnswers: true)
    }

    /// The result of a test of the caller. While the question's state is unknown, the outcome is known when it does not
    /// depend on that state. Reading the source's state is a step.
    private func test( // swiftlint:disable:this function_parameter_count
        _ key: Int,
        of question: Int?,
        from occurrence: Int,
        item: EnablementRules.Item,
        placement: EnablementPlacement,
        budget: inout EnablementBudget,
        _ test: (EnablementTest, inout EnablementBudget) throws(EnablementLimit) -> EnablementOutcome
    ) throws(EnablementLimit) -> Result {
        guard let question else {
            // A test of the occurrence itself in a cycle still runs, as an expression does; the cycle decides.
            let outcome = try test(.init(key: key, occurrence: occurrence, source: nil, readsAnswers: false), &budget)
            return Result(outcome: item.isCyclic ? .unknown : outcome)
        }
        guard !item.isCyclic else {
            return Result(outcome: .unknown)
        }
        guard let source = try placement.source(of: question, from: occurrence, budget: &budget) else {
            return Result(outcome: .unknown)
        }
        try budget.spend()
        let state = reasons[source].state
        let withoutAnswers = try test(.init(key: key, occurrence: occurrence, source: source, readsAnswers: false), &budget)
        guard state != .disabled else {
            return Result(outcome: withoutAnswers, source: source)
        }
        let withAnswers = try test(.init(key: key, occurrence: occurrence, source: source, readsAnswers: true), &budget)
        let isKnown = state == .enabled || withAnswers == withoutAnswers
        return Result(outcome: isKnown ? withAnswers : .unknown, source: source, readsAnswers: true)
    }

    /// Whether the occurrence is neither evaluated nor open; each look is a step.
    private func awaits(_ occurrence: Int, open: Set<Int>, budget: inout EnablementBudget) throws(EnablementLimit) -> Bool {
        try budget.spend()
        guard !isEvaluated[occurrence] else {
            return false
        }
        try budget.spend()
        return !open.contains(occurrence)
    }
}


extension EnablementEvaluation {
    /// Evaluates the occurrences a placement added to the one `base` evaluated, reading what `base` decided for the others.
    /// The results of every node of the added occurrences are retained. Copying what `base` decided is a step for each 64
    /// of its occurrences.
    package init(
        extending base: EnablementEvaluation,
        rules: EnablementRules,
        placement: EnablementPlacement,
        budget: inout EnablementBudget,
        test: (EnablementTest, inout EnablementBudget) throws(EnablementLimit) -> EnablementOutcome
    ) throws(EnablementLimit) {
        let start = base.reasons.count
        let count = placement.occurrences.count
        try budget.spend(steps: 1 + start / 64)
        retainsEveryResult = true
        reasons = base.reasons + Array(repeating: .dependencyCycle, count: count - start)
        conditions = Array(repeating: [], count: count)
        isEvaluated = Array(repeating: true, count: start) + Array(repeating: false, count: count - start)
        for index in start..<count {
            try evaluate(
                index,
                rules: rules,
                placement: placement,
                reportsConditions: true,
                budget: &budget,
                expression: { _, _ in .unavailable },
                test: test
            )
        }
        comparisons = [:]
    }
}
