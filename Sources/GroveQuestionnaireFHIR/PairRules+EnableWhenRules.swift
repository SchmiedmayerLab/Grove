//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// The items of a Questionnaire with the `enableWhen` conditions that can be evaluated, and the items that depend on
/// themselves.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairEnableWhenRules {
    /// One condition that can be evaluated.
    struct Rule {
        /// The index of the question's item.
        let question: Int
        let operation: String
        let expected: PairCondition
    }

    struct Condition {
        /// The `question` as written.
        let linkID: String?
        /// The `operator` as written.
        let operation: String?
        /// The `answer[x]` member, if the condition states exactly one.
        let answerKey: String?
        /// The index of the item the condition names, also when the condition cannot be evaluated; `nil` when no item,
        /// or more than one, has the linkId.
        let question: Int?
        /// `nil` when the condition cannot be evaluated.
        let rule: Rule?
        let problems: [QuestionnaireEnablement.Condition.Problem]
        var warnings: [QuestionnaireEnablement.Condition.Warning] = []
    }

    struct Item {
        /// The FHIRPath of the item, such as `Questionnaire.item[0].item[1]`.
        let path: String
        let definition: FHIRJSONObject
        let linkID: String?
        let type: String
        let parent: Int?
        var children: [Int] = []
        var conditions: [Condition] = []
        var problems: [QuestionnaireEnablement.Item.Problem] = []
        var warnings: [QuestionnaireEnablement.Item.Warning] = []
        /// Whether the item's enablement depends on itself, through conditions or enclosing items.
        var isCyclic = false

        var repeats: Bool {
            definition["repeats"] as? Bool == true
        }

        /// Whether the instances of the item are contexts of their own for the items beneath: those of a group, and
        /// the answers of a question.
        var formsRepeatContext: Bool {
            repeats && (type == "group" || !["display", ""].contains(type))
        }

        var hasExpression: Bool {
            !PairRules.extensions(definition, url: PairRules.URL.enableWhenExpression).isEmpty
        }

        /// Whether the conditions state how they decide the item's enablement.
        var hasValidConditions: Bool {
            !problems.contains { $0 != .conditionsAndExpression }
        }
    }

    private static let operators: Set<String> = ["exists", "=", "!=", ">", "<", ">=", "<="]
    private static let orderedKinds: Set<String> = ["Decimal", "Integer", "Date", "DateTime", "Time", "Quantity"]

    /// Every item in document order.
    private(set) var items: [Item] = []
    /// The items without an enclosing item.
    private(set) var roots: [Int] = []
    /// The items of each dependency cycle, in document order.
    private(set) var cycles: [[Int]] = []
    /// The `item` members that are no list, and the elements of one that are no object.
    private(set) var structureProblems: [QuestionnaireEnablement.StructureProblem] = []
    /// The item with each linkId that only one item uses.
    private var questions: [String: Int] = [:]
    private var sharedLinkIDs: Set<String> = []

    /// - parameter definitions: The Questionnaire's `item` elements. An element that is not a JSON object is left out.
    init(definitions: [Any]) {
        add(definitions, path: "Questionnaire", parent: nil)
        for index in items.indices {
            readConditions(of: index)
            readOptions(of: index)
        }
        findCycles()
    }

    /// Reads the items of `questionnaire`, recording an `item` member that is no list.
    init(questionnaire: FHIRJSONObject) {
        let definitions = questionnaire["item"] as? [Any]
        self.init(definitions: definitions ?? [])
        if questionnaire["item"] != nil, definitions == nil {
            structureProblems.insert(.init(path: "Questionnaire.item", kind: .itemsNotList), at: 0)
        }
    }

    /// The `answer[x]` types a condition other than `exists` compares with the answers of `item`;
    /// `nil` for an item without answers.
    ///
    /// They are the types of its answers. Decimals and integers compare with each other. A URL and an attachment
    /// only support `exists`.
    private static func conditionKinds(of item: Item) -> Set<String>? { // swiftlint:disable:this discouraged_optional_collection
        switch item.type {
        case "decimal", "integer":
            ["Decimal", "Integer"]
        case "url", "attachment":
            []
        default:
            PairRules.answerTypes[item.type].map { _ in
                Set(PairRules.answerTypes(of: item.definition).map { String($0.dropFirst("value".count)) })
            }
        }
    }

    /// Whether each item can be reached from `start` in one or more steps.
    private static func reachable(from start: Int, through edges: [[Int]]) -> [Bool] {
        var visited = Array(repeating: false, count: edges.count)
        var pending = edges[start]
        while let next = pending.popLast() {
            guard !visited[next] else {
                continue
            }
            visited[next] = true
            pending += edges[next]
        }
        return visited
    }

    private mutating func add(_ definitions: [Any], path: String, parent: Int?) {
        for (position, element) in definitions.enumerated() {
            guard let definition = element as? FHIRJSONObject else {
                structureProblems.append(.init(path: "\(path).item[\(position)]", kind: .itemNotObject))
                continue
            }
            let index = items.count
            let item = Item(
                path: "\(path).item[\(position)]",
                definition: definition,
                linkID: definition["linkId"] as? String,
                type: definition["type"] as? String ?? "",
                parent: parent
            )
            items.append(item)
            if let parent {
                items[parent].children.append(index)
            } else {
                roots.append(index)
            }
            if let linkID = item.linkID, !sharedLinkIDs.contains(linkID), questions.updateValue(index, forKey: linkID) != nil {
                questions.removeValue(forKey: linkID)
                sharedLinkIDs.insert(linkID)
            }
            let children = definition["item"] as? [Any]
            if definition["item"] != nil, children == nil {
                structureProblems.append(.init(path: "\(item.path).item", kind: .itemsNotList))
            }
            add(children ?? [], path: item.path, parent: index)
        }
    }

    /// Reads the item's conditions, and why its enablement or one of them cannot be evaluated.
    ///
    /// An item with several conditions must state `enableBehavior` as `all` or `any`.
    private mutating func readConditions(of index: Int) {
        let definition = items[index].definition
        let conditions = definition["enableWhen"] as? [Any]
        if definition["enableWhen"] != nil, conditions == nil {
            items[index].problems.append(.conditionsUnreadable)
        }
        items[index].conditions = (conditions ?? []).map { element in
            var condition = condition(element as? FHIRJSONObject ?? [:])
            condition.warnings = warnings(of: condition, element: element as? FHIRJSONObject ?? [:], at: index)
            return condition
        }
        if let behavior = definition["enableBehavior"] {
            if !["all", "any"].contains(behavior as? String) {
                items[index].problems.append(.behaviorUnknown)
            }
        } else if items[index].conditions.count > 1 {
            items[index].problems.append(.behaviorMissing)
        }
        if !items[index].conditions.isEmpty, items[index].hasExpression {
            items[index].problems.append(.conditionsAndExpression)
        }
    }

    /// A condition cannot be evaluated when it names no item, an item that several items share the linkId of,
    /// or an item without answers; when its operator is not an R4 operator; or when its answer is missing,
    /// incomplete, of a type the question's answers do not have, or without an order for an ordered operator.
    private func condition(_ element: FHIRJSONObject) -> Condition {
        var problems: [QuestionnaireEnablement.Condition.Problem] = []
        let linkID = element["question"] as? String
        let question = linkID.flatMap { questions[$0] }
        let kinds = question.flatMap { Self.conditionKinds(of: items[$0]) }
        if question == nil {
            let isShared = linkID.map { sharedLinkIDs.contains($0) } ?? false
            problems.append(isShared ? .questionAmbiguous : .questionUnknown)
        } else if kinds == nil {
            problems.append(.questionNotAnswerable)
        }
        let operation = (element["operator"] as? String).flatMap { Self.operators.contains($0) ? $0 : nil }
        if operation == nil {
            problems.append(.operatorUnknown)
        }
        let answers = element.filter { $0.key.hasPrefix("answer") }
        let answer = answers.count == 1 ? answers.first : nil
        let expected = answer.flatMap { PairCondition(key: $0.key, value: $0.value) }
        if let operation, let answer, let expected {
            problems += self.problems(of: expected, kind: String(answer.key.dropFirst("answer".count)), operation: operation, kinds: kinds)
        } else if expected == nil {
            problems.append(.answerUnreadable)
        }
        var rule: Rule?
        if problems.isEmpty, let question, let operation, let expected {
            rule = Rule(question: question, operation: operation, expected: expected)
        }
        return Condition(
            linkID: linkID,
            operation: element["operator"] as? String,
            answerKey: answer?.key,
            question: question,
            rule: rule,
            problems: problems
        )
    }

    private func problems(
        of expected: PairCondition,
        kind: String,
        operation: String,
        kinds: Set<String>? // swiftlint:disable:this discouraged_optional_collection
    ) -> [QuestionnaireEnablement.Condition.Problem] {
        guard operation != "exists" else {
            return kind == "Boolean" ? [] : [.answerTypeMismatch]
        }
        var problems: [QuestionnaireEnablement.Condition.Problem] = []
        if let kinds, !kinds.contains(kind) {
            problems.append(.answerTypeMismatch)
        }
        if !["=", "!="].contains(operation), !Self.orderedKinds.contains(kind) {
            problems.append(.answerUnordered)
        }
        switch expected {
        case .coding(_, nil), .reference(nil):
            problems.append(.answerIncomplete)
        case .quantity(let quantity):
            if quantity.value == nil {
                problems.append(.answerIncomplete)
            }
            if quantity.isPartlyCoded {
                problems.append(.answerUnitWithoutSystem)
            }
            if quantity.hasComparator {
                problems.append(.answerWithComparator)
            }
        default:
            break
        }
        return problems
    }

    /// Finds the items that depend on themselves. Conditions that cannot be evaluated never close a cycle.
    private mutating func findCycles() {
        let dependencies = items.map { item in
            item.conditions.compactMap { $0.rule?.question } + (item.parent.map { [$0] } ?? [])
        }
        var dependents = Array(repeating: [Int](), count: items.count)
        for (index, sources) in dependencies.enumerated() {
            for source in sources {
                dependents[source].append(index)
            }
        }
        for index in items.indices where !items[index].isCyclic {
            let sources = Self.reachable(from: index, through: dependencies)
            guard sources[index] else {
                continue
            }
            let gated = Self.reachable(from: index, through: dependents)
            let members = items.indices.filter { sources[$0] && gated[$0] }
            for member in members {
                items[member].isCyclic = true
            }
            cycles.append(members)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairEnableWhenRules {
    /// Warns about a coding without a system, and about a question the condition can read in another repeat context.
    func warnings(
        of condition: Condition,
        element: FHIRJSONObject,
        at index: Int
    ) -> [QuestionnaireEnablement.Condition.Warning] {
        var warnings: [QuestionnaireEnablement.Condition.Warning] = []
        if let coding = element["answerCoding"] as? FHIRJSONObject, coding["system"] == nil {
            warnings.append(.codingWithoutSystem)
        }
        if let question = condition.question, let context = repeatContext(of: index, question: question) {
            warnings.append(context)
        }
        return warnings
    }

    /// Whether the condition can read another instance of its question: one in a repeat context outside the gated
    /// item's, or one that follows the gated item inside a shared repeat context.
    private func repeatContext(of index: Int, question: Int) -> QuestionnaireEnablement.Condition.Warning? {
        let gatedAncestors = ancestors(of: index)
        let questionAncestors = ancestors(of: question)
        guard question != index, !gatedAncestors.contains(question), !questionAncestors.contains(index) else {
            return nil
        }
        let shared = Set(gatedAncestors + [index])
        if questionAncestors.prefix(while: { !shared.contains($0) }).contains(where: { items[$0].formsRepeatContext }) {
            return .questionRepeatsOutsideContext
        }
        // Items are stored in document order, so a larger index follows the gated item.
        if question > index, questionAncestors.contains(where: { shared.contains($0) && items[$0].formsRepeatContext }) {
            return .questionFollowsInRepeatContext
        }
        return nil
    }

    /// The enclosing items, nearest first.
    private func ancestors(of index: Int) -> [Int] {
        var ancestors: [Int] = []
        var parent = items[index].parent
        while let current = parent {
            ancestors.append(current)
            parent = items[current].parent
        }
        return ancestors
    }

    /// Warns about each `answerOption` coding without a system, which matches only conditions without one.
    mutating func readOptions(of index: Int) {
        for (position, option) in (items[index].definition["answerOption"] as? [Any] ?? []).enumerated() {
            if let coding = (option as? FHIRJSONObject)?["valueCoding"] as? FHIRJSONObject, coding["system"] == nil {
                items[index].warnings.append(.optionCodingWithoutSystem(option: position))
            }
        }
    }
}
