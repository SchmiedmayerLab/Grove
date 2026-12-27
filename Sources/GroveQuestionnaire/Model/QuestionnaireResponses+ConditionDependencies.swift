//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// The dependencies between the enablement of tasks and groups, as the pair rules derive them to find cycles.
@available(iOS 18, macOS 15, watchOS 11, *)
enum ConditionDependencies {
    typealias Comparison = (operator: Questionnaire.Condition.ComparisonOperator, value: Questionnaire.Condition.Value)

    enum Node: Hashable {
        case task(Questionnaire.Task.ID)
        case group(Questionnaire.Task.Group.ID)
    }

    /// The tasks and groups whose enablement depends on itself, through the tasks their conditions reference,
    /// the groups enclosing a task, and the choice task a follow-up task belongs to.
    ///
    /// As in the pair rules, a condition that cannot be evaluated, such as one with a value of a type the
    /// referenced question's answers do not have, never closes a cycle.
    static func cyclicNodes(of tasks: [Questionnaire.Task]) -> Set<Node> {
        var tasksById: [Questionnaire.Task.ID: Questionnaire.Task] = [:]
        var pending = tasks.map { (task: $0, enclosing: Node?.none) }
        var all: [(task: Questionnaire.Task, enclosing: Node?)] = []
        while let entry = pending.popLast() {
            tasksById[entry.task.id] = entry.task
            all.append(entry)
            pending += entry.task.kind.followUpTasks.map { ($0, Node.task(entry.task.id)) }
        }
        // As the export writes it, without the branches that can never matter: those close no cycle either.
        func evaluableReferences(in condition: Questionnaire.Condition) -> [Node] {
            references(in: condition.simplified()) { taskId, comparison in
                tasksById[taskId].map { isEvaluable(comparison, on: $0) } ?? false
            }.map(Node.task)
        }
        var dependencies: [Node: Set<Node>] = [:]
        for (task, enclosing) in all {
            var outer = enclosing
            for group in task.groupPath {
                dependencies[.group(group.id), default: []].formUnion(evaluableReferences(in: group.condition))
                if let outer {
                    dependencies[.group(group.id), default: []].insert(outer)
                }
                outer = .group(group.id)
            }
            dependencies[.task(task.id), default: []].formUnion(evaluableReferences(in: task.enabledCondition))
            if let outer {
                dependencies[.task(task.id), default: []].insert(outer)
            }
        }
        return Set(DependencyCycles.components(of: dependencies).joined())
    }

    /// Whether a reference to `task` can be evaluated: a value comparison needs a value and an operator the
    /// task's answers compare with, as in the pair rules. A custom kind compares every value itself.
    static func isEvaluable(_ comparison: Comparison?, on task: Questionnaire.Task) -> Bool {
        if case .custom = task.kind.variant {
            return true
        }
        guard let comparison else {
            return true
        }
        guard let expected = EnablementValue(comparison.value, comparedWithAnswersOf: task) else {
            return false
        }
        return expected.hasOrder || !EnablementOperator(comparison.operator).isOrdered
    }

    /// The task ids a condition references, of the comparisons `includes` accepts; `includes` receives the
    /// operator and value of a value comparison, and `nil` for `hasResponse` and `isMissingResponse`.
    static func references(
        in condition: Questionnaire.Condition,
        where includes: (Questionnaire.Task.ID, Comparison?) -> Bool = { _, _ in true }
    ) -> Set<Questionnaire.Task.ID> {
        var references: Set<Questionnaire.Task.ID> = []
        var pending = [condition]
        while let condition = pending.popLast() {
            switch condition {
            case .not(let inner):
                pending.append(inner)
            case .any(let inner), .all(let inner):
                pending += inner
            case .hasResponse(let taskId), .isMissingResponse(let taskId):
                if includes(taskId, nil) {
                    references.insert(taskId)
                }
            case let .responseValueComparison(taskId, `operator`, value):
                if includes(taskId, (`operator`, value)) {
                    references.insert(taskId)
                }
            case .expression:
                break
            }
        }
        return references
    }
}
