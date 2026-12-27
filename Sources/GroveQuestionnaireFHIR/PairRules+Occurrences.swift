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
///
/// The response holds an instance of each Questionnaire item wherever the item can appear, also where the
/// response omits it: once in every instance of an enclosing group, and once beneath every answer of an
/// enclosing question that counts, or once if that question has no answer. A condition thereby reads the instance
/// a participant sees.
///
/// An item beneath a question is enabled only while the question has an answer, since a response nests it beneath one;
/// any answer counts, also one without a value. This decides before the item's own conditions or a dependency cycle.
/// The exception is a display beneath the question, such as its help text, which is shown with the question while its
/// own conditions hold.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairOccurrences {
    /// A response item and its path.
    private typealias Entry = (response: FHIRJSONObject, path: String)

    struct Occurrence {
        /// The index of the item in ``PairEnableWhenRules/items``.
        let item: Int
        let parent: Int?
        /// The position, among the answers of the enclosing question that count, of the one that holds the occurrence.
        let answerIndex: Int?
        /// The position among the instances of the item in one container.
        let repetition: Int
        /// The values of the answers that count.
        let answers: [EnablementValue]
        /// The paths of the answers that count.
        let answerPaths: [String]
        /// Whether the response item has an answer, also one that does not count.
        let isAnswered: Bool
        /// `<container path>.<linkId>`, the path an item's expressions are evaluated at.
        let expressionPath: String
        /// The path of the response item; `nil` where the response omits it.
        let responsePath: String?
        /// The index after the last occurrence beneath this one.
        var end = 0
    }

    /// An answer that counts.
    private struct CountedAnswer {
        let value: EnablementValue
        let path: String
        let answer: FHIRJSONObject
    }

    /// What a condition gives, the occurrence it reads and the paths of the answers it reads.
    private struct Result {
        let outcome: EnablementOutcome
        var source: Int?
        var answers: [String] = []
    }

    /// Where a level of items is placed.
    private struct Container {
        let parent: Int?
        let answerIndex: Int?
        let path: String
    }

    /// The most occurrences placed by default. A form a participant fills in stays far below it. A small response to a
    /// large Questionnaire can exceed it, since an item occurs once beneath each repetition or answer that encloses it.
    static let defaultMaximum = 100_000
    /// The most condition results kept. An item with many conditions beneath a repeating question exceeds it far below
    /// ``defaultMaximum``.
    static let maximumConditionResults = 100_000

    private(set) var occurrences: [Occurrence] = []
    private var byItem: [Int: [Int]] = [:]
    /// The occurrence at each response item path, and at ``omittedPath(of:in:)`` for an item the response omits.
    private(set) var byPath: [ExactText: Int] = [:]
    /// The outcome of each occurrence's own core `enableWhen`.
    private(set) var conditionStates: [EnablementOutcome] = []
    /// The outcome of each of an occurrence's conditions, and the occurrence of the question it reads.
    ///
    /// The conditions of an item that depends on itself, and those that cannot be evaluated, read no occurrence.
    /// Empty unless the results are kept.
    private(set) var conditionResults: [[QuestionnaireEnablement.Occurrence.ConditionResult]] = []
    /// What decides whether each occurrence is enabled, by its enclosing items and its own enablement.
    private(set) var reasons: [QuestionnaireEnablement.Occurrence.Reason] = []
    /// Why parts of the response do not count.
    private(set) var answerProblems: [QuestionnaireEnablement.AnswerProblem] = []
    /// Whether placing stopped at `maximumOccurrences`, or the results to keep exceed ``maximumConditionResults``.
    private(set) var isTruncated = false
    private var evaluated: [Bool] = []
    let rules: PairEnableWhenRules
    private let maximumOccurrences: Int
    private let keepsConditionResults: Bool
    private let expressionEnablement: (FHIRJSONObject, String) -> Bool? // swiftlint:disable:this discouraged_optional_boolean

    /// - parameters:
    ///   - maximumOccurrences: The most occurrences placed; beyond it, nothing is evaluated and `isTruncated` is set.
    ///   - keepsConditionResults: Whether ``conditionResults`` is filled, which only a report of the conditions needs.
    ///   - expressionEnablement: The outcome of an item definition's `enableWhenExpression` at a path,
    ///     `nil` when it cannot be evaluated.
    init(
        rules: PairEnableWhenRules,
        response: FHIRJSONObject,
        maximumOccurrences: Int = Self.defaultMaximum,
        keepsConditionResults: Bool = false,
        expressionEnablement: @escaping (FHIRJSONObject, String) -> Bool? // swiftlint:disable:this discouraged_optional_boolean
    ) {
        self.expressionEnablement = expressionEnablement
        self.rules = rules
        self.maximumOccurrences = maximumOccurrences
        self.keepsConditionResults = keepsConditionResults
        place(
            rules.roots,
            responses: response["item"] as? [Any] ?? [],
            in: Container(parent: nil, answerIndex: nil, path: "QuestionnaireResponse.item")
        )
        if keepsConditionResults, !isTruncated {
            let results = occurrences.reduce(0) { $0 + rules.items[$1.item].conditions.count }
            isTruncated = results > Self.maximumConditionResults
        }
        guard !isTruncated else {
            return
        }
        conditionStates = Array(repeating: .unknown, count: occurrences.count)
        conditionResults = Array(repeating: [], count: keepsConditionResults ? occurrences.count : 0)
        reasons = Array(repeating: .dependencyCycle, count: occurrences.count)
        evaluated = Array(repeating: false, count: occurrences.count)
        for index in occurrences.indices {
            evaluate(index)
        }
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

    /// How many of the ascending `indices` are less than `bound`.
    private static func count(of indices: [Int], before bound: Int) -> Int {
        var range = indices.startIndex..<indices.endIndex
        while !range.isEmpty {
            let middle = range.lowerBound + range.count / 2
            range = indices[middle] < bound ? (middle + 1)..<range.upperBound : range.lowerBound..<middle
        }
        return range.lowerBound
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
        // The occurrences beneath an item directly follow it.
        let preceding = Self.count(of: candidates, before: occurrence)
        let following = Self.count(of: candidates, before: occurrences[occurrence].end)
        return preceding > 0 ? candidates[preceding - 1] : following < candidates.count ? candidates[following] : nil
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
        let own = ownReason(for: index)
        guard let parent = occurrence.parent else {
            return own
        }
        let enclosing = reasons[parent].isEnabled
        if enclosing == false {
            return .ancestorDisabled
        }
        let question = rules.items[occurrences[parent].item]
        if question.type != "group", !occurrences[parent].isAnswered, rules.items[occurrence.item].type != "display" {
            return .parentUnanswered
        }
        return enclosing == nil && own.isEnabled == true ? .ancestorUnknown : own
    }

    /// What decides the occurrence's own enablement, apart from its enclosing items.
    private mutating func ownReason(for index: Int) -> QuestionnaireEnablement.Occurrence.Reason {
        let occurrence = occurrences[index]
        let item = rules.items[occurrence.item]
        let results = item.conditions.map { result(of: $0, for: index) }
        if keepsConditionResults {
            conditionResults[index] = results.map { .init(outcome: $0.outcome.holds, source: $0.source, answers: $0.answers) }
        }
        guard !item.isCyclic else {
            return .dependencyCycle
        }
        let condition = conditionState(of: item, outcomes: results.map(\.outcome))
        conditionStates[index] = condition
        if item.hasExpression {
            return switch expressionEnablement(item.definition, occurrence.expressionPath) {
            case .some(true): .conditionsMet
            case .some(false): .conditionsNotMet
            case .none: .expressionUnknown
            }
        }
        return switch condition {
        case .met: item.conditions.isEmpty ? .unconditional : .conditionsMet
        case .notMet: .conditionsNotMet
        case .unknown: .conditionUnknown
        }
    }

    /// The outcome of an occurrence's core `enableWhen`. The answers of a disabled question count as absent.
    private func conditionState(
        of item: PairEnableWhenRules.Item,
        outcomes: [EnablementOutcome]
    ) -> EnablementOutcome {
        guard item.hasValidConditions else {
            return .unknown
        }
        guard !item.conditions.isEmpty else {
            return .met
        }
        return item.definition["enableBehavior"] as? String == "any" ? .any(outcomes) : .all(outcomes)
    }

    private func result(
        of condition: PairEnableWhenRules.Condition,
        for index: Int
    ) -> Result {
        guard !rules.items[occurrences[index].item].isCyclic, let rule = condition.rule,
              let source = source(of: rule.question, from: index) else {
            return Result(outcome: .unknown)
        }
        let withoutAnswers = EnablementValue.test(rule.operation, expected: rule.expected, answers: [])
        guard reasons[source].isEnabled != false else {
            return Result(outcome: withoutAnswers, source: source)
        }
        let withAnswers = EnablementValue.test(rule.operation, expected: rule.expected, answers: occurrences[source].answers)
        // While the question's own state is unknown, the outcome is known when it does not depend on that state.
        let isKnown = reasons[source].isEnabled == true || withAnswers == withoutAnswers
        return Result(outcome: isKnown ? withAnswers : .unknown, source: source, answers: occurrences[source].answerPaths)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairOccurrences {
    /// Whether `value` is a valid FHIR value of the type `key` names, as far as enableWhen reads it.
    private static func isValid(_ value: Any, key: String) -> Bool {
        switch key {
        case "valueAttachment":
            return value is FHIRJSONObject
        case "valueInteger":
            return EnablementValue(key: key, value: value) != nil && PairRules.integer(value).flatMap { Int32(exactly: $0) } != nil
        default:
            return EnablementValue(key: key, value: value) != nil
        }
    }

    private mutating func report(_ kind: QuestionnaireEnablement.AnswerProblem.Kind, at path: String) {
        answerProblems.append(.init(path: path, kind: kind))
    }

    /// Reports the items beneath an answer that does not count, which are not evaluated.
    private mutating func reportItems(beneath answer: FHIRJSONObject, at path: String) {
        if (answer["item"] as? [Any])?.isEmpty == false {
            report(.itemsNotEvaluated, at: "\(path).item[0]")
        }
    }

    private mutating func place(_ items: [Int], responses: [Any], in container: Container) {
        guard !isTruncated else {
            return
        }
        let linkIDs = Set(items.compactMap { rules.items[$0].linkID.map(ExactText.init) })
        var found: [ExactText: [Entry]] = [:]
        for (index, element) in responses.enumerated() {
            let path = "\(container.path)[\(index)]"
            let response = element as? FHIRJSONObject ?? [:]
            guard let linkID = (response["linkId"] as? String).map(ExactText.init), linkIDs.contains(linkID) else {
                report(.itemUnknown, at: path)
                continue
            }
            found[linkID, default: []].append((response, path))
        }
        for itemIndex in items {
            guard !isTruncated else {
                return
            }
            guard let linkID = rules.items[itemIndex].linkID else {
                continue
            }
            place(itemIndex, linkID: linkID, entries: found[ExactText(linkID)] ?? [], in: container)
        }
    }

    private mutating func place(_ itemIndex: Int, linkID: String, entries: [Entry], in container: Container) {
        let item = rules.items[itemIndex]
        // Only a repeating group has several instances in one container; of a duplicated item, the first counts.
        let counted = item.type == "group" && item.repeats ? entries : Array(entries.prefix(1))
        let omittedPath = Self.omittedPath(of: linkID, in: container.path)
        let instances: [Entry?] = counted.isEmpty ? [nil] : counted
        for (repetition, instance) in instances.enumerated() {
            guard occurrences.count < maximumOccurrences else {
                isTruncated = true
                return
            }
            let answers = instance.map { countedAnswers(of: $0, for: item) } ?? []
            let index = occurrences.count
            occurrences.append(Occurrence(
                item: itemIndex,
                parent: container.parent,
                answerIndex: container.answerIndex,
                repetition: repetition,
                answers: answers.map(\.value),
                answerPaths: answers.map(\.path),
                isAnswered: (instance?.response["answer"] as? [Any])?.isEmpty == false,
                expressionPath: "\(container.path).\(linkID)",
                responsePath: instance?.path
            ))
            byItem[itemIndex, default: []].append(index)
            byPath[ExactText(instance?.path ?? omittedPath)] = index
            placeChildren(of: item, instance: instance, path: instance?.path ?? omittedPath, answers: answers, parent: index)
            guard !isTruncated else {
                return
            }
            occurrences[index].end = occurrences.count
        }
        for duplicate in entries.dropFirst(counted.count) {
            report(item.type == "group" ? .instanceRepeated : .itemDuplicate, at: duplicate.path)
            for (position, answer) in (duplicate.response["answer"] as? [Any] ?? []).enumerated() {
                reportItems(beneath: answer as? FHIRJSONObject ?? [:], at: "\(duplicate.path).answer[\(position)]")
            }
            byPath[ExactText(duplicate.path)] = byPath[ExactText(counted[0].path)]
        }
    }

    /// The answers of the response item that count, reporting each that does not.
    ///
    /// An answer counts when it states one value of a type the item's answers have; of a question that does not
    /// repeat, only the first does. A value that is not valid FHIR still counts, as one no condition can compare.
    private mutating func countedAnswers(
        of instance: Entry,
        for item: PairEnableWhenRules.Item
    ) -> [CountedAnswer] {
        let answers = instance.response["answer"] as? [Any] ?? []
        if item.type == "group" {
            if !answers.isEmpty {
                report(.answerOnGroup, at: "\(instance.path).answer[0]")
            }
            return []
        }
        if (instance.response["item"] as? [Any])?.isEmpty == false {
            report(.itemsOutsideAnswer, at: "\(instance.path).item[0]")
        }
        let keys = PairRules.answerTypes(of: item.definition)
        var counted: [CountedAnswer] = []
        for (position, element) in answers.enumerated() {
            let path = "\(instance.path).answer[\(position)]"
            let answer = element as? FHIRJSONObject ?? [:]
            let values = answer.filter { $0.key.hasPrefix("value") }
            guard !keys.isEmpty else {
                report(.notAnswerable, at: path)
                reportItems(beneath: answer, at: path)
                continue
            }
            guard values.count == 1, let value = values.first else {
                report(.valueCount, at: path)
                reportItems(beneath: answer, at: path)
                continue
            }
            guard keys.contains(value.key) else {
                report(.answerType, at: "\(path).\(value.key)")
                reportItems(beneath: answer, at: path)
                continue
            }
            guard item.repeats || counted.isEmpty else {
                report(.answerRepeated, at: path)
                reportItems(beneath: answer, at: path)
                continue
            }
            let isValid = Self.isValid(value.value, key: value.key)
            if !isValid {
                report(.valueInvalid, at: "\(path).\(value.key)")
            }
            // An uncomparable answer is still present. Dropping it would make `!=` behave like an unanswered item.
            let comparable = isValid ? EnablementValue(key: value.key, value: value.value) : nil
            counted.append(CountedAnswer(value: comparable ?? .other, path: path, answer: answer))
        }
        return counted
    }

    private mutating func placeChildren(
        of item: PairEnableWhenRules.Item,
        instance: Entry?,
        path: String,
        answers: [CountedAnswer],
        parent: Int
    ) {
        if item.type == "group" {
            place(
                item.children,
                responses: instance?.response["item"] as? [Any] ?? [],
                in: Container(parent: parent, answerIndex: nil, path: "\(path).item")
            )
            return
        }
        guard !answers.isEmpty else {
            place(item.children, responses: [], in: Container(parent: parent, answerIndex: 0, path: "\(path).answer.item"))
            return
        }
        for (answerIndex, answer) in answers.enumerated() {
            guard !isTruncated else {
                return
            }
            place(
                item.children,
                responses: answer.answer["item"] as? [Any] ?? [],
                in: Container(parent: parent, answerIndex: answerIndex, path: "\(answer.path).item")
            )
        }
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
