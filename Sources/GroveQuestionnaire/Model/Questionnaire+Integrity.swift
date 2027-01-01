//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// A task of a questionnaire with the follow-up tasks it was asked for, down to the nesting limit.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct ExpandedTask {
    package let task: Questionnaire.Task
    /// Whether the task was asked for its follow-up tasks: not at the nesting limit.
    package let isExpanded: Bool
    package let followUps: [Questionnaire.Task]
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire {
    /// A structural problem that keeps a questionnaire from its integrity check: an ambiguous identifier, a task placed or
    /// nested where the form and the export cannot place it, or a condition or expression a display cannot have.
    public enum IntegrityError: Error, Hashable, CustomStringConvertible, Sendable {
        /// Two sections share an identifier.
        case duplicateSection(id: String)
        /// A group shares an identifier with another group, a section or a section's group, is declared with different
        /// definitions, or encloses tasks that are not next to each other, which the export would make two groups.
        case duplicateGroup(id: String)
        /// A task shares an identifier with another task, a group, or a section.
        case duplicateTask(id: String)
        /// A task is nested beneath a task that is not in its list of tasks, or beneath itself through other tasks.
        case unresolvedParent(taskId: String, parentId: String)
        /// A follow-up task is nested beneath another task of its list; the tasks of a follow-up list are not nested.
        case nestedFollowUpTask(taskId: String, parentId: String)
        /// A follow-up task is placed in a group; the tasks of a follow-up list are exported without groups.
        case groupedFollowUpTask(taskId: String, groupId: String)
        /// A task lies deeper than ``Questionnaire/maximumItemNesting`` levels of items.
        case taskNestedTooDeeply(taskId: String)
        /// An instructional task has a calculated expression; a display holds no answer.
        case calculatedInstructionalTask(taskId: String)
        /// A condition asks whether an instructional task has a response; a display holds no answer, and FHIR's `exists`
        /// refers only to questions.
        case responseOfInstructionalTask(taskId: String, conditionOn: String)
        /// A task nested beneath another is placed in groups other than those of that task, which the form and the export
        /// would leave out.
        case groupPathOutsideParent(taskId: String, parentId: String)
        /// A section that is a FHIR group, such as one with a condition, has no tasks; the export writes no empty group.
        case emptySectionGroup(sectionId: String)

        public var description: String {
            switch self {
            case .duplicateSection(let id):
                "Multiple sections for id '\(id)'"
            case .duplicateGroup(let id):
                "Multiple items for group id '\(id)'"
            case .duplicateTask(let id):
                "Multiple tasks for id '\(id)'"
            case let .unresolvedParent(taskId, parentId):
                "Task '\(taskId)' is nested beneath '\(parentId)', which is not a task of its list or is nested beneath it"
            case let .nestedFollowUpTask(taskId, parentId):
                "Follow-up task '\(taskId)' is nested beneath '\(parentId)'; the tasks of a follow-up list are not nested"
            case let .groupedFollowUpTask(taskId, groupId):
                "Follow-up task '\(taskId)' is placed in group '\(groupId)'; the tasks of a follow-up list are not grouped"
            case .taskNestedTooDeeply(let taskId):
                "Task '\(taskId)' lies deeper than \(Questionnaire.maximumItemNesting) levels of items"
            case .calculatedInstructionalTask(let taskId):
                "Instructional task '\(taskId)' has a calculated expression, but a display holds no answer"
            case let .responseOfInstructionalTask(taskId, conditionOn):
                "The condition of '\(conditionOn)' asks whether instructional task '\(taskId)' has a response, but a display holds none"
            case let .groupPathOutsideParent(taskId, parentId):
                "Task '\(taskId)' is nested beneath '\(parentId)' but placed in groups other than those of '\(parentId)'"
            case .emptySectionGroup(let sectionId):
                "Section '\(sectionId)' is a group, such as one with a condition, but has no tasks"
            }
        }
    }

    /// Every task in the questionnaire, follow-ups included, in questionnaire order, as ``expandedTasks()`` lists them.
    package var allTasks: [Task] {
        expandedTasks().map(\.task)
    }

    /// Every linkId the questionnaire contains: sections, groups, tasks and follow-up tasks.
    var allLinkIDs: Set<String> {
        var ids: Set<String> = []
        for section in sections {
            ids.insert(section.id)
            if let fhirGroupId = section.fhirGroupId {
                ids.insert(fhirGroupId)
            }
        }
        for task in allTasks {
            ids.insert(task.id)
            ids.formUnion(task.groupPath.map(\.id))
        }
        return ids
    }

    /// The tasks of `section`, as ``expandedTasks()`` lists them.
    package static func expandedTasks(of section: Section) -> [ExpandedTask] {
        var expanded: [ExpandedTask] = []
        let base = section.fhirGroupId == nil ? 0 : 1
        var levels: [Task.ID: Int] = [:]
        var tasksById: [Task.ID: Task] = [:]
        for task in section.tasks {
            tasksById[task.id] = tasksById[task.id] ?? task
            levels[task.id] = if let parentId = task.parentTaskId, let parent = tasksById[parentId], let parentLevel = levels[parentId] {
                parentLevel + max(0, task.groupPath.count - parent.groupPath.count) + 1
            } else {
                base + task.groupPath.count + 1
            }
        }
        var pending = section.tasks.reversed().map { (task: $0, level: levels[$0.id] ?? 1) }
        while let (task, level) = pending.popLast() {
            let isExpanded = level < Self.maximumItemNesting
            let followUps = isExpanded ? task.kind.followUpTasks : []
            expanded.append(ExpandedTask(task: task, isExpanded: isExpanded, followUps: followUps))
            pending += followUps.reversed().map { (task: $0, level: level + 1) }
        }
        return expanded
    }

    /// The level of `child`, nested beneath `parent` at `parentLevel`: the form places it inside the parent's groups, so the
    /// groups its path starts with are those, and each further group adds a level.
    private static func level(of child: Task, beneath parent: Task, at parentLevel: Int) throws(IntegrityError) -> Int {
        guard child.groupPath.isEmpty || child.groupPath.starts(with: parent.groupPath) else {
            throw .groupPathOutsideParent(taskId: child.id, parentId: parent.id)
        }
        return parentLevel + max(0, child.groupPath.count - parent.groupPath.count) + 1
    }

    /// Whether `task` is exported with a help item beneath it: a question with a footer.
    private static func hasHelpItem(_ task: Task) -> Bool {
        let isDisplay = if case .instructional = task.kind.variant { true } else { false }
        return !task.footer.base.isEmpty && !isDisplay
    }

    /// The deepest level the export of `task` at `level` reaches.
    private static func deepestExportedLevel(of task: Task, at level: Int) -> Int {
        hasHelpItem(task) ? level + 1 : level
    }

    /// The groups that `tasks`, in order, open beyond the first `depth` groups of their paths, as the form and the export
    /// place them: a task opens the groups of its path after those it shares with the task before it.
    private static func openedGroups(by tasks: [Task], beyond depth: Int) -> [Task.Group] {
        var opened: [Task.Group] = []
        var previous: [Task.Group] = []
        for task in tasks {
            let path = Array(task.groupPath.dropFirst(depth))
            let shared = zip(previous, path).prefix { $0.id == $1.id }.count
            opened += path[shared...]
            previous = path
        }
        return opened
    }

    /// Every task in the questionnaire, follow-ups included, in questionnaire order, with the follow-up tasks it was asked
    /// for: those of a task above ``maximumItemNesting`` levels, counting its section's group, its groups, the tasks it is
    /// nested beneath and the follow-up lists it is in; a task at the limit is not asked, since a custom kind could compute
    /// follow-up tasks without end. The tasks still to visit are kept in an array, so that deep follow-up tasks cannot
    /// overflow the stack.
    package func expandedTasks() -> [ExpandedTask] {
        sections.flatMap(Self.expandedTasks(of:))
    }

    /// Every condition with the id of its item: each section with a group, and each of `tasks` and their groups, as the
    /// form compiles it and the export writes it, so without the parts that simplification leaves out. `tasks` are every
    /// task, already listed, since a custom kind may compute its follow-up tasks anew each time.
    package func ownedConditions(among tasks: [Task]) -> [(owner: String, condition: Condition)] {
        var owned = sections.compactMap { section in
            section.enabledCondition == .none ? nil : (section.fhirGroupId ?? section.id, section.enabledCondition.simplified())
        }
        var groups: Set<String> = []
        for task in tasks {
            owned.append((task.id, task.enabledCondition.simplified()))
            for group in task.groupPath where groups.insert(group.id).inserted {
                owned.append((group.id, group.condition.simplified()))
            }
        }
        return owned
    }

    /// Sections, groups, tasks and the help items of footers are addressed by linkId alike, so they share one namespace
    /// and a collision anywhere makes an identifier ambiguous.
    func validate() throws(IntegrityError) {
        var seen: Set<String> = []
        for section in sections {
            guard seen.insert(section.id).inserted else {
                throw .duplicateSection(id: section.id)
            }
        }
        try validateSectionGroups(seen: &seen)
        // Every task, its level checked before its follow-up tasks are asked for, since a custom kind may compute them
        // without end.
        let tasks = try validateParents()
        // Every task inside a group carries it on its path, so only a group's first sighting is new.
        var groups: Set<String> = []
        for group in tasks.lazy.flatMap(\.groupPath) where groups.insert(group.id).inserted {
            guard seen.insert(group.id).inserted else {
                throw .duplicateGroup(id: group.id)
            }
        }
        for task in tasks {
            guard seen.insert(task.id).inserted else {
                throw .duplicateTask(id: task.id)
            }
        }
        // The help item a question's footer is exported as has a linkId of its own.
        for task in tasks where Self.hasHelpItem(task) {
            guard seen.insert("\(task.id)-help").inserted else {
                throw .duplicateTask(id: "\(task.id)-help")
            }
        }
        try validateGroups(in: tasks)
        try validateDisplays(in: tasks)
    }

    /// The group of a section holds a task, and has its own linkId.
    private func validateSectionGroups(seen: inout Set<String>) throws(IntegrityError) {
        if let empty = sections.first(where: { $0.fhirGroupId != nil && $0.tasks.isEmpty }) {
            throw .emptySectionGroup(sectionId: empty.id)
        }
        for section in sections {
            if let groupId = section.fhirGroupId, groupId != section.id, !seen.insert(groupId).inserted {
                throw .duplicateGroup(id: groupId)
            }
        }
    }

    /// Each group is one group of the export: every task that names it declares it alike, the tasks in it are next to each
    /// other.
    private func validateGroups(in tasks: [Task]) throws(IntegrityError) {
        var definitions: [String: Task.Group] = [:]
        for group in tasks.lazy.flatMap(\.groupPath) {
            if let definition = definitions[group.id], definition != group {
                throw .duplicateGroup(id: group.id)
            }
            definitions[group.id] = group
        }
        var opened: Set<String> = []
        for section in sections {
            let byParent = Dictionary(grouping: section.tasks.filter { $0.parentTaskId != nil }) { $0.parentTaskId ?? "" }
            var runs = Self.openedGroups(by: section.tasks.filter { $0.parentTaskId == nil }, beyond: 0)
            for parent in section.tasks {
                if let children = byParent[parent.id] {
                    runs += Self.openedGroups(by: children, beyond: parent.groupPath.count)
                }
            }
            for group in runs {
                guard opened.insert(group.id).inserted else {
                    throw .duplicateGroup(id: group.id)
                }
            }
        }
    }

    /// No instructional task has a calculated expression, and no condition asks whether one has a response.
    private func validateDisplays(in tasks: [Task]) throws(IntegrityError) {
        // References name tasks by their exact characters, as the form reads them.
        let displays = Set(tasks.lazy.filter { if case .instructional = $0.kind.variant { true } else { false } }.map { ExactText($0.id) })
        if let calculated = tasks.first(where: { displays.contains(ExactText($0.id)) && $0.calculatedExpression != nil }) {
            throw .calculatedInstructionalTask(taskId: calculated.id)
        }
        guard !displays.isEmpty else {
            return
        }
        for (owner, condition) in ownedConditions(among: tasks) {
            if let taskId = condition.firstReference(where: { taskId, isComparison in !isComparison && displays.contains(ExactText(taskId)) }) {
                throw .responseOfInstructionalTask(taskId: taskId, conditionOn: owner)
            }
        }
    }

    /// Every task nested beneath another is reached from a task of its own list that is nested beneath none, so the form
    /// places it, and the tasks of a follow-up list are nested beneath none and placed in no group, since the exported
    /// questionnaire and response list them without groups. No task lies deeper than ``maximumItemNesting`` levels, counted
    /// as the form places it: a task is a level beneath the task it is nested beneath or whose follow-up it is, and each
    /// group it is placed in adds one, as does the group of its section; a question with a footer needs one more level for
    /// the display item it is exported with. A task nested beneath another has either no group
    /// path or one that starts with the groups of that task. The lists still to check are kept in an array.
    /// Returns every task it checked.
    private func validateParents() throws(IntegrityError) -> [Task] {
        var reached: [Task] = []
        // A section with a group, such as one with a condition, is an item level of its own.
        var lists = sections.map { (tasks: $0.tasks, isFollowUp: false, level: $0.fhirGroupId == nil ? 0 : 1) }
        while let (tasks, isFollowUp, level) = lists.popLast() {
            if isFollowUp, let nested = tasks.first(where: { $0.parentTaskId != nil }), let parentId = nested.parentTaskId {
                throw .nestedFollowUpTask(taskId: nested.id, parentId: parentId)
            }
            if isFollowUp, let grouped = tasks.first(where: { !$0.groupPath.isEmpty }), let group = grouped.groupPath.first {
                throw .groupedFollowUpTask(taskId: grouped.id, groupId: group.id)
            }
            // The level of each reached task: a task nested beneath another is placed one level beneath it, inside those of
            // its groups that go beyond the groups of that task, as the form and the export place it.
            var levels: [Task.ID: Int] = [:]
            for task in tasks where task.parentTaskId == nil {
                levels[task.id] = level + task.groupPath.count + 1
            }
            let byParent = Dictionary(grouping: tasks.filter { $0.parentTaskId != nil }) { $0.parentTaskId ?? "" }
            var pending = tasks.filter { $0.parentTaskId == nil }
            while let parent = pending.popLast() {
                let parentLevel = levels[parent.id] ?? 0
                for child in byParent[parent.id, default: []] where levels[child.id] == nil {
                    levels[child.id] = try Self.level(of: child, beneath: parent, at: parentLevel)
                    pending.append(child)
                }
            }
            if let orphan = tasks.first(where: { levels[$0.id] == nil }), let parentId = orphan.parentTaskId {
                throw .unresolvedParent(taskId: orphan.id, parentId: parentId)
            }
            for task in tasks {
                let taskLevel = levels[task.id] ?? 0
                guard Self.deepestExportedLevel(of: task, at: taskLevel) <= Self.maximumItemNesting else {
                    throw .taskNestedTooDeeply(taskId: task.id)
                }
                reached.append(task)
                let followUps = task.kind.followUpTasks
                if !followUps.isEmpty {
                    lists.append((followUps, true, taskLevel))
                }
            }
        }
        return reached
    }
}
