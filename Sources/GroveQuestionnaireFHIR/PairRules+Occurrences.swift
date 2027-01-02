//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire


/// Every item instance of a response, in document order, with the enablement `enableWhen` gives it.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairOccurrences {
    /// Where the instances of an item lie: beneath which occurrence, and beneath which of its answers that count.
    struct Place: Hashable {
        let parent: Int?
        let answerIndex: Int?
    }

    private struct ItemPlace: Hashable {
        let item: Int
        let place: Place
    }

    private(set) var occurrences: [EnablementPlacement.Occurrence] = []
    private(set) var reasons: [EnablementEvaluation.Reason] = []
    /// The results of the conditions of each occurrence, if they are reported.
    private(set) var conditions: [[EnablementEvaluation.Result]] = []
    /// The limit the response exceeds, so that nothing is known about it.
    private(set) var limit: EnablementLimit?
    private var paths = PairPaths()
    private var problems: [PairAnswers.Problem] = []
    /// The work left after the evaluation, for writing paths.
    private var remaining = EnablementBudget()
    private var records: [PairAnswers.Record] = []
    private var instances: [ItemPlace: [Int]] = [:]
    private var expressionResults: [ItemPlace: EnablementExpressionResult] = [:]

    /// The steps the evaluation spent.
    var spentSteps: Int {
        remaining.spentSteps
    }

    /// Whether the response exceeds a limit of the evaluation.
    var isTruncated: Bool {
        limit != nil
    }


    /// - parameters:
    ///   - response: The `item` list of the response.
    ///   - budget: The work the evaluation may do; beyond it, nothing is evaluated and ``limit`` is set.
    ///   - reportsConditions: Whether ``conditions`` is filled, which only a report of the conditions needs.
    ///   - expression: The result of an item's `enableWhenExpression`, given the item and a way to write the path of its
    ///     instance, which is `nil` beyond the budget; without it, every expression is unavailable.
    init(
        rules: EnablementRules,
        layout: PairLayout,
        response: Any?,
        budget: EnablementBudget = .init(),
        reportsConditions: Bool = false,
        expression: ((Int, () -> String?) -> EnablementExpressionResult)?
    ) {
        var budget = budget
        var answers = PairAnswers(layout: layout)
        let root = answers.root(response as? [Any] ?? [])
        do throws(EnablementLimit) {
            let placement = try EnablementPlacement(rules: rules, answers: &answers, root: root, budget: &budget)
            occurrences = placement.occurrences
            records = answers.records
            paths = answers.paths
            let uncounted = try uncountedSlots(budget: &budget)
            var results: [ItemPlace: EnablementExpressionResult] = [:]
            // The instances of a repeating group in one place share its path, so its expression is evaluated once for them.
            let evaluation = try EnablementEvaluation(
                rules: rules,
                placement: placement,
                reportsConditions: reportsConditions,
                budget: &budget
            ) { index, budget throws(EnablementLimit) in
                guard let expression else {
                    return .unavailable
                }
                try budget.spend()
                let key = itemPlace(of: index)
                if let known = results[key] ?? (holdsNoAnswerItems(key, uncounted: uncounted, layout: layout) ? .unavailable : nil) {
                    return known
                }
                var exceeded: EnablementLimit?
                let result = expression(key.item) {
                    do throws(EnablementLimit) {
                        return try expressionPath(of: key, layout: layout, budget: &budget)
                    } catch {
                        exceeded = error
                        return nil
                    }
                }
                if let exceeded {
                    throw exceeded
                }
                results[key] = result
                return result
            }
            reasons = evaluation.reasons
            conditions = evaluation.conditions
            expressionResults = results
            try indexInstances(budget: &budget)
            problems = answers.problems
            remaining = budget
        } catch {
            limit = error
        }
    }

    /// The path of an item the response omits from the items at `container`.
    ///
    /// A linkId with a character that paths use is quoted, so that `a.item.b` differs from `b` within `a`.
    /// It is read by Unicode scalars, because a `.` can be part of a larger character.
    static func omittedPath(of linkID: String, in container: String) -> String {
        container + omittedComponent(of: linkID)
    }

    /// The last component of ``omittedPath(of:in:)``.
    private static func omittedComponent(of linkID: String) -> String {
        guard linkID.unicodeScalars.contains(where: { ".[]\"\\".unicodeScalars.contains($0) }) else {
            return ".\(linkID)"
        }
        var escaped = String.UnicodeScalarView()
        for scalar in linkID.unicodeScalars {
            if scalar == "\\" || scalar == "\"" {
                escaped.append("\\")
            }
            escaped.append(scalar)
        }
        return ".\"\(String(escaped))\""
    }

    /// The path of the item's instances in one place, for its expression. Each linkId and component it writes is a step
    /// for each 64 bytes, spent before the text is written.
    private func expressionPath(of key: ItemPlace, layout: PairLayout, budget: inout EnablementBudget) throws(EnablementLimit) -> String {
        let linkID = layout.items[key.item].linkID ?? ""
        try budget.spend(steps: linkID.utf8.count / 64)
        return try "\(containerPath(of: key.place, layout: layout, budget: &budget)).\(linkID)"
    }

    /// Lists the instances of each item in each place, a step for each occurrence.
    private mutating func indexInstances(budget: inout EnablementBudget) throws(EnablementLimit) {
        for index in occurrences.indices {
            try budget.spend()
            instances[itemPlace(of: index), default: []].append(index)
        }
    }

    /// Whether each occurrence lies beneath the one slot of a question whose answers all fail to count, directly or within
    /// enclosing items. An occurrence follows its parent, so one pass in order decides it, a step for each occurrence.
    private func uncountedSlots(budget: inout EnablementBudget) throws(EnablementLimit) -> [Bool] {
        var uncounted: [Bool] = []
        uncounted.reserveCapacity(occurrences.count)
        for occurrence in occurrences {
            try budget.spend()
            uncounted.append(occurrence.parent.map { parent in
                uncounted[parent] || (occurrence.answerIndex != nil && records[parent].answers.isEmpty)
            } ?? false)
        }
        return uncounted
    }

    /// Whether the item lies beneath the one slot of a question whose answers all fail to count, where no answer holds it.
    /// Only a display directly in that slot is reported, so nothing else there is evaluated.
    private func holdsNoAnswerItems(_ key: ItemPlace, uncounted: [Bool], layout: PairLayout) -> Bool {
        guard let parent = key.place.parent else {
            return false
        }
        let isInSlot = key.place.answerIndex != nil && records[parent].answers.isEmpty
        return uncounted[parent] || isInSlot && layout.items[key.item].type != "display"
    }

    private func itemPlace(of index: Int) -> ItemPlace {
        let occurrence = occurrences[index]
        return ItemPlace(item: occurrence.item, place: Place(parent: occurrence.parent, answerIndex: occurrence.answerIndex))
    }

    /// The path of the items at `place`, also where the response omits them. Each component is a step.
    private func containerPath(of place: Place, layout: PairLayout, budget: inout EnablementBudget) throws(EnablementLimit) -> String {
        var components: [String] = []
        var place = place
        while let parent = place.parent {
            try budget.spend()
            let answers = records[parent].answers
            components.append(place.answerIndex.map { $0 < answers.count ? ".answer[\(answers[$0])].item" : ".answer.item" } ?? ".item")
            if let path = records[parent].path {
                return try (paths.components(of: path, budget: &budget) + components.reversed()).joined()
            }
            let linkID = layout.items[occurrences[parent].item].linkID ?? ""
            try budget.spend(steps: linkID.utf8.count / 64)
            components.append(Self.omittedComponent(of: linkID))
            place = itemPlace(of: parent).place
        }
        return "QuestionnaireResponse.item" + components.reversed().joined()
    }

    /// The occurrences of `item` in one place, in order.
    func instances(of item: Int, at place: Place) -> [Int] {
        instances[ItemPlace(item: item, place: place)] ?? []
    }

    func reason(of occurrence: Int) -> EnablementEvaluation.Reason {
        reasons[occurrence]
    }

    func state(of occurrence: Int) -> EnablementEvaluation.State {
        reasons[occurrence].state
    }

    /// The result of the item's expression, if it was evaluated.
    func expressionResult(of occurrence: Int) -> EnablementExpressionResult? {
        expressionResults[itemPlace(of: occurrence)]
    }

    /// The positions of the answers that count.
    func countedAnswers(of occurrence: Int) -> [Int] {
        records[occurrence].answers
    }

    /// The paths of the answers that count, by occurrence, and the problems met while reading the answers. Each component
    /// and each answer written is a step of the work left after the evaluation, and so is each 64 bytes of the text they
    /// write and each reported condition result, which looks up the answers of its source. Reading an occurrence's
    /// answers, reason and conditions for its public result is three steps.
    func writtenPaths() throws(EnablementLimit) -> (answers: [[String]], problems: [QuestionnaireEnablement.AnswerProblem]) {
        var budget = remaining
        var answers: [[String]] = []
        answers.reserveCapacity(occurrences.count)
        for record in records.prefix(occurrences.count) {
            guard let path = record.path, !record.answers.isEmpty else {
                answers.append([])
                continue
            }
            let text = try paths.components(of: path, budget: &budget).joined()
            var written: [String] = []
            for answer in record.answers {
                // Each answer's path copies the text of its item's path.
                try budget.spend(steps: 1 + text.utf8.count / 64)
                written.append("\(text).answer[\(answer)]")
            }
            answers.append(written)
        }
        for results in conditions {
            try budget.spend(steps: 3 + results.count)
        }
        var written: [QuestionnaireEnablement.AnswerProblem] = []
        for problem in problems {
            written.append(.init(path: try paths.components(of: problem.path, budget: &budget).joined(), kind: problem.kind))
        }
        return (answers, written)
    }
}
