//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveQuestionnaire


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Section {
    /// Builds the section's FHIR items as the tree its flat tasks describe, in task order.
    ///
    /// A task is nested beneath its ``Questionnaire/Task/parentTaskId``, and inside the groups of its
    /// ``Questionnaire/Task/groupPath`` that do not already enclose that parent. The exported questionnaire and
    /// the exported response are both built here, so they have the same hierarchy.
    ///
    /// - parameter makeItem: Creates a task's item, holding the items nested beneath it; `nil` leaves the task out.
    /// - parameter makeGroup: Creates a group's item, holding its items. A group without items is left out.
    func itemTree<Item>(
        makeItem: (GroveQuestionnaire.Questionnaire.Task, _ nested: [Item]) throws -> Item?,
        makeGroup: (GroveQuestionnaire.Questionnaire.Task.Group, _ items: [Item]) throws -> Item
    ) throws -> [Item] {
        let tasksByParent = Dictionary(grouping: tasks, by: \.parentTaskId)

        /// The items of sibling tasks, whose first `depth` groups are already open.
        func build(_ siblings: ArraySlice<GroveQuestionnaire.Questionnaire.Task>, depth: Int) throws -> [Item] {
            var items: [Item] = []
            var remaining = siblings
            while let task = remaining.first {
                guard task.groupPath.count > depth else {
                    remaining.removeFirst()
                    let children = tasksByParent[task.id, default: []]
                    let nested = try build(children[...], depth: task.groupPath.count)
                    if let item = try makeItem(task, nested) {
                        items.append(item)
                    }
                    continue
                }
                let group = task.groupPath[depth]
                let members = remaining.prefix { $0.groupPath.count > depth && $0.groupPath[depth].id == group.id }
                remaining.removeFirst(members.count)
                let nested = try build(members, depth: depth + 1)
                if !nested.isEmpty {
                    items.append(try makeGroup(group, nested))
                }
            }
            return items
        }

        return try build(tasksByParent[nil, default: []][...], depth: 0)
    }
}
