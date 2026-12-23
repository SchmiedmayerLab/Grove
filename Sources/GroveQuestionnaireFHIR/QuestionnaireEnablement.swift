//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import ModelsR4


/// The conditions of a FHIR Questionnaire, and which of its items they enable for a set of answers.
///
/// The rules are those ``PairValidator`` applies to a response: FHIR R4 `enableWhen` and `enableBehavior`, with the
/// nearest occurrence of the question a condition names. The Questionnaire is read from its JSON, so that a draft with a
/// condition that is not valid FHIR still says which condition that is.
///
/// ```swift
/// let enablement = try QuestionnaireEnablement(questionnaire: data)
/// for occurrence in try enablement.occurrences(answeredBy: response.item ?? []) {
///     print(enablement.items[occurrence.item].path, occurrence.isEnabled, occurrence.reason)
/// }
/// ```
///
/// An item with an SDC `enableWhenExpression` has an unknown enablement, because no expression is evaluated. So has an
/// item whose condition reads a quantity with a `comparator`: it states a bound, and R4 marks the element as one that
/// changes the meaning of the value.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct QuestionnaireEnablement {
    /// The data is not the JSON of a FHIR Questionnaire.
    public struct UnreadableQuestionnaire: Error {}

    /// An item of the Questionnaire.
    public struct Item: Sendable {
        /// Why the item's own enablement cannot be evaluated.
        public enum Problem: Sendable, Hashable {
            /// `enableWhen` is not a list.
            case conditionsUnreadable
            /// `enableBehavior` is neither `all` nor `any`.
            case behaviorUnknown
            /// The item has several conditions and no `enableBehavior`.
            case behaviorMissing
            /// The item has both an `enableWhen` and an SDC `enableWhenExpression`.
            case conditionsAndExpression
        }

        /// The FHIRPath of the item, such as `Questionnaire.item[0].item[1]`.
        public let path: String
        /// The item's `enableWhen` conditions, in order.
        public let conditions: [Condition]
        public let problems: [Problem]
    }

    /// An `enableWhen` condition of an item.
    public struct Condition: Sendable {
        /// Why a condition has no outcome, whatever the answers are.
        public enum Problem: Sendable, Hashable {
            /// No item has the linkId the condition names, or it names none.
            case questionUnknown
            /// Several items have the linkId the condition names.
            case questionAmbiguous
            /// The condition names a group, a display or another item whose answers are not compared.
            case questionNotAnswerable
            /// The operator is missing or not one of FHIR R4.
            case operatorUnknown
            /// The condition does not state exactly one readable answer.
            case answerUnreadable
            /// The answer lacks what it is compared by, such as the code of a coding, or is a bound.
            case answerIncomplete
            /// The answer has a type the question's answers do not have.
            case answerTypeMismatch
            /// The operator needs an order the answer's type does not have.
            case answerUnordered
        }

        /// The position in ``QuestionnaireEnablement/items`` of the item the condition names; `nil` when that is not one item.
        public let question: Int?
        /// Empty when the condition can be evaluated.
        public let problems: [Problem]
    }

    /// One instance of an item in the form.
    ///
    /// An item has an instance in every instance of an enclosing group and beneath every answer of an enclosing question,
    /// also where the answers omit it.
    public struct Occurrence: Sendable {
        /// What decides whether the instance is enabled.
        public enum Reason: Sendable, Hashable {
            /// The item has no condition.
            case unconditional
            case conditionsMet
            case conditionsNotMet
            /// An enclosing item is disabled.
            case ancestorDisabled
            /// The enclosing question has no answer to nest the item beneath.
            case parentUnanswered
            /// Whether an enclosing item is enabled is unknown.
            case ancestorUnknown
            /// The conditions have no known outcome for the answers.
            case conditionUnknown
            /// The item's `enableWhenExpression` is not evaluated.
            case expressionUnknown
            /// The item's enablement depends on itself.
            case dependencyCycle

            /// `nil` when it is unknown whether the instance is enabled.
            public var isEnabled: Bool? { // swiftlint:disable:this discouraged_optional_boolean
                switch self {
                case .unconditional, .conditionsMet: true
                case .conditionsNotMet, .ancestorDisabled, .parentUnanswered: false
                case .ancestorUnknown, .conditionUnknown, .expressionUnknown, .dependencyCycle: nil
                }
            }
        }

        /// What one condition of the item gives for the answers.
        public struct ConditionResult: Sendable, Hashable {
            /// Whether the condition holds; `nil` when that is unknown.
            public let outcome: Bool? // swiftlint:disable:this discouraged_optional_boolean
            /// The position of the question's instance that the condition reads. The answers of a disabled one count as absent.
            public let source: Int?
        }

        /// The position of the item in ``QuestionnaireEnablement/items``.
        public let item: Int
        /// The position of the instance of the enclosing item.
        public let parent: Int?
        /// The position of the instance among those a repeating group has in one place, otherwise 0.
        public let repetition: Int
        /// The answer of the enclosing question that holds the instance; 0 while the question has no answer.
        public let answerIndex: Int?
        /// The FHIRPath of the response item, such as `QuestionnaireResponse.item[0]`; `nil` where the answers omit it.
        public let responsePath: String?
        public let reason: Reason
        /// One result for each of the item's conditions.
        public let conditions: [ConditionResult]

        /// Whether the instance is enabled; `nil` when that is unknown.
        public var isEnabled: Bool? { // swiftlint:disable:this discouraged_optional_boolean
            reason.isEnabled
        }
    }

    /// Every item, in document order.
    public let items: [Item]
    /// The items of each dependency cycle, as positions in ``items``: they depend on their own enablement, through
    /// conditions or enclosing items.
    public let cycles: [[Int]]
    private let rules: PairEnableWhenRules

    /// Reads the conditions of the Questionnaire with this JSON.
    public init(questionnaire data: Data) throws(UnreadableQuestionnaire) {
        guard let questionnaire = try? PairRules.object(parsing: data), questionnaire["resourceType"] as? String == "Questionnaire" else {
            throw UnreadableQuestionnaire()
        }
        rules = PairEnableWhenRules(definitions: questionnaire["item"] as? [Any] ?? [], readsComparators: true)
        items = rules.items.map { item in
            Item(
                path: item.path,
                conditions: item.conditions.map { Condition(question: $0.question, problems: $0.problems) },
                problems: item.problems
            )
        }
        cycles = rules.cycles
    }

    /// Every item instance for the answers, in document order. An item without a linkId has none.
    ///
    /// Answers of a type the item does not take do not count, and neither do further answers of an item that does not
    /// repeat. ``PairValidator`` reports them.
    public func occurrences(answeredBy items: [QuestionnaireResponseItem]) throws -> [Occurrence] {
        let placed = PairOccurrences(rules: rules, response: ["item": try items.map { try PairRules.object($0) }]) { _, _ in nil }
        return placed.occurrences.enumerated().map { index, occurrence in
            Occurrence(
                item: occurrence.item,
                parent: occurrence.parent,
                repetition: occurrence.repetition,
                answerIndex: occurrence.answerIndex,
                responsePath: occurrence.responsePath,
                reason: placed.reasons[index],
                conditions: placed.conditionResults[index]
            )
        }
    }
}
