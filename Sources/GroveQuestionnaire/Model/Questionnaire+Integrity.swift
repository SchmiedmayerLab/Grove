//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire {
    /// A structural problem that makes a questionnaire's identifiers ambiguous.
    public enum IntegrityError: Error, Hashable, CustomStringConvertible, Sendable {
        /// Two sections share an identifier.
        case duplicateSection(id: String)
        /// A group shares an identifier with another group or with a section.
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
            }
        }
    }

    /// Every task in the questionnaire, follow-ups included, in questionnaire order. The tasks still to visit are kept in an
    /// array, so that deep follow-up tasks cannot overflow the stack.
    var allTasks: [Task] {
        var tasks: [Task] = []
        var pending = Array(sections.flatMap(\.tasks).reversed())
        while let task = pending.popLast() {
            tasks.append(task)
            pending.append(contentsOf: task.kind.followUpTasks.reversed())
        }
        return tasks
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

    /// Sections, groups and tasks are addressed by linkId alike, so they share one namespace
    /// and a collision anywhere makes an identifier ambiguous.
    func validate() throws(IntegrityError) {
        var seen: Set<String> = []
        for section in sections {
            guard seen.insert(section.id).inserted else {
                throw .duplicateSection(id: section.id)
            }
        }
        let tasks = allTasks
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
        try validateParents()
        try validateDisplays(in: tasks)
    }

    /// No instructional task has a calculated expression, and no condition asks whether one has a response.
    private func validateDisplays(in tasks: [Task]) throws(IntegrityError) {
        let displays = Set(tasks.lazy.filter { if case .instructional = $0.kind.variant { true } else { false } }.map(\.id))
        if let calculated = tasks.first(where: { displays.contains($0.id) && $0.calculatedExpression != nil }) {
            throw .calculatedInstructionalTask(taskId: calculated.id)
        }
        guard !displays.isEmpty else {
            return
        }
        let owners = tasks.map { ($0.id, $0.enabledCondition) } + tasks.flatMap(\.groupPath).map { ($0.id, $0.condition) }
        for (owner, condition) in owners {
            var pending = [condition]
            while let condition = pending.popLast() {
                switch condition {
                case .not(let nested):
                    pending.append(nested)
                case .any(let conditions), .all(let conditions):
                    pending.append(contentsOf: conditions)
                case .hasResponse(let taskId), .isMissingResponse(let taskId):
                    if displays.contains(taskId) {
                        throw .responseOfInstructionalTask(taskId: taskId, conditionOn: owner)
                    }
                case .responseValueComparison, .expression:
                    break
                }
            }
        }
    }

    /// Every task nested beneath another is reached from a task of its own list that is nested beneath none, so the form
    /// places it, and the tasks of a follow-up list are nested beneath none and placed in no group, since the exported
    /// questionnaire and response list them without groups. No task lies deeper than ``maximumItemNesting`` levels, counted
    /// as the form places it: a task is a level beneath the task it is nested beneath or whose follow-up it is, and each
    /// group it is placed in adds one. The lists still to check are kept in an array.
    private func validateParents() throws(IntegrityError) {
        var lists = sections.map { (tasks: $0.tasks, isFollowUp: false, level: 0) }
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
                    levels[child.id] = parentLevel + max(0, child.groupPath.count - parent.groupPath.count) + 1
                    pending.append(child)
                }
            }
            if let orphan = tasks.first(where: { levels[$0.id] == nil }), let parentId = orphan.parentTaskId {
                throw .unresolvedParent(taskId: orphan.id, parentId: parentId)
            }
            for task in tasks {
                let taskLevel = levels[task.id] ?? 0
                guard taskLevel <= Self.maximumItemNesting else {
                    throw .taskNestedTooDeeply(taskId: task.id)
                }
                if !task.kind.followUpTasks.isEmpty {
                    lists.append((task.kind.followUpTasks, true, taskLevel))
                }
            }
        }
    }
}
