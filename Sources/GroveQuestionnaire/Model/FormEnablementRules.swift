//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


@available(iOS 18, macOS 15, watchOS 11, *)
private struct FormRulesBuilder {
    /// Where tasks are added: the item enclosing them, and whether they are stored in the container of an option.
    private struct Place {
        let parent: Int?
        let isFollowUp: Bool
        /// Whether a hidden task encloses the place, which then hides what it holds, also follow-up tasks.
        var isWithinHidden = false
    }

    /// Tasks still to add: a list of tasks, or siblings whose first `depth` groups are already added, with the tasks of
    /// their list by the task they are nested beneath.
    private enum Pending {
        case tasks([Questionnaire.Task], Place)
        case siblings(ArraySlice<Questionnaire.Task>, depth: Int, Place, byParent: [Questionnaire.Task.ID?: [Questionnaire.Task]])
    }

    /// A condition still to compile, or the combination of the last `count` operands compiled.
    private enum Compiling {
        case condition(Questionnaire.Condition, isNegated: Bool)
        case combination(isAll: Bool, count: Int)
    }

    private(set) var items: [FormEnablementRules.Item] = []
    private(set) var isFollowUp: [Bool] = []
    private(set) var tests: [(test: FormEnablementRules.Test, isNegated: Bool)] = []
    private(set) var hasExpressions = false
    /// The items of the tasks with follow-up tasks, whose list a custom kind may compute each time it is asked.
    private(set) var hasFollowUps: Set<Int> = []
    /// The items of the tasks that are hidden, or enclosed by a hidden task, a hidden group or a hidden section.
    private var hidden: Set<Int> = []
    /// The level of each item: one beneath its parent, the first level without one.
    private var levels: [Int] = []
    /// Whether an item lies beyond the nesting limit, beneath which no follow-up tasks are asked for.
    private(set) var isBeyondNesting = false
    /// The compiled options of each choice, by its item.
    private(set) var choices: [Int: FormChoiceOptions] = [:]
    /// The first unit option with each code, by the item of its quantity question.
    private(set) var units: [Int: [String: Questionnaire.Task.Kind.NumericTaskConfig.UnitOption]] = [:]
    private var parents: [Int?] = []
    private var conditions: [Questionnaire.Condition] = []
    /// The first task with each id, by its exact characters.
    private var tasks: [ExactText: Int] = [:]

    mutating func add(_ section: Questionnaire.Section) {
        var parent: Int?
        if section.fhirGroupId != nil || section.enabledCondition != Questionnaire.Condition.none {
            parent = append(.page(section), condition: section.enabledCondition, Place(parent: nil, isFollowUp: false))
        }
        add(section.tasks, parent: parent)
    }

    /// Adds the tasks in document order, as ``Questionnaire/Section`` exports them: each task, then its follow-up tasks, then
    /// the tasks nested beneath it. The tasks still to add are kept in an array, so that deep nesting cannot overflow the
    /// stack.
    private mutating func add(_ tasks: [Questionnaire.Task], parent: Int?) {
        var pending = [Pending.tasks(tasks, Place(parent: parent, isFollowUp: false))]
        while let next = pending.popLast() {
            switch next {
            case let .tasks(tasks, place):
                guard !tasks.isEmpty else {
                    continue
                }
                let byParent = Dictionary(grouping: tasks, by: \.parentTaskId)
                pending.append(.siblings(byParent[nil, default: []][...], depth: 0, place, byParent: byParent))
            case let .siblings(siblings, depth, place, byParent):
                guard let task = siblings.first else {
                    continue
                }
                guard task.groupPath.count > depth else {
                    let (index, followUps) = append(task, place)
                    // Taken last to first: the follow-up tasks, the nested tasks, then the siblings that remain.
                    pending.append(.siblings(siblings.dropFirst(), depth: depth, place, byParent: byParent))
                    let nested = byParent[task.id, default: []][...]
                    let isHidden = place.isWithinHidden || task.isHidden
                    let beneath = Place(parent: index, isFollowUp: place.isFollowUp, isWithinHidden: isHidden)
                    pending.append(.siblings(nested, depth: task.groupPath.count, beneath, byParent: byParent))
                    pending.append(.tasks(followUps, Place(parent: index, isFollowUp: true, isWithinHidden: isHidden)))
                    continue
                }
                let group = task.groupPath[depth]
                let members = siblings.prefix { $0.groupPath.count > depth && $0.groupPath[depth].id == group.id }
                let index = append(.group(group), condition: group.condition, place)
                pending.append(.siblings(siblings.dropFirst(members.count), depth: depth, place, byParent: byParent))
                let inside = Place(parent: index, isFollowUp: place.isFollowUp, isWithinHidden: place.isWithinHidden)
                pending.append(.siblings(members, depth: depth + 1, inside, byParent: byParent))
            }
        }
    }

    /// Appends the task with what the evaluation reads of it: its options or units, and whether it has follow-up tasks,
    /// which are returned, since a custom kind may compute them each time it is asked.
    private mutating func append(_ task: Questionnaire.Task, _ place: Place) -> (index: Int, followUps: [Questionnaire.Task]) {
        let index = append(.task(task), condition: task.enabledCondition, place)
        if place.isWithinHidden || task.isHidden {
            hidden.insert(index)
        }
        if tasks[ExactText(task.id)] == nil {
            tasks[ExactText(task.id)] = index
        }
        switch task.kind.variant {
        case .choice(let config):
            choices[index] = FormChoiceOptions(config)
        case .numeric(let config) where !config.unitOptions.isEmpty:
            units[index] = Dictionary(config.unitOptions.map { ($0.code, $0) }) { first, _ in first }
        default:
            break
        }
        // A custom kind may compute deeper follow-up tasks than validation saw; beyond the limit none are asked for.
        guard levels[index] <= Questionnaire.maximumItemNesting else {
            isBeyondNesting = true
            return (index, [])
        }
        let followUps = task.kind.followUpTasks
        if !followUps.isEmpty {
            hasFollowUps.insert(index)
        }
        return (index, followUps)
    }

    private mutating func append(_ item: FormEnablementRules.Item, condition: Questionnaire.Condition, _ place: Place) -> Int {
        items.append(item)
        conditions.append(condition)
        parents.append(place.parent)
        levels.append(place.parent.map { levels[$0] + 1 } ?? 1)
        isFollowUp.append(place.isFollowUp)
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
                compile(condition, into: &nodes)
            }
            var kind = EnablementRules.Kind.group
            if case .task(let task) = items[index] {
                kind = if case .instructional = task.kind.variant { .display } else { .question }
            }
            compiled.append(EnablementRules.Item(kind: kind, parent: parents[index], nodes: nodes))
        }
        return compiled
    }

    /// Appends the nodes of a condition, each after its operands.
    ///
    /// A negation moves inwards until it reaches a comparison, which states the opposite where an operator can, or is
    /// negated as a test of the form. The conditions still to compile are kept in an array, so that deep nesting cannot
    /// overflow the stack.
    private mutating func compile(_ condition: Questionnaire.Condition, into nodes: inout [EnablementRules.Node]) {
        var pending = [Compiling.condition(condition, isNegated: false)]
        // The positions of the nodes that decide the operands compiled so far.
        var operands: [Int] = []
        while let next = pending.popLast() {
            let node: EnablementRules.Node
            switch next {
            case let .combination(isAll, count):
                let combined = Array(operands.suffix(count))
                operands.removeLast(count)
                node = isAll ? .all(combined) : .any(combined)
            case let .condition(.not(inner), isNegated):
                pending.append(.condition(inner, isNegated: !isNegated))
                continue
            case let .condition(.all(conditions), isNegated), let .condition(.any(conditions), isNegated):
                let isAll = if case .condition(.all, _) = next { true } else { false }
                pending.append(.combination(isAll: isAll != isNegated, count: conditions.count))
                // Taken last to first, so the operands are compiled in order.
                pending.append(contentsOf: conditions.reversed().map { .condition($0, isNegated: isNegated) })
                continue
            case let .condition(condition, isNegated):
                node = leaf(condition, isNegated: isNegated)
            }
            nodes.append(node)
            operands.append(nodes.count - 1)
        }
    }

    /// The node of a condition that combines none.
    private mutating func leaf(_ condition: Questionnaire.Condition, isNegated: Bool) -> EnablementRules.Node {
        switch condition {
        case .not, .all, .any:
            return .unknown
        case .hasResponse(let taskId):
            return tasks[ExactText(taskId)].map { .comparison(question: $0, .exists, .boolean(!isNegated)) } ?? .unknown
        case .isMissingResponse(let taskId):
            guard let question = tasks[ExactText(taskId)], case .task(let task) = items[question] else {
                return .unknown
            }
            // An optional or hidden question is never missing, also a follow-up question of a hidden one.
            return task.isOptional || hidden.contains(question)
                ? (isNegated ? .all([]) : .any([]))
                : test(.missingResponse, question, isNegated)
        case let .responseValueComparison(taskId, operation, value):
            return comparison(taskId, operation, value, isNegated: isNegated)
        case .expression(let expression):
            hasExpressions = true
            return test(.expression(expression), nil, isNegated)
        }
    }

    /// A comparison that no value of the question's answers can decide is unknown and adds no dependency.
    private mutating func comparison(
        _ taskId: Questionnaire.Task.ID,
        _ operation: Questionnaire.Condition.ComparisonOperator,
        _ value: Questionnaire.Condition.Value,
        isNegated: Bool
    ) -> EnablementRules.Node {
        guard let question = tasks[ExactText(taskId)], case .task(let task) = items[question] else {
            return .unknown
        }
        if case .custom = task.kind.variant {
            return test(.kindComparison(operation, value), question, isNegated)
        }
        let operation = EnablementOperator(operation)
        // An expected value that cannot be read, such as an option with an impossible date, decides no comparison.
        guard let expected = EnablementValue(value, comparedWithAnswersOf: task, options: choices[question], units: units[question] ?? [:]),
              expected.hasOrder || !operation.isOrdered else {
            return .unknown
        }
        if case .other = expected {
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
    /// The compiled options of each choice, by its item.
    let choices: [Int: FormChoiceOptions]
    /// The first unit option with each code, by the item of its quantity question.
    let units: [Int: [String: Questionnaire.Task.Kind.NumericTaskConfig.UnitOption]]
    let hasExpressions: Bool
    /// The items of the tasks with follow-up tasks.
    let hasFollowUps: Set<Int>
    /// Whether an item lies deeper than ``Questionnaire/maximumItemNesting`` levels, as a custom kind's follow-up tasks
    /// computed anew after validation can; then no item is decided.
    let isBeyondNesting: Bool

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
        choices = builder.choices
        units = builder.units
        hasExpressions = builder.hasExpressions
        hasFollowUps = builder.hasFollowUps
        isBeyondNesting = builder.isBeyondNesting
    }
}
