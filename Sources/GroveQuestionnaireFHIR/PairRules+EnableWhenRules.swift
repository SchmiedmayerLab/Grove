//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire


/// A text as a key that equals only the same characters, as FHIR compares strings.
///
/// Swift strings are also equal when they are canonically equivalent, such as `é` and `e` with a combining accent.
struct ExactText: Hashable, Sendable {
    private let bytes: [UInt8]

    init(_ text: String) {
        bytes = Array(text.utf8)
    }
}


/// The items of a Questionnaire with the `enableWhen` conditions that can be evaluated, and the items that depend on
/// themselves.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairEnableWhenRules {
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
        /// `.unknown` when the condition cannot be evaluated.
        let node: EnablementRules.Node
        let problems: [QuestionnaireEnablement.Condition.Problem]
        var warnings: [QuestionnaireEnablement.Condition.Warning] = []
    }

    /// An `enableWhenExpression`, read once.
    enum EnableExpression {
        case text(String)
        /// The extension states no expression text; its shape is reported elsewhere.
        case malformed
    }

    struct Item {
        /// The FHIRPath of the item, such as `Questionnaire.item[0].item[1]`.
        let path: String
        let definition: FHIRJSONObject
        let linkID: String?
        let type: String
        let parent: Int?
        /// The `value[x]` members an answer can have; empty for an item without answers.
        let answerKeys: Set<String>
        /// The item's `enableWhenExpression`, if it has one.
        let expression: EnableExpression?
        var conditions: [Condition] = []
        var problems: [QuestionnaireEnablement.Item.Problem] = []
        var warnings: [QuestionnaireEnablement.Item.Warning] = []

        var repeats: Bool {
            PairRules.boolean(definition["repeats"]) == true
        }

        /// Whether the instances of the item are contexts of their own for the items beneath: those of a group, and
        /// the answers of a question.
        var formsRepeatContext: Bool {
            repeats && (type == "group" || !["display", ""].contains(type))
        }

        var hasExpression: Bool {
            expression != nil
        }

        /// Whether the conditions state how they decide the item's enablement.
        var hasValidConditions: Bool {
            !problems.contains { $0 != .conditionsAndExpression }
        }

        /// The item's own conditions, followed by what decides: the expression, or how the conditions combine.
        fileprivate var nodes: [EnablementRules.Node] {
            var nodes = conditions.map(\.node)
            if hasExpression {
                nodes.append(.expression)
            } else if !hasValidConditions {
                nodes.append(.unknown)
            } else if !conditions.isEmpty {
                let operands = Array(conditions.indices)
                nodes.append(definition["enableBehavior"] as? String == "any" ? .any(operands) : .all(operands))
            }
            return nodes
        }
    }

    private static let orderedKinds: Set<String> = ["Decimal", "Integer", "Date", "DateTime", "Time", "Quantity"]

    /// Every item in document order.
    private(set) var items: [Item] = []
    /// The conditions as the evaluation reads them.
    private(set) var compiled = EnablementRules(items: [])
    /// The `item` members that are no list, and the elements of one that are no object.
    private(set) var structureProblems: [QuestionnaireEnablement.StructureProblem] = []
    /// The item with each linkId that only one item uses.
    private var questions: [ExactText: Int] = [:]
    private var sharedLinkIDs: Set<ExactText> = []

    /// - parameter definitions: The Questionnaire's `item` elements. An element that is not a JSON object is left out.
    init(definitions: [Any]) {
        add(definitions, path: "Questionnaire", parent: nil)
        for index in items.indices {
            readConditions(of: index)
            readOptions(of: index)
        }
        compiled = EnablementRules(items: items.map { item in
            .init(
                kind: item.type == "group" ? .group : item.type == "display" ? .display : .question,
                parent: item.parent,
                nodes: item.nodes,
                conditionCount: item.conditions.count
            )
        })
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
                Set(item.answerKeys.map { String($0.dropFirst("value".count)) })
            }
        }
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
                parent: parent,
                answerKeys: PairRules.answerTypes(of: definition),
                expression: PairRules.extensions(definition, url: PairRules.URL.enableWhenExpression).first
                    .map { PairRules.expressionString(from: $0).map(EnableExpression.text) ?? .malformed }
            )
            items.append(item)
            if let linkID = item.linkID.map(ExactText.init), !sharedLinkIDs.contains(linkID), questions.updateValue(index, forKey: linkID) != nil {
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
        let question = linkID.flatMap { questions[ExactText($0)] }
        let kinds = question.flatMap { Self.conditionKinds(of: items[$0]) }
        if question == nil {
            let isShared = linkID.map { sharedLinkIDs.contains(ExactText($0)) } ?? false
            problems.append(isShared ? .questionAmbiguous : .questionUnknown)
        } else if kinds == nil {
            problems.append(.questionNotAnswerable)
        }
        let operation = (element["operator"] as? String).flatMap(EnablementOperator.init(rawValue:))
        if operation == nil {
            problems.append(.operatorUnknown)
        }
        let answers = element.filter { $0.key.hasPrefix("answer") }
        let answer = answers.count == 1 ? answers.first : nil
        let expected = answer.flatMap { EnablementValue(key: $0.key, value: $0.value) }
        if let operation, let answer, let expected {
            problems += self.problems(of: expected, kind: String(answer.key.dropFirst("answer".count)), operation: operation, kinds: kinds)
        } else if expected == nil {
            problems.append(.answerUnreadable)
        }
        var node = EnablementRules.Node.unknown
        if problems.isEmpty, let question, let operation, let expected {
            node = .comparison(question: question, operation, expected)
        }
        return Condition(
            linkID: linkID,
            operation: element["operator"] as? String,
            answerKey: answer?.key,
            question: question,
            node: node,
            problems: problems
        )
    }

    private func problems(
        of expected: EnablementValue,
        kind: String,
        operation: EnablementOperator,
        kinds: Set<String>? // swiftlint:disable:this discouraged_optional_collection
    ) -> [QuestionnaireEnablement.Condition.Problem] {
        guard operation != .exists else {
            return kind == "Boolean" ? [] : [.answerTypeMismatch]
        }
        var problems: [QuestionnaireEnablement.Condition.Problem] = []
        if let kinds, !kinds.contains(kind) {
            problems.append(.answerTypeMismatch)
        }
        if operation.isOrdered, !Self.orderedKinds.contains(kind) {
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
