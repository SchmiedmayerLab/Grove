//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


@available(iOS 18, macOS 15, watchOS 11, *)
private struct FormRulesBuilder {
    /// A task id by its UTF-8 bytes, so that two ids that differ only in their Unicode normalization stay two.
    struct TaskKey: Hashable {
        let bytes: [UInt8]

        init(_ id: String) {
            bytes = Array(id.utf8)
        }
    }

    private(set) var items: [FormEnablementRules.Item] = []
    private(set) var isFollowUp: [Bool] = []
    private(set) var tests: [(test: FormEnablementRules.Test, isNegated: Bool)] = []
    private(set) var hasExpressions = false
    private var parents: [Int?] = []
    private var conditions: [Questionnaire.Condition] = []
    private var tasks: [TaskKey: Int] = [:]

    mutating func add(_ section: Questionnaire.Section) {
        var parent: Int?
        if section.fhirGroupId != nil || section.enabledCondition != Questionnaire.Condition.none {
            parent = append(.page(section), condition: section.enabledCondition, parent: nil, isFollowUp: false)
        }
        add(section.tasks, parent: parent, isFollowUp: false)
    }

    private mutating func add(_ tasks: [Questionnaire.Task], parent: Int?, isFollowUp: Bool) {
        guard !tasks.isEmpty else {
            return
        }
        let byParent = Dictionary(grouping: tasks, by: \.parentTaskId)
        add(byParent[nil, default: []][...], depth: 0, parent: parent, isFollowUp: isFollowUp, byParent: byParent)
    }

    /// Adds sibling tasks whose first `depth` groups are already added, as ``Questionnaire/Section`` exports them.
    private mutating func add(
        _ siblings: ArraySlice<Questionnaire.Task>,
        depth: Int,
        parent: Int?,
        isFollowUp: Bool,
        byParent: [Questionnaire.Task.ID?: [Questionnaire.Task]]
    ) {
        var remaining = siblings
        while let task = remaining.first {
            guard task.groupPath.count > depth else {
                remaining.removeFirst()
                let index = append(.task(task), condition: task.enabledCondition, parent: parent, isFollowUp: isFollowUp)
                if tasks[TaskKey(task.id)] == nil {
                    tasks[TaskKey(task.id)] = index
                }
                add(task.kind.followUpTasks, parent: index, isFollowUp: true)
                let nested = byParent[task.id, default: []]
                add(nested[...], depth: task.groupPath.count, parent: index, isFollowUp: isFollowUp, byParent: byParent)
                continue
            }
            let group = task.groupPath[depth]
            let members = remaining.prefix { $0.groupPath.count > depth && $0.groupPath[depth].id == group.id }
            remaining.removeFirst(members.count)
            let index = append(.group(group), condition: group.condition, parent: parent, isFollowUp: isFollowUp)
            add(members, depth: depth + 1, parent: index, isFollowUp: isFollowUp, byParent: byParent)
        }
    }

    private mutating func append(
        _ item: FormEnablementRules.Item,
        condition: Questionnaire.Condition,
        parent: Int?,
        isFollowUp: Bool
    ) -> Int {
        items.append(item)
        conditions.append(condition)
        parents.append(parent)
        self.isFollowUp.append(isFollowUp)
        return items.count - 1
    }

    /// The items with their conditions, once every task they can reference is known. Constant branches are simplified away
    /// first, so a branch that can never matter adds no dependency.
    mutating func compileConditions() -> [EnablementRules.Item] {
        var compiled: [EnablementRules.Item] = []
        for index in items.indices {
            var nodes: [EnablementRules.Node] = []
            let condition = conditions[index].simplified()
            if case .all(let conditions) = condition, conditions.isEmpty {} else {
                compile(condition, isNegated: false, into: &nodes)
            }
            var kind = EnablementRules.Kind.group
            if case .task(let task) = items[index] {
                kind = if case .instructional = task.kind.variant { .display } else { .question }
            }
            compiled.append(EnablementRules.Item(kind: kind, parent: parents[index], nodes: nodes, conditionCount: nodes.count))
        }
        return compiled
    }

    /// Appends the nodes of a condition, or of its negation, and returns the position of the node that decides it.
    ///
    /// A negation moves inwards until it reaches a comparison, which states the opposite where an operator can, or is
    /// negated as a test of the form.
    @discardableResult
    private mutating func compile(
        _ condition: Questionnaire.Condition,
        isNegated: Bool,
        into nodes: inout [EnablementRules.Node]
    ) -> Int {
        let node: EnablementRules.Node
        switch condition {
        case .not(let inner):
            return compile(inner, isNegated: !isNegated, into: &nodes)
        case .all(let conditions):
            let operands = conditions.map { compile($0, isNegated: isNegated, into: &nodes) }
            node = isNegated ? .any(operands) : .all(operands)
        case .any(let conditions):
            let operands = conditions.map { compile($0, isNegated: isNegated, into: &nodes) }
            node = isNegated ? .all(operands) : .any(operands)
        case .hasResponse(let taskId):
            node = tasks[TaskKey(taskId)].map { .comparison(question: $0, .exists, .boolean(!isNegated)) } ?? .unknown
        case .isMissingResponse(let taskId):
            if let question = tasks[TaskKey(taskId)], case .task(let task) = items[question] {
                // An optional or hidden question is never missing.
                node = task.isOptional || task.isHidden ? (isNegated ? .all([]) : .any([])) : test(.missingResponse, question, isNegated)
            } else {
                node = .unknown
            }
        case let .responseValueComparison(taskId, operation, value):
            node = comparison(taskId, operation, value, isNegated: isNegated)
        case .expression(let expression):
            hasExpressions = true
            node = test(.expression(expression), nil, isNegated)
        }
        nodes.append(node)
        return nodes.count - 1
    }

    /// A comparison that no value of the question's answers can decide is unknown and adds no dependency.
    private mutating func comparison(
        _ taskId: Questionnaire.Task.ID,
        _ operation: Questionnaire.Condition.ComparisonOperator,
        _ value: Questionnaire.Condition.Value,
        isNegated: Bool
    ) -> EnablementRules.Node {
        guard let question = tasks[TaskKey(taskId)], case .task(let task) = items[question] else {
            return .unknown
        }
        if case .custom = task.kind.variant {
            return test(.kindComparison(operation, value), question, isNegated)
        }
        let operation = EnablementOperator(operation)
        guard let expected = EnablementValue(value, comparedWithAnswersOf: task), expected.hasOrder || !operation.isOrdered else {
            return .unknown
        }
        switch (operation, isNegated) {
        case (_, false): return .comparison(question: question, operation, expected)
        case (.equal, true): return .comparison(question: question, .notEqual, expected)
        case (.notEqual, true): return .comparison(question: question, .equal, expected)
        default: return test(.comparison(operation, expected), question, true)
        }
    }

    private mutating func test(_ test: FormEnablementRules.Test, _ question: Int?, _ isNegated: Bool) -> EnablementRules.Node {
        tests.append((test, isNegated))
        return .test(question: question, key: tests.count - 1)
    }
}


/// The items of a form and their conditions as rules of the shared evaluator.
///
/// An item is a section that is a FHIR group, a group of a task's ``Questionnaire/Task/groupPath``, or a task. The items
/// beneath a task are its follow-up tasks, stored once for each selected option, and the tasks whose
/// ``Questionnaire/Task/parentTaskId`` it is, stored next to it. Each item keeps the condition it states.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FormEnablementRules {
    enum Item {
        case page(Questionnaire.Section)
        case group(Questionnaire.Task.Group)
        case task(Questionnaire.Task)

        var id: String {
            switch self {
            case .page(let section): section.fhirGroupId ?? section.id
            case .group(let group): group.id
            case .task(let task): task.id
            }
        }

        var title: Questionnaire.LocalizedText {
            switch self {
            case .page(let section): section.title
            case .group(let group): group.title
            case .task(let task): task.title
            }
        }
    }

    /// A test the form makes itself, where the shared comparisons do not suffice.
    enum Test {
        /// A comparison that a custom question kind makes.
        case kindComparison(Questionnaire.Condition.ComparisonOperator, Questionnaire.Condition.Value)
        /// A comparison whose negation no operator states.
        case comparison(EnablementOperator, EnablementValue)
        /// Whether a required question that is not hidden has no answer.
        case missingResponse
        case expression(String)
    }

    let rules: EnablementRules
    let items: [Item]
    /// Whether each item is stored in the container of an option of the task enclosing it.
    let isFollowUp: [Bool]
    /// The tests by their key, with whether their outcome is negated.
    let tests: [(test: Test, isNegated: Bool)]
    let hasExpressions: Bool

    init(_ questionnaire: Questionnaire) {
        var builder = FormRulesBuilder()
        for section in questionnaire.sections {
            builder.add(section)
        }
        let ruleItems = builder.compileConditions()
        rules = EnablementRules(items: ruleItems)
        items = builder.items
        isFollowUp = builder.isFollowUp
        tests = builder.tests
        hasExpressions = builder.hasExpressions
    }
}
