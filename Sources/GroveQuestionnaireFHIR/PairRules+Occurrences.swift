//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// Every item instance of a response, in document order, with the enablement `enableWhen` gives it.
///
/// The response holds an instance of each Questionnaire item wherever the item can appear, also where the
/// response omits it: once in every instance of an enclosing group, and once beneath every answer of an
/// enclosing question, or once if that question has no answer. A condition thereby reads the instance
/// a participant sees.
///
/// An item beneath a question is enabled only while the question has an answer, since a response nests it beneath one.
/// The exception is the question's help text, which is shown with the question.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairOccurrences {
    struct Occurrence {
        /// The index of the item in ``PairEnableWhenRules/items``.
        let item: Int
        let parent: Int?
        /// The answer of the enclosing question that holds the occurrence.
        let answerIndex: Int?
        /// The position among the instances of the item in one container.
        let repetition: Int
        let answers: [PairCondition]
        /// Whether the response states an answer, also one of a type the item's answers do not have.
        let isAnswered: Bool
        /// `<container path>.<linkId>`, the path an item's expressions are evaluated at.
        let expressionPath: String
        /// The path of the response item; `nil` where the response omits it.
        let responsePath: String?
    }

    /// Where a level of items is placed.
    private struct Container {
        let parent: Int?
        let answerIndex: Int?
        let path: String
    }

    /// The answer values a condition compares with an answer of a choice item, beyond `answerTypes`.
    ///
    /// They are the `answerOption.value[x]` types. An answer of such a type is reported as an `answerType`
    /// issue, and still counts for enablement, so that a condition with one of these types can be met.
    private static let conditionAnswerTypes: [String: Set<String>] = [
        "choice": ["valueString", "valueInteger", "valueDate", "valueTime"],
        "open-choice": ["valueInteger", "valueDate", "valueTime"]
    ]

    private(set) var occurrences: [Occurrence] = []
    private var byItem: [Int: [Int]] = [:]
    /// The occurrence at each response item path, and at `<container path>.<linkId>` for an item the response omits.
    private(set) var byPath: [String: Int] = [:]
    /// The outcome of each occurrence's own core `enableWhen`; `nil` when it cannot be evaluated.
    private(set) var conditionStates: [Bool?] = [] // swiftlint:disable:this discouraged_optional_boolean
    /// The outcome of each of an occurrence's conditions, and the occurrence of the question it reads.
    ///
    /// The conditions of an item that depends on itself, and those that cannot be evaluated, read no occurrence.
    private(set) var conditionResults: [[QuestionnaireEnablement.Occurrence.ConditionResult]] = []
    /// What decides whether each occurrence is enabled, by its enclosing items and its own enablement.
    private(set) var reasons: [QuestionnaireEnablement.Occurrence.Reason] = []
    private var evaluated: [Bool] = []
    let rules: PairEnableWhenRules
    private let expressionEnablement: (FHIRJSONObject, String) -> Bool? // swiftlint:disable:this discouraged_optional_boolean

    /// - parameter expressionEnablement: The outcome of an item definition's `enableWhenExpression` at a path,
    ///     `nil` when it cannot be evaluated.
    init(
        rules: PairEnableWhenRules,
        response: FHIRJSONObject,
        expressionEnablement: @escaping (FHIRJSONObject, String) -> Bool? // swiftlint:disable:this discouraged_optional_boolean
    ) {
        self.expressionEnablement = expressionEnablement
        self.rules = rules
        place(
            rules.roots,
            responses: response["item"] as? [FHIRJSONObject] ?? [],
            in: Container(parent: nil, answerIndex: nil, path: "QuestionnaireResponse.item")
        )
        conditionStates = Array(repeating: nil, count: occurrences.count)
        conditionResults = Array(repeating: [], count: occurrences.count)
        reasons = Array(repeating: .dependencyCycle, count: occurrences.count)
        evaluated = Array(repeating: false, count: occurrences.count)
        for index in occurrences.indices {
            evaluate(index)
        }
    }

    /// The answer values that count: those of a type the item's answers have, and only the first unless the item repeats.
    private static func values(
        of answers: [FHIRJSONObject],
        for item: PairEnableWhenRules.Item,
        readsComparators: Bool
    ) -> [PairCondition] {
        let keys = (PairRules.answerTypes[item.type] ?? []).union(conditionAnswerTypes[item.type] ?? [])
        let values = answers.compactMap { answer -> PairCondition? in
            guard let value = PairRules.answerValue(answer), keys.contains(value.key) else {
                return nil
            }
            // An uncomparable answer is still present. Dropping it would make `!=` behave like an unanswered item.
            guard let condition = PairCondition(key: value.key, value: value.value) else {
                return .other
            }
            if readsComparators, case .quantity(let quantity) = condition, quantity.hasComparator {
                return .other
            }
            return condition
        }
        return item.repeats ? values : Array(values.prefix(1))
    }

    /// The instance of the item `question` that a condition of the occurrence reads.
    ///
    /// Follows FHIR R4 `Questionnaire.item.enableWhen.question`: the nearest occurrence on the ancestor axis,
    /// then on the preceding axis, then on the following axis. A condition never reads its own item.
    private func source(of question: Int, from occurrence: Int) -> Int? {
        guard occurrences[occurrence].item != question else {
            return nil
        }
        var ancestor = occurrences[occurrence].parent
        while let index = ancestor {
            if occurrences[index].item == question {
                return index
            }
            ancestor = occurrences[index].parent
        }
        let candidates = byItem[question] ?? []
        return candidates.last { $0 < occurrence }
            ?? candidates.first { $0 > occurrence && !isDescendant($0, of: occurrence) }
    }

    private func isDescendant(_ candidate: Int, of occurrence: Int) -> Bool {
        var parent = occurrences[candidate].parent
        while let index = parent {
            if index == occurrence {
                return true
            }
            parent = occurrences[index].parent
        }
        return false
    }

    /// The occurrences whose enablement decides this one's: its enclosing item and the questions its conditions read.
    private func dependencies(of index: Int) -> [Int] {
        let item = rules.items[occurrences[index].item]
        let enclosing = occurrences[index].parent.map { [$0] } ?? []
        guard !item.isCyclic else {
            return enclosing
        }
        return enclosing + item.conditions.compactMap { $0.rule.flatMap { source(of: $0.question, from: index) } }
    }

    /// Evaluates the occurrence after everything it depends on.
    ///
    /// The pending occurrences are kept in an array: one call per dependency overflows the stack of a background thread
    /// for a long chain of conditions. An occurrence that is still open when it is read again forms a reference cycle
    /// and stays unknown to its reader.
    private mutating func evaluate(_ index: Int) {
        var pending = [index]
        var open: Set<Int> = []
        while let current = pending.last {
            guard !evaluated[current] else {
                pending.removeLast()
                continue
            }
            if open.insert(current).inserted {
                let needed = dependencies(of: current).filter { !evaluated[$0] && !open.contains($0) }
                guard needed.isEmpty else {
                    pending += needed
                    continue
                }
            }
            reasons[current] = reason(for: current)
            evaluated[current] = true
            pending.removeLast()
        }
    }

    /// What decides whether the occurrence is enabled, once its dependencies are evaluated.
    private mutating func reason(for index: Int) -> QuestionnaireEnablement.Occurrence.Reason {
        let occurrence = occurrences[index]
        let item = rules.items[occurrence.item]
        let own = ownReason(for: index)
        guard let parent = occurrence.parent else {
            return own
        }
        let enclosing = reasons[parent].isEnabled
        if enclosing == false {
            return .ancestorDisabled
        }
        if rules.items[occurrences[parent].item].type != "group", !occurrences[parent].isAnswered, !isHelpText(item) {
            return .parentUnanswered
        }
        return enclosing == nil && own.isEnabled == true ? .ancestorUnknown : own
    }

    /// What decides the occurrence's own enablement, apart from its enclosing items.
    private mutating func ownReason(for index: Int) -> QuestionnaireEnablement.Occurrence.Reason {
        let occurrence = occurrences[index]
        let item = rules.items[occurrence.item]
        conditionResults[index] = item.conditions.map { result(of: $0, for: index) }
        guard !item.isCyclic else {
            return .dependencyCycle
        }
        let condition = conditionState(of: index)
        conditionStates[index] = condition
        if item.hasExpression {
            return switch expressionEnablement(item.definition, occurrence.expressionPath) {
            case .some(true): .conditionsMet
            case .some(false): .conditionsNotMet
            case .none: .expressionUnknown
            }
        }
        return switch condition {
        case .some(true): item.conditions.isEmpty ? .unconditional : .conditionsMet
        case .some(false): .conditionsNotMet
        case .none: .conditionUnknown
        }
    }

    /// Whether the item is the help text of its enclosing question. Help text with a condition is an item of its own.
    private func isHelpText(_ item: PairEnableWhenRules.Item) -> Bool {
        guard item.type == "display", item.conditions.isEmpty, !item.hasExpression else {
            return false
        }
        let control = PairRules.firstExtensionValue(item.definition, url: PairRules.URL.itemControl)?.value as? FHIRJSONObject
        let coding = (control?["coding"] as? [FHIRJSONObject])?.first
        return ["help", "help-button"].contains(coding?["code"] as? String)
    }

    /// The outcome of the occurrence's core `enableWhen`. The answers of a disabled question count as absent.
    private func conditionState(of index: Int) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        let item = rules.items[occurrences[index].item]
        guard item.hasValidConditions else {
            return nil
        }
        guard !item.conditions.isEmpty else {
            return true
        }
        let outcomes = conditionResults[index].map(\.outcome)
        return item.definition["enableBehavior"] as? String == "any" ? PairCondition.any(outcomes) : PairCondition.all(outcomes)
    }

    private func result(
        of condition: PairEnableWhenRules.Condition,
        for index: Int
    ) -> QuestionnaireEnablement.Occurrence.ConditionResult {
        guard !rules.items[occurrences[index].item].isCyclic, let rule = condition.rule,
              let source = source(of: rule.question, from: index) else {
            return .init(outcome: nil, source: nil)
        }
        let withoutAnswers = PairCondition.test(rule.operation, expected: rule.expected, answers: [])
        guard reasons[source].isEnabled != false else {
            return .init(outcome: withoutAnswers, source: source)
        }
        let withAnswers = PairCondition.test(rule.operation, expected: rule.expected, answers: occurrences[source].answers)
        // While the question's own state is unknown, the outcome is known when it does not depend on that state.
        let isKnown = reasons[source].isEnabled == true || withAnswers == withoutAnswers
        return .init(outcome: isKnown ? withAnswers : nil, source: source)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairOccurrences {
    private mutating func place(_ items: [Int], responses: [FHIRJSONObject], in container: Container) {
        var found: [String: [(response: FHIRJSONObject, path: String)]] = [:]
        for (index, response) in responses.enumerated() {
            if let linkID = response["linkId"] as? String {
                found[linkID, default: []].append((response, "\(container.path)[\(index)]"))
            }
        }
        for itemIndex in items {
            let item = rules.items[itemIndex]
            guard let linkID = item.linkID else {
                continue
            }
            let entries = found[linkID] ?? []
            // Only a repeating group has several instances in one container; of a duplicated item, the first counts.
            let counted = item.type == "group" && item.repeats ? entries : Array(entries.prefix(1))
            let omittedPath = "\(container.path).\(linkID)"
            let instances: [(response: FHIRJSONObject?, path: String)] = counted.isEmpty
                ? [(nil, omittedPath)]
                : counted.map { ($0.response, $0.path) }
            for (repetition, instance) in instances.enumerated() {
                let answers = instance.response?["answer"] as? [FHIRJSONObject] ?? []
                let index = occurrences.count
                occurrences.append(Occurrence(
                    item: itemIndex,
                    parent: container.parent,
                    answerIndex: container.answerIndex,
                    repetition: repetition,
                    answers: Self.values(of: answers, for: item, readsComparators: rules.readsComparators),
                    isAnswered: !answers.isEmpty,
                    expressionPath: omittedPath,
                    responsePath: instance.response == nil ? nil : instance.path
                ))
                byItem[itemIndex, default: []].append(index)
                byPath[instance.path] = index
                placeChildren(of: item, instance: instance, answers: answers, parent: index)
            }
            for duplicate in entries.dropFirst(counted.count) {
                byPath[duplicate.path] = byPath[counted[0].path]
            }
        }
    }

    private mutating func placeChildren(
        of item: PairEnableWhenRules.Item,
        instance: (response: FHIRJSONObject?, path: String),
        answers: [FHIRJSONObject],
        parent: Int
    ) {
        guard !item.children.isEmpty else {
            return
        }
        if item.type == "group" {
            place(
                item.children,
                responses: instance.response?["item"] as? [FHIRJSONObject] ?? [],
                in: Container(parent: parent, answerIndex: nil, path: "\(instance.path).item")
            )
        } else if answers.isEmpty {
            place(item.children, responses: [], in: Container(parent: parent, answerIndex: 0, path: "\(instance.path).answer.item"))
        } else {
            for (answerIndex, answer) in answers.enumerated() {
                place(
                    item.children,
                    responses: answer["item"] as? [FHIRJSONObject] ?? [],
                    in: Container(parent: parent, answerIndex: answerIndex, path: "\(instance.path).answer[\(answerIndex)].item")
                )
            }
        }
    }
}
