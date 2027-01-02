//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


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
        /// A task is nested beneath an instructional task; a display holds no items.
        case taskBeneathInstructionalTask(taskId: String, parentId: String)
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
        /// Two options of a choice task have identifiers with the same characters in another Unicode normalization, or the
        /// same identifier for different answers; a selection could not name each of them.
        case duplicateOption(taskId: String, optionId: String)
        /// A condition names a task, or an option of a choice task, in other characters than its identifier, such as in
        /// another Unicode normalization; identifiers are compared as written.
        case differentlyWrittenReference(reference: String, conditionOn: String)
        /// An option states both a coding and another answer value; the export, the form and a response would each take
        /// one of them.
        case conflictingOptionValues(taskId: String, optionId: String)
        /// An option or the initial value of a task is a date or time FHIR cannot write, such as a day the calendar does
        /// not have, a fractional leap second, or digits of a fraction on a value without a time of day.
        case unwritableDateOrTime(taskId: String)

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
            case let .taskBeneathInstructionalTask(taskId, parentId):
                "Task '\(taskId)' is nested beneath instructional task '\(parentId)', but a display holds no items"
            case .calculatedInstructionalTask(let taskId):
                "Instructional task '\(taskId)' has a calculated expression, but a display holds no answer"
            case let .responseOfInstructionalTask(taskId, conditionOn):
                "The condition of '\(conditionOn)' asks whether instructional task '\(taskId)' has a response, but a display holds none"
            case let .groupPathOutsideParent(taskId, parentId):
                "Task '\(taskId)' is nested beneath '\(parentId)' but placed in groups other than those of '\(parentId)'"
            case .emptySectionGroup(let sectionId):
                "Section '\(sectionId)' is a group, such as one with a condition, but has no tasks"
            case let .duplicateOption(taskId, optionId):
                "Task '\(taskId)' has several options for id '\(optionId)'"
            case let .differentlyWrittenReference(reference, conditionOn):
                "The condition of '\(conditionOn)' names '\(reference)' in other characters than its identifier"
            case let .conflictingOptionValues(taskId, optionId):
                "Option '\(optionId)' of task '\(taskId)' states both a coding and another answer value"
            case .unwritableDateOrTime(let taskId):
                "An option or the initial value of task '\(taskId)' is a date or time FHIR cannot write"
            }
        }
    }

    /// Every task in the questionnaire, follow-ups included, in questionnaire order.
    package var allTasks: [Task] {
        sections.flatMap(tasks(of:))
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

    /// The level of `child`, nested beneath `parent` at `parentLevel`: the form places it inside the parent's groups, so the
    /// groups its path starts with are those, and each further group adds a level. An instructional task holds no task.
    private static func level(of child: Task, beneath parent: Task, at parentLevel: Int) throws(IntegrityError) -> Int {
        if case .instructional = parent.kind.variant {
            throw .taskBeneathInstructionalTask(taskId: child.id, parentId: parent.id)
        }
        guard child.groupPath.isEmpty || child.groupPath.starts(with: parent.groupPath, by: { $0 == $1 && $0.isDeclaredAlike($1) }) else {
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

    /// Every parent a task of `tasks` names is a task of `tasks` with exactly that identifier; in other characters, it is
    /// not its parent.
    private static func requireWrittenParents(in tasks: [Task]) throws(IntegrityError) {
        let ids = Set(tasks.map { ExactText($0.id) })
        if let orphan = tasks.first(where: { $0.parentTaskId.map { !ids.contains(ExactText($0)) } ?? false }), let parentId = orphan.parentTaskId {
            throw .unresolvedParent(taskId: orphan.id, parentId: parentId)
        }
    }

    /// Every condition with the id of its item: each section with a group, and each of `tasks` and their groups, as the
    /// form compiles it and the export writes it, so without the parts that simplification leaves out. `tasks` are every
    /// task, already listed with the follow-up tasks read once by the check.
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

    /// The tasks of `section`, follow-ups included, in questionnaire order. The tasks still to visit are kept in an array, so
    /// that deep follow-up tasks cannot overflow the stack.
    package func tasks(of section: Section) -> [Task] {
        var tasks: [Task] = []
        var pending = Array(section.tasks.reversed())
        while let task = pending.popLast() {
            tasks.append(task)
            pending += followUpTasks(of: task).reversed()
        }
        return tasks
    }

    /// The follow-up tasks of `task`, as they were read when the questionnaire was checked.
    package func followUpTasks(of task: Task) -> [Task] {
        followUps[task.id] ?? []
    }

    /// Sections, groups, tasks and the help items of footers are addressed by linkId alike, so they share one namespace
    /// and a collision anywhere makes an identifier ambiguous. Identifiers collide when they have the same characters,
    /// also in another Unicode normalization, and a reference names an identifier exactly as it is written; so every
    /// identifier of a valid questionnaire is found alike by its characters and by its bytes.
    func validate() throws(IntegrityError) -> [Task.ID: [Task]] {
        var seen: Set<String> = []
        for section in sections {
            guard seen.insert(section.id).inserted else {
                throw .duplicateSection(id: section.id)
            }
        }
        try validateSectionGroups(seen: &seen)
        // Every task, its level checked before its follow-up tasks are asked for, since a custom kind may compute them
        // without end.
        let (tasks, followUps) = try validateParents()
        // Every task inside a group carries it on its path, so only a group's first sighting is new.
        // A group written in other characters is another group, which then collides with the first.
        var groups: Set<ExactText> = []
        for group in tasks.lazy.flatMap(\.groupPath) where groups.insert(ExactText(group.id)).inserted {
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
        try validateOptions(of: tasks)
        try validateDatesAndTimes(of: tasks)
        try validateReferences(among: tasks)
        return followUps
    }

    /// The group of a section holds a task, and has its own linkId.
    private func validateSectionGroups(seen: inout Set<String>) throws(IntegrityError) {
        if let empty = sections.first(where: { $0.fhirGroupId != nil && $0.tasks.isEmpty }) {
            throw .emptySectionGroup(sectionId: empty.id)
        }
        for section in sections {
            // A section's group may have the section's id, written alike; written otherwise, it collides with it.
            if let groupId = section.fhirGroupId, !groupId.utf8.elementsEqual(section.id.utf8), !seen.insert(groupId).inserted {
                throw .duplicateGroup(id: groupId)
            }
        }
    }

    /// Each group is one group of the export: every task that names it declares it alike, the tasks in it are next to each
    /// other.
    private func validateGroups(in tasks: [Task]) throws(IntegrityError) {
        var definitions: [String: Task.Group] = [:]
        for group in tasks.lazy.flatMap(\.groupPath) {
            if let definition = definitions[group.id], definition != group || !definition.isDeclaredAlike(group) {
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

    /// The options of each choice task have identifiers that differ also in a Unicode normalization; one listed twice with
    /// the same answer is selected by its first option.
    private func validateOptions(of tasks: [Task]) throws(IntegrityError) {
        for task in tasks {
            guard case .choice(let config) = task.kind.variant else {
                continue
            }
            var options: [String: Task.Kind.ChoiceConfig.Option] = [:]
            for option in config.options {
                if option.fhirCoding != nil, option.answerValue != nil {
                    throw .conflictingOptionValues(taskId: task.id, optionId: option.id)
                }
                if let first = options[option.id], !first.isListedAgain(as: option) {
                    throw .duplicateOption(taskId: task.id, optionId: option.id)
                }
                options[option.id] = options[option.id] ?? option
            }
        }
    }

    /// Date and time options and initial values are values the export can write and the form can read, by the rule both
    /// use, so that no answer a participant cannot change is refused only when it is submitted.
    private func validateDatesAndTimes(of tasks: [Task]) throws(IntegrityError) {
        func isWritable(_ components: DateComponents, _ secondFraction: String, as kind: EnablementTemporal.Kind) -> Bool {
            EnablementTemporal(components, fraction: components.fractionDigits(writtenAs: secondFraction, as: kind), kind: kind) != nil
        }
        for task in tasks {
            let isValid = switch (task.kind.variant, task.initialValue) {
            case let (.dateTime(config), .date(components, secondFraction)?):
                isWritable(components, secondFraction, as: config.style.temporalKind)
            case let (.choice(config), _):
                config.options.allSatisfy { option in
                    switch option.answerValue {
                    case .date(let components): isWritable(components, "", as: .date)
                    case let .time(components, secondFraction): isWritable(components, secondFraction, as: .time)
                    case .string, .integer, nil: true
                    }
                }
            default:
                true
            }
            guard isValid else {
                throw .unwritableDateOrTime(taskId: task.id)
            }
        }
    }

    /// Every task and option a condition names is named as its identifier is written. One named in other characters that
    /// are canonically equivalent would be found by some lookups and missed by others.
    private func validateReferences(among tasks: [Task]) throws(IntegrityError) {
        // Identifiers are unique also canonically, so each finds the one it could be confused with.
        let declared = Dictionary(tasks.map { ($0.id, $0) }) { first, _ in first }
        // The first option with each id of the choices that conditions name, built once per choice.
        var optionsByTask: [String: [String: Task.Kind.ChoiceConfig.Option]] = [:]
        func option(_ optionId: String, of taskId: String) -> Task.Kind.ChoiceConfig.Option? {
            if let options = optionsByTask[taskId] {
                return options[optionId]
            }
            guard case .choice(let config)? = declared[taskId]?.kind.variant else {
                return nil
            }
            let options = Dictionary(config.options.map { ($0.id, $0) }) { first, _ in first }
            optionsByTask[taskId] = options
            return options[optionId]
        }
        for (owner, condition) in ownedConditions(among: tasks) {
            let misnamedTask = condition.firstReference { taskId, _ in
                declared[taskId].map { !$0.id.utf8.elementsEqual(taskId.utf8) } ?? false
            }
            let misnamedOption = condition.firstComparedOption { taskId, optionId in
                option(optionId, of: taskId).map { !$0.id.utf8.elementsEqual(optionId.utf8) } ?? false
            }
            if let misnamed = misnamedTask ?? misnamedOption?.optionId {
                throw .differentlyWrittenReference(reference: misnamed, conditionOn: owner)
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
    /// Returns every task it checked, and the follow-up tasks of each task that has them, read once.
    private func validateParents() throws(IntegrityError) -> (tasks: [Task], followUps: [Task.ID: [Task]]) {
        var reached: [Task] = []
        var snapshot: [Task.ID: [Task]] = [:]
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
            try Self.requireWrittenParents(in: tasks)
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
                    snapshot[task.id] = followUps
                    lists.append((followUps, true, taskLevel))
                }
            }
        }
        return (reached, snapshot)
    }
}

@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Kind.ChoiceConfig.Option {
    /// Whether `other` is this answer listed again, with the same identifier and answer as written.
    fileprivate func isListedAgain(as other: Self) -> Bool {
        guard id.utf8.elementsEqual(other.id.utf8), fhirCoding?.system == other.fhirCoding?.system,
              FHIRComparison.isSameText(fhirCoding?.code, other.fhirCoding?.code) else {
            return false
        }
        return switch (answerValue, other.answerValue) {
        case let (.string(lhs)?, .string(rhs)?): lhs.utf8.elementsEqual(rhs.utf8)
        default: answerValue == other.answerValue
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Group {
    /// Whether `other` declares the group with the same characters as this declaration wherever the export writes them: its
    /// id, titles, codes and observation extraction. Its condition compares the text it holds exactly already.
    fileprivate func isDeclaredAlike(_ other: Self) -> Bool {
        id.utf8.elementsEqual(other.id.utf8)
            && title.isWrittenAlike(other.title)
            && Questionnaire.LocalizedText.isWrittenAlike(shortTitle, other.shortTitle)
            && Questionnaire.Task.Code.areWrittenAlike(codes, other.codes)
            && Questionnaire.ObservationExtraction.isWrittenAlike(observationExtraction, other.observationExtraction)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Code {
    /// Whether both lists have the same codes, in order, each with the same system, code and display as written.
    fileprivate static func areWrittenAlike(_ lhs: [Self], _ rhs: [Self]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { lhs, rhs in
            FHIRComparison.isSameText(lhs.system?.absoluteString, rhs.system?.absoluteString)
                && lhs.code.utf8.elementsEqual(rhs.code.utf8)
                && Questionnaire.LocalizedText.isWrittenAlike(lhs.display, rhs.display)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.ObservationExtraction {
    /// Whether both are absent, or both have the same marking and categories as written.
    fileprivate static func isWrittenAlike(_ lhs: Self?, _ rhs: Self?) -> Bool {
        guard let lhs, let rhs else {
            return lhs == nil && rhs == nil
        }
        let isSameMarking = switch (lhs.marking, rhs.marking) {
        case let (.relation(lhs)?, .relation(rhs)?): lhs.utf8.elementsEqual(rhs.utf8)
        default: lhs.marking == rhs.marking
        }
        return isSameMarking && lhs.categories.count == rhs.categories.count
            && zip(lhs.categories, rhs.categories).allSatisfy { lhs, rhs in
                Questionnaire.Task.Code.areWrittenAlike(lhs.codes, rhs.codes)
                    && Questionnaire.LocalizedText.isWrittenAlike(lhs.text, rhs.text)
            }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.LocalizedText {
    /// Whether both texts are absent, or both have the same base text and translations, each with the same characters.
    fileprivate static func isWrittenAlike(_ lhs: Self?, _ rhs: Self?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.isWrittenAlike(rhs)
        default: false
        }
    }

    /// Whether `other` has the same base text and translations, each with the same characters.
    fileprivate func isWrittenAlike(_ other: Self) -> Bool {
        base.utf8.elementsEqual(other.base.utf8)
            && Set(translations.map { [ExactText($0.key), ExactText($0.value)] })
                == Set(other.translations.map { [ExactText($0.key), ExactText($0.value)] })
    }
}
