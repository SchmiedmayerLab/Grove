//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
import GroveFHIRContract
import GroveQuestionnaire


/// The conditions of a FHIR Questionnaire, and which of its items they enable for a set of answers.
///
/// The rules are those ``PairValidator`` applies to a response: FHIR R4 `enableWhen` and `enableBehavior`, with the
/// nearest occurrence of the question a condition names. The Questionnaire and the answers are read from their JSON,
/// so that a draft with a condition that is not valid FHIR still says which condition that is.
///
/// ```swift
/// let enablement = try QuestionnaireEnablement(questionnaire: data)
/// let evaluation = try enablement.evaluate(answers: responseItems)
/// for occurrence in evaluation.occurrences {
///     print(enablement[occurrence.itemID].path, occurrence.state, occurrence.reason)
/// }
/// ```
///
/// No expression is evaluated, so an item with an SDC `enableWhenExpression` has an unknown enablement unless an enclosing
/// item disables it; ``expressions`` lists every expression of the Questionnaire.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct QuestionnaireEnablement: Sendable {
    /// The data is not the JSON of a FHIR Questionnaire, or its arrays and objects nest deeper than those of any resource FHIRModels
    /// decodes.
    public struct UnreadableQuestionnaire: Error {}

    /// Why answers cannot be evaluated.
    public enum EvaluationError: Error {
        /// The data is not a JSON list, or nests deeper than any resource FHIRModels decodes.
        case unreadableAnswers
        /// The answers place more item instances than the limit given, or evaluating them takes too much work.
        case tooManyOccurrences
    }

    /// An item of the Questionnaire.
    public struct Item: Sendable, Identifiable {
        /// Names an item within one ``QuestionnaireEnablement``.
        public struct ID: Hashable, Sendable {
            let position: Int
        }

        /// Why the item's own enablement cannot be evaluated, whatever the answers are.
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

        /// What may not decide as the author intends.
        public enum Warning: Sendable, Hashable {
            /// The coding of the `answerOption` at this position has no system, so it matches only conditions without one.
            case optionCodingWithoutSystem(option: Int)
        }

        public let id: ID
        /// The FHIRPath of the item, such as `Questionnaire.item[0].item[1]`.
        public let path: String
        /// The enclosing item.
        public let parentID: ID?
        public let linkID: String?
        /// The `type` as written.
        public let type: String?
        public let text: String?
        public let repeats: Bool
        public let required: Bool
        /// The `enableBehavior` as written.
        public let enableBehavior: String?
        /// The item's `enableWhen` conditions, in order.
        public let conditions: [Condition]
        /// Empty when the item's conditions state how they decide its enablement.
        public let problems: [Problem]
        public let warnings: [Warning]
    }

    /// An `enableWhen` condition of an item.
    public struct Condition: Sendable {
        /// Why a condition has no outcome, whatever the answers are.
        ///
        /// The item's other conditions can still decide: with `any`, one that holds is enough, and with `all`, one that
        /// does not hold. Otherwise it is unknown whether the conditions together hold. The conditions of an item in
        /// a dependency cycle have no outcome.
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
            /// The answer lacks what it is compared by: the code of a coding or the value of a quantity.
            case answerIncomplete
            /// The answer is a quantity with a unit code and no system, so its unit is unknown.
            case answerUnitWithoutSystem
            /// The answer is a quantity with a comparator, which states a bound. An answer with a comparator compares
            /// with no condition either.
            case answerWithComparator
            /// The answer has a type the question's answers do not have, or `exists` has an answer other than a boolean.
            case answerTypeMismatch
            /// The operator needs an order the answer's type does not have.
            case answerUnordered
        }

        /// What may not decide as the author intends.
        public enum Warning: Sendable, Hashable {
            /// The answer is a coding without a system, which matches only answers without one.
            case codingWithoutSystem
            /// The question repeats outside the gated item's repeat context, so document order decides which instance
            /// the condition reads.
            case questionRepeatsOutsideContext
            /// The question follows the gated item inside a repeat context, so each instance after the first reads the
            /// question of the previous instance.
            case questionFollowsInRepeatContext
        }

        /// What a condition gives for the answers.
        public enum Outcome: Sendable, Hashable {
            case met
            case notMet
            /// The condition cannot be evaluated, or the answers leave it open.
            case unknown
        }

        /// The `question` as written.
        public let questionLinkID: String?
        /// The `operator` as written.
        public let `operator`: String?
        /// The `answer[x]` member name, such as `answerBoolean`, and its JSON value; `nil` unless there is exactly one.
        public let answer: (name: String, json: Data)?
        /// The item the condition names; `nil` when that is not one item.
        public let questionID: Item.ID?
        /// Empty when the condition can be evaluated.
        public let problems: [Problem]
        public let warnings: [Warning]
    }

    /// A part of the Questionnaire that is not read as an item.
    public struct StructureProblem: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            /// An `item` member is not a list.
            case itemsNotList
            /// An element of an `item` list is not an object.
            case itemNotObject
        }

        public let path: String
        public let kind: Kind
    }

    /// An extension with a `valueExpression`, which this type does not evaluate.
    public struct Expression: Sendable, Hashable {
        /// The FHIRPath of the extension, such as `Questionnaire.item[2].extension[0]`.
        public let path: String
        /// The extension's `url`.
        public let url: String?
    }

    /// A problem met while reading the answers. The part it names does not count, except an invalid value of a fitting
    /// type, which counts as an answer no condition can compare.
    public struct AnswerProblem: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            /// No item with the linkId belongs in this place.
            case itemUnknown
            /// A further instance of a group that does not repeat.
            case instanceRepeated
            /// A further response item for a question in the same place.
            case itemDuplicate
            /// An answer of a group.
            case answerOnGroup
            /// Items beneath a question outside its answers.
            case itemsOutsideAnswer
            /// An answer of an item that has no answers.
            case notAnswerable
            /// An answer without exactly one value.
            case valueCount
            /// A value of a type the item's answers do not have.
            case answerType
            /// A further answer of a question that does not repeat.
            case answerRepeated
            /// A value that is not valid FHIR. It counts, as an answer no condition can compare.
            case valueInvalid
            /// Items beneath an answer that does not count.
            case itemsNotEvaluated
        }

        /// The FHIRPath of the part in the answers, such as `QuestionnaireResponse.item[0].answer[1]`.
        public let path: String
        public let kind: Kind
    }

    /// One instance of an item in the form.
    ///
    /// An item has an instance in every instance of an enclosing group and beneath every answer of an enclosing question
    /// that counts, also where the answers omit it.
    public struct Occurrence: Sendable, Identifiable {
        /// Names an instance within one ``Evaluation``.
        public struct ID: Hashable, Sendable {
            let position: Int
        }

        public enum State: Sendable, Hashable {
            case enabled
            case disabled
            /// The conditions, an expression or a dependency cycle leave it open.
            case unknown
        }

        /// What decides whether the instance is enabled.
        public enum Reason: Sendable, Hashable {
            /// The item has no condition, and every enclosing item is enabled.
            case unconditional
            /// The item's conditions hold.
            case conditionsMet
            /// The item's conditions do not hold.
            case conditionsNotMet
            /// An enclosing item is disabled.
            case ancestorDisabled
            /// The enclosing question has no answer to nest the item beneath. A display beneath the question is shown without one.
            case parentUnanswered
            /// The item's own conditions hold or it has none, but whether an enclosing item is enabled is unknown.
            case ancestorUnknown
            /// The conditions have no known outcome for the answers, or one of the item's problems leaves them open.
            case conditionUnknown
            /// The item's `enableWhenExpression` is not evaluated.
            case expressionUnknown
            /// The item's enablement depends on itself.
            case dependencyCycle

            fileprivate init(_ reason: EnablementEvaluation.Reason) {
                self = switch reason {
                case .unconditional: .unconditional
                case .conditionsMet: .conditionsMet
                case .conditionsNotMet: .conditionsNotMet
                case .ancestorDisabled: .ancestorDisabled
                case .parentUnanswered: .parentUnanswered
                case .ancestorUnknown: .ancestorUnknown
                case .conditionUnknown: .conditionUnknown
                case .expressionUnknown: .expressionUnknown
                case .dependencyCycle: .dependencyCycle
                }
            }
        }

        /// What one condition of the item gives for the answers.
        public struct ConditionResult: Sendable, Hashable {
            public let outcome: Condition.Outcome
            /// The question's instance that the condition reads.
            public let sourceID: Occurrence.ID?
            /// The paths of the answers it reads; none of a disabled question, whose answers count as absent.
            public let answers: [String]
        }

        public let id: ID
        public let itemID: Item.ID
        /// The instance of the enclosing item.
        public let parentID: ID?
        /// The position of the instance among those a repeating group has in one place, otherwise 0.
        public let repetition: Int
        /// The answer of the enclosing question that holds the instance, by its position among the answers that count;
        /// 0 while the question has none.
        public let answerIndex: Int?
        /// The paths of the instance's answers that count.
        public let answers: [String]
        /// What decides whether the instance is enabled.
        public let reason: Reason
        /// One result for each of the item's conditions.
        public let conditions: [ConditionResult]

        /// Whether the instance is enabled.
        public var state: State {
            switch reason {
            case .unconditional, .conditionsMet: .enabled
            case .conditionsNotMet, .ancestorDisabled, .parentUnanswered: .disabled
            case .ancestorUnknown, .conditionUnknown, .expressionUnknown, .dependencyCycle: .unknown
            }
        }
    }

    /// The enablement of every item instance for a set of answers.
    public struct Evaluation: Sendable {
        /// Every item instance, in document order. An item without a linkId has none.
        public let occurrences: [Occurrence]
        /// The problems met while reading the answers. In each list of items, the items the Questionnaire does not have there
        /// come first, and the others follow in the order of the Questionnaire.
        public let answerProblems: [AnswerProblem]

        /// The instance with an identifier of this evaluation.
        public subscript(id: Occurrence.ID) -> Occurrence {
            occurrences[id.position]
        }
    }

    /// How many arrays and objects the JSON of a Questionnaire or of answers may nest.
    ///
    /// This covers every resource FHIRModels decodes: its elements lie at most 64 steps beneath the resource, and the deepest one
    /// can hold a list with the metadata of its primitives, each with an empty list of extensions.
    static let maximumNesting = 68

    /// Every item, in document order.
    public let items: [Item]
    /// The items of each dependency cycle: they depend on their own enablement, through conditions or enclosing items.
    /// A condition with a problem is no such dependency.
    public let cycles: [[Item.ID]]
    public let structureProblems: [StructureProblem]
    /// Every expression outside contained resources, in document order.
    public let expressions: [Expression]
    private let rules: EnablementRules
    private let layout: PairLayout

    /// Reads the conditions of the Questionnaire with this JSON.
    public init(questionnaire data: Data) throws(UnreadableQuestionnaire) {
        guard let parsed = try? LosslessJSONValue(parsing: data, maximumDepth: Self.maximumNesting),
              case let .object(members) = parsed, members["resourceType"] == .string("Questionnaire") else {
            throw UnreadableQuestionnaire()
        }
        let questionnaire = PairRules.foundationValue(parsed) as? FHIRJSONObject ?? [:]
        let rules = PairEnableWhenRules(questionnaire: questionnaire)
        let answers = Self.conditionAnswers(in: members["item"])
        items = zip(rules.items, answers).enumerated().map { position, entry in
            let (item, answers) = entry
            return Item(
                id: .init(position: position),
                path: item.path,
                parentID: item.parent.map(Item.ID.init),
                linkID: item.linkID,
                type: item.definition["type"] as? String,
                text: item.definition["text"] as? String,
                repeats: item.repeats,
                required: PairRules.boolean(item.definition["required"]) == true,
                enableBehavior: item.definition["enableBehavior"] as? String,
                conditions: zip(item.conditions, answers).map { condition, answer in
                    Condition(
                        questionLinkID: condition.linkID,
                        operator: condition.operation,
                        answer: condition.answerKey.flatMap { name in answer.map { (name, $0) } },
                        questionID: condition.question.map(Item.ID.init),
                        problems: condition.problems,
                        warnings: condition.warnings
                    )
                },
                problems: item.problems,
                warnings: item.warnings
            )
        }
        cycles = rules.compiled.cycles.map { $0.map(Item.ID.init) }
        structureProblems = rules.structureProblems
        self.rules = rules.compiled
        layout = PairLayout(rules)
        var expressions: [Expression] = []
        Self.scan(.object(members.filter { $0.key != "contained" }), path: "Questionnaire", into: &expressions)
        self.expressions = expressions
    }

    /// Places the answers and evaluates the enablement of every item instance.
    ///
    /// - parameters:
    ///   - answers: The JSON list of `QuestionnaireResponse.item`.
    ///   - maximumOccurrences: The most item instances the answers may place. A value above 100,000 counts as 100,000.
    /// - throws: ``EvaluationError/tooManyOccurrences`` beyond that limit, when the instances have more than 100,000
    ///   conditions together, or when evaluating them takes more than 10,000,000 steps, such as comparisons.
    public func evaluate(answers: Data, maximumOccurrences: Int = 100_000) throws(EvaluationError) -> Evaluation {
        guard let parsed = try? LosslessJSONValue(parsing: answers, maximumDepth: Self.maximumNesting), case .array = parsed else {
            throw .unreadableAnswers
        }
        var budget = EnablementBudget(occurrences: min(maximumOccurrences, EnablementBudget.maximumOccurrences))
        guard let response = try? PairRules.foundationValue(parsed, budget: &budget) else {
            throw .tooManyOccurrences
        }
        let placed = PairOccurrences(
            rules: rules,
            layout: layout,
            response: response,
            budget: budget,
            reportsConditions: true,
            expression: nil
        )
        guard !placed.isTruncated, let (answers, problems) = try? placed.writtenPaths() else {
            throw .tooManyOccurrences
        }
        let occurrences = placed.occurrences.enumerated().map { index, occurrence in
            Occurrence(
                id: .init(position: index),
                itemID: .init(position: occurrence.item),
                parentID: occurrence.parent.map(Occurrence.ID.init),
                repetition: occurrence.repetition,
                answerIndex: occurrence.answerIndex,
                answers: answers[index],
                reason: .init(placed.reasons[index]),
                conditions: placed.conditions[index].map { result in
                    .init(
                        outcome: .init(result.outcome),
                        sourceID: result.source.map(Occurrence.ID.init),
                        answers: result.source.map { result.readsAnswers ? answers[$0] : [] } ?? []
                    )
                }
            )
        }
        return Evaluation(occurrences: occurrences, answerProblems: problems)
    }

    /// The item with an identifier of this Questionnaire.
    public subscript(id: Item.ID) -> Item {
        items[id.position]
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireEnablement {
    /// The JSON of each condition's `answer[x]` value, for each item in document order.
    private static func conditionAnswers(in items: LosslessJSONValue?) -> [[Data?]] {
        guard case let .array(elements) = items else {
            return []
        }
        return elements.flatMap { element -> [[Data?]] in
            guard case let .object(item) = element else {
                return []
            }
            var conditions: [Data?] = []
            if case let .array(entries) = item["enableWhen"] {
                conditions = entries.map { entry in
                    guard case let .object(members) = entry else {
                        return nil
                    }
                    let answers = members.filter { $0.key.hasPrefix("answer") }
                    return answers.count == 1 ? answers.first?.value.canonicalBytes() : nil
                }
            }
            return [conditions] + conditionAnswers(in: item["item"])
        }
    }

    /// Records every object with a `valueExpression`; a primitive's extensions sit under `_name` and are named `name`.
    private static func scan(_ json: LosslessJSONValue, path: String, into expressions: inout [Expression]) {
        switch json {
        case let .object(members):
            if members["valueExpression"] != nil {
                let url: String? = if case let .string(url)? = members["url"] { url } else { nil }
                expressions.append(.init(path: path, url: url))
            }
            for key in members.keys.sorted() {
                let name = key.hasPrefix("_") ? String(key.dropFirst()) : key
                scan(members[key] ?? .null, path: "\(path).\(name)", into: &expressions)
            }
        case let .array(elements):
            for (position, element) in elements.enumerated() {
                scan(element, path: "\(path)[\(position)]", into: &expressions)
            }
        case .string, .number, .boolean, .null:
            break
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireEnablement.Condition.Outcome {
    fileprivate init(_ outcome: EnablementOutcome) {
        self = switch outcome {
        case .met: .met
        case .notMet: .notMet
        case .unknown: .unknown
        }
    }
}
