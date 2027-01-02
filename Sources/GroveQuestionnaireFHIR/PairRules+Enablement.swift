//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairRules {
    /// The linkId of the first item whose enablement the pair rules leave undecided for the response, in the order the
    /// rules check them, or whether evaluating the enablement takes too much work; the completed and amended exports refuse
    /// a response with either. Every occurrence the evaluation leaves unknown counts, also one the report does not visit, such as a question
    /// beneath an answer that does not count; the occurrences are read by position, and only the linkId returned is read.
    static func firstUndecidedItem(
        questionnaire: ModelsR4.Questionnaire,
        response: ModelsR4.QuestionnaireResponse,
        expressionEvaluator: PairExpressionEvaluator?
    ) throws -> (linkID: String?, isBeyondLimit: Bool) {
        let context = validated(
            questionnaire: try object(questionnaire),
            response: try object(response),
            valueSets: [],
            expressionEvaluator: expressionEvaluator
        )
        guard context.occurrences.limit == nil else {
            return (nil, true)
        }
        if let linkID = context.undecided.first {
            return (linkID, false)
        }
        for (occurrence, reason) in context.occurrences.reasons.enumerated() {
            switch reason {
            case .conditionUnknown, .expressionUnknown, .dependencyCycle:
                return (context.rules.items[context.occurrences.occurrences[occurrence].item].linkID ?? "", false)
            case .ancestorUnknown, .unconditional, .conditionsMet, .conditionsNotMet, .ancestorDisabled, .parentUnanswered:
                continue
            }
        }
        return (nil, false)
    }

    /// The result of an item's `enableWhenExpression` at the path `path` writes; the path is written only for an evaluation.
    static func expressionResult(
        of item: PairEnableWhenRules.Item,
        at path: () -> String?,
        using evaluator: PairExpressionEvaluator?
    ) -> EnablementExpressionResult {
        guard let linkID = item.linkID, case .text(let expression) = item.expression else {
            return .failed(reason: nil)
        }
        guard let evaluator else {
            return .unavailable
        }
        guard let path = path() else {
            // Beyond the budget; the evaluation ends.
            return .unavailable
        }
        do {
            return try evaluator.evaluate(expression, path: path, scope: .item(linkID)).map { .value($0) } ?? .empty
        } catch {
            return .failed(reason: "\(error)")
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairContext {
    /// Reports the instances of an item that are present although they are disabled, missing although they are enabled and
    /// required, or whose enablement is unknown.
    mutating func validateEnablement(
        of item: Int,
        linkID: String,
        entries: [(value: FHIRJSONObject, path: String)],
        instances: [Int],
        path: String,
        reportsMissing: Bool = true
    ) {
        guard let first = instances.first else {
            return
        }
        let isRequired = rules.items[item].definition["required"] as? Bool == true
        for (position, entry) in entries.enumerated()
        where occurrences.state(of: position < instances.count ? instances[position] : first) == .disabled {
            issues.append(.init(code: .itemDisabled, path: entry.path, message: "Disabled item '\(linkID)' must not be present."))
        }
        reportExpression(of: linkID, instances: instances, path: path)
        guard completed else {
            return
        }
        // An entry beyond the instances is a duplicate and shares the first one's enablement.
        let isUndecidable = (0..<max(instances.count, entries.count)).contains { position in
            switch occurrences.reason(of: position < instances.count ? instances[position] : first) {
            case .conditionUnknown, .expressionUnknown, .dependencyCycle:
                true
            case .ancestorUnknown:
                // The enclosing item is reported. What it leaves open here is whether an answer is missing.
                reportsMissing && isRequired && (position >= entries.count || isMissingAnswer(item, in: entries[position].value))
            case .unconditional, .conditionsMet, .conditionsNotMet, .ancestorDisabled, .parentUnanswered:
                false
            }
        }
        if isUndecidable {
            issues.append(.init(code: .enableWhenEvaluation, path: path, message: "Cannot evaluate enableWhen for '\(linkID)'."))
            undecided.append(linkID)
        }
        if reportsMissing, isRequired, entries.isEmpty, occurrences.state(of: first) == .enabled {
            issues.append(.init(code: .requiredItem, path: path, message: "Required enabled item '\(linkID)' is missing."))
        }
    }

    private func isMissingAnswer(_ item: Int, in response: FHIRJSONObject) -> Bool {
        PairRules.answerTypes[rules.items[item].type] != nil && (response["answer"] as? [Any])?.isEmpty != false
    }

    /// Reports why the item's `enableWhenExpression` gives no result, if the enablement depends on it or a dependency cycle
    /// leaves it undecided.
    private mutating func reportExpression(of linkID: String, instances: [Int], path: String) {
        guard let instance = instances.first(where: { instance in
            switch occurrences.reason(of: instance) {
            case .expressionUnknown: true
            case .dependencyCycle: occurrences.expressionResult(of: instance) != nil
            default: false
            }
        }) else {
            return
        }
        switch occurrences.expressionResult(of: instance) {
        case .failed(let reason?):
            issues.append(.init(
                code: .expressionEvaluation,
                path: path,
                message: "enableWhenExpression for '\(linkID)' failed: \(reason)"
            ))
        case .unavailable where completed:
            issues.append(.init(
                code: .expressionEngineRequired,
                path: path,
                message: "Completed response requires FHIRPath enablement evaluation for '\(linkID)'."
            ))
        case .value, .empty, .unavailable, .failed, nil:
            break
        }
    }
}
