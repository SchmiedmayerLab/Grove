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
    /// Why parts of the response do not count.
    private(set) var answerProblems: [QuestionnaireEnablement.AnswerProblem] = []
    /// Whether the response exceeds a limit of the evaluation, so that nothing is known about it.
    private(set) var isTruncated = false
    private var records: [PairAnswers.Record] = []
    private var instances: [ItemPlace: [Int]] = [:]
    private var expressionResults: [ItemPlace: EnablementExpressionResult] = [:]

    /// - parameters:
    ///   - response: The `item` list of the response.
    ///   - budget: The work the evaluation may do; beyond it, nothing is evaluated and `isTruncated` is set.
    ///   - reportsConditions: Whether ``conditions`` is filled, which only a report of the conditions needs.
    ///   - expression: The result of an item's `enableWhenExpression` at a path.
    init(
        rules: EnablementRules,
        layout: PairLayout,
        response: Any?,
        budget: EnablementBudget = .init(),
        reportsConditions: Bool = false,
        expression: (Int, String) -> EnablementExpressionResult
    ) {
        var budget = budget
        var answers = PairAnswers(layout: layout)
        let root = PairAnswers.Container(item: nil, responses: response as? [Any] ?? [], path: "QuestionnaireResponse.item")
        do throws(EnablementLimit) {
            let placement = try EnablementPlacement(rules: rules, answers: &answers, root: root, budget: &budget)
            occurrences = placement.occurrences
            records = answers.records
            var results: [ItemPlace: EnablementExpressionResult] = [:]
            // The instances of a repeating group in one place share its path, so its expression is evaluated once for them.
            let evaluation = try EnablementEvaluation(
                rules: rules,
                placement: placement,
                reportsConditions: reportsConditions,
                budget: &budget
            ) { index in
                let key = itemPlace(of: index)
                if let known = results[key] {
                    return known
                }
                let container = containerPath(of: key.place, layout: layout)
                let result = expression(key.item, "\(container).\(layout.items[key.item].linkID ?? "")")
                results[key] = result
                return result
            }
            reasons = evaluation.reasons
            conditions = evaluation.conditions
            expressionResults = results
            for index in occurrences.indices {
                instances[itemPlace(of: index), default: []].append(index)
            }
        } catch {
            isTruncated = true
        }
        answerProblems = answers.problems
    }

    /// The path of an item the response omits from the items at `container`.
    ///
    /// A linkId with a character that paths use is quoted, so that `a.item.b` differs from `b` within `a`.
    /// It is read by Unicode scalars, because a `.` can be part of a larger character.
    static func omittedPath(of linkID: String, in container: String) -> String {
        guard linkID.unicodeScalars.contains(where: { ".[]\"\\".unicodeScalars.contains($0) }) else {
            return "\(container).\(linkID)"
        }
        var escaped = String.UnicodeScalarView()
        for scalar in linkID.unicodeScalars {
            if scalar == "\\" || scalar == "\"" {
                escaped.append("\\")
            }
            escaped.append(scalar)
        }
        return "\(container).\"\(String(escaped))\""
    }

    private func itemPlace(of index: Int) -> ItemPlace {
        let occurrence = occurrences[index]
        return ItemPlace(item: occurrence.item, place: Place(parent: occurrence.parent, answerIndex: occurrence.answerIndex))
    }

    /// The path of the items at `place`, also where the response omits them.
    private func containerPath(of place: Place, layout: PairLayout) -> String {
        guard let parent = place.parent else {
            return "QuestionnaireResponse.item"
        }
        let path = records[parent].path ?? Self.omittedPath(
            of: layout.items[occurrences[parent].item].linkID ?? "",
            in: containerPath(of: itemPlace(of: parent).place, layout: layout)
        )
        guard let answerIndex = place.answerIndex else {
            return "\(path).item"
        }
        let answers = records[parent].answers
        return answerIndex < answers.count ? "\(path).answer[\(answers[answerIndex])].item" : "\(path).answer.item"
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

    /// The path of the response item; `nil` where the response omits it.
    func responsePath(of occurrence: Int) -> String? {
        records[occurrence].path
    }

    /// The positions of the answers that count.
    func countedAnswers(of occurrence: Int) -> [Int] {
        records[occurrence].answers
    }

    /// The paths of the answers that count.
    func answerPaths(of occurrence: Int) -> [String] {
        records[occurrence].path.map { path in records[occurrence].answers.map { "\(path).answer[\($0)]" } } ?? []
    }
}


extension EnablementOutcome {
    /// Whether the condition holds; `nil` when that is unknown.
    var holds: Bool? { // swiftlint:disable:this discouraged_optional_boolean
        switch self {
        case .met: true
        case .notMet: false
        case .unknown: nil
        }
    }
}
