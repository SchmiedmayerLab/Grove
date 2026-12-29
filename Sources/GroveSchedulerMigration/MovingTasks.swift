//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_length

#if canImport(Darwin)
import Foundation
import GroveFHIRScheduler
@_spi(APISupport) import GroveScheduler
import ModelsR4
import SwiftData


/// Reads the tasks of the old scheduler that move to a task set of the new one.
///
/// This implements `docs/fhir-scheduler/migration.md`.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
struct MovingTasks: EarlierScheduler {
    fileprivate typealias EarlierTask = GroveScheduler::Task

    let scheduler: Scheduler
    /// The URI of the task set.
    let set: String
    /// The new ids of the tasks, by the ids that they have in the old scheduler.
    let newIDs: [String: String]
    /// The enrollment that the tasks belong to, if they are the ones of a study.
    let enrollment: MovingEnrollment?
    /// The new ids of the tasks that follow others, each with the ids of those and the numbers of days.
    let triggers: [String: [String: Int]]
    /// The new ids of tasks that were due once before that date. They aren't stored, but the old scheduler doesn't show them any more.
    let tasksOfThePast: [String]
    /// Why the user skipped a task, or `nil` if they did it.
    let skipReason: @MainActor (Outcome) -> CodeableConcept?

    /// The first date that the new tasks are about. Everything before that belongs to other tasks, which had the same ids in the old scheduler.
    private var earliestDate: LocalDate? {
        enrollment?.start
    }

    /// The new ids of all tasks of the set that move or have moved. The study can have removed one since, or changed its component.
    private var allNewIDs: [String: String] {
        get throws {
            try newIDs.merging(scheduler.updateMovedTasks().moves.filter { $0.value.set == set }.mapValues(\.newID)) { current, _ in current }
        }
    }

    func adapt(_ definition: TaskDefinition, today: LocalDate) throws -> TaskDefinition {
        var definition = definition
        let ids = newIDs.filter { $0.value == definition.id }.map(\.key)
        let allVersions = try scheduler.context.fetch(FetchDescriptor<EarlierTask>(
            predicate: #Predicate { ids.contains($0.id) },
            sortBy: [SortDescriptor(\.effectiveFrom)]
        ))
        let versions = allVersions.filter(belongsToCurrentTasks)
        if definition.appliesFromEarliestDay {
            // The old scheduler doesn't have the other tasks any more after they were deleted.
            let otherMoves = try scheduler.updateMovedTasks().moves.values.filter { isCurrent($0) && $0.newID != definition.id }
            let moveDate = otherMoves.compactMap(\.date).min().map { LocalDate($0) }
            definition.appliesFromEarliestDay = try moveDate == nil && !hasStudyTask()
            // The study has got this task only since the others have moved, or on the same day. The user would see it as missed since they joined.
            if let date = try moveDate ?? (hasStudyTask(exceptFor: ids, createdBefore: today) ? today : nil),
               versions.allSatisfy({ LocalDate($0.effectiveFrom) >= date && $0.outcomes.isEmpty }) {
                return definition
            }
        }
        if triggers[definition.id] != nil {
            // The user has done the first trigger on that day, so every follow-up that the old scheduler has shown is on that day or later.
            let dates = try ids.flatMap { id in
                try followUp(id, movingTo: definition.id).events.filter { belongsToCurrentTasks($0.versions[0]) }.map(\.triggeredAt)
            }
            definition.firstDay = dates.min().map { LocalDate($0) } ?? definition.firstDay
            return definition
        }
        guard !versions.isEmpty, !tasksOfThePast.contains(definition.id) else {
            return definition
        }
        if definition.schedule.start == .whenRegistered, let startDate = startDate(of: definition.schedule, replacing: versions, today: today) {
            definition.schedule.start = .initially(startDate)
        }
        if definition.firstDay == nil, let firstDay = firstDay(of: definition, replacing: versions, today: today) {
            definition.firstDay = definition.schedule.rhythm == .once ? firstDay : max(firstDay, definition.earliestDay ?? firstDay)
        }
        return definition
    }

    func completions(for user: String) throws -> [EarlierCompletion] {
        var descriptor = FetchDescriptor<Outcome>()
        descriptor.relationshipKeyPathsForPrefetching = [\.task]
        let outcomes = try scheduler.context.fetch(descriptor)
        let newIDs = try allNewIDs
        var times: [PersistentIdentifier: EventTimes] = [:]
        return try deletedCompletions(for: user, outcomes: outcomes) + outcomes.compactMap { outcome in
            let task = outcome.task
            guard let newID = newIDs[task.id] else {
                return nil
            }
            // Reading a schedule is slow, and many outcomes have the same one.
            let eventTimes = times[task.persistentModelID] ?? EventTimes(task.schedule)
            times[task.persistentModelID] = eventTimes
            if let earliestDate, LocalDate(outcome.completionDate, in: eventTimes.timeZone) < earliestDate {
                return nil
            }
            return EarlierCompletion(
                id: outcome.completionID,
                task: newID,
                date: eventTimes.date(of: outcome.occurrenceStartDate),
                time: eventTimes.time(of: outcome.occurrenceStartDate),
                completedAt: outcome.completionDate,
                timeZone: eventTimes.timeZone,
                origin: EarlierCompletion.Origin(task: task.id, effectiveFrom: task.effectiveFrom, start: outcome.occurrenceStartDate),
                skipReason: skipReason(outcome),
                createdAt: task.schedule.recurrence == nil ? Self.firstVersionWithSameEvent(as: task).effectiveFrom : nil
            )
        }
    }

    func didImport(_ completions: Set<String>, of tasks: Set<String>, isConfirmed: Bool) throws {
        let ids = Array(newIDs.keys)
        let latestVersions = FetchDescriptor<EarlierTask>(predicate: #Predicate { ids.contains($0.id) && $0.nextVersion == nil })
        let existingIDs = Set(try scheduler.context.fetch(latestVersions).filter(belongsToCurrentTasks).map(\.id))
        let outcomes = try scheduler.context.fetch(FetchDescriptor<Outcome>())
        let deletedEvents = try deletedEvents(outcomes: outcomes)
        /// When the user did each task for the last time, or can have done it.
        var lastDates = deletedEvents.compactMapValues { $0.map(\.restoredEvent.doneAt).max() }
        for outcome in outcomes {
            lastDates[outcome.task.id] = max(outcome.completionDate, lastDates[outcome.task.id] ?? .distantPast)
        }
        // A task that has only just moved can still be on a screen.
        let unusedTasks = scheduler.tasksMovedBeforeStart
        for (id, newID) in newIDs where unusedTasks.contains(id) {
            if let date = try timesWithoutOutcome(of: id, movingTo: newID).last?.range.upperBound {
                lastDates[id] = max(date, lastDates[id] ?? date)
            }
        }
        var deletedTasks: Set<String> = []
        try scheduler.updateMovedTasks { movedTasks in
            for (id, newID) in newIDs {
                guard tasks.contains(newID) || tasksOfThePast.contains(newID) else {
                    // The server has refused the task after it had moved, so the user gets the old one back.
                    movedTasks.remove(id)
                    continue
                }
                movedTasks.insert(id, MovedTasks.Move(
                    newID: newID,
                    set: set,
                    enrollment: enrollment?.number ?? 1,
                    date: existingIDs.contains(id) ? .now : nil,
                    restoredEvents: Dictionary(deletedEvents[id]?.map { ($0.event.id, $0.restoredEvent) } ?? []) { first, _ in first }
                ))
                if isConfirmed, unusedTasks.contains(id) {
                    if let date = lastDates[id] {
                        movedTasks.delete(id, lastDoneAt: date)
                    }
                    deletedTasks.insert(id)
                }
            }
        }
        try deleteTasks(deletedTasks, importedAs: completions)
    }

    /// Whether the old scheduler has a version of a task of the study that belongs to the current enrollment.
    private func hasStudyTask(exceptFor ids: [String] = [], createdBefore date: LocalDate? = nil) throws -> Bool {
        let prefix = enrollment?.idPrefix ?? ""
        // In the database, no text begins with an empty one.
        let isAnyTask = prefix.isEmpty
        let start = earliestDate.map { TimeZone.current.start(of: $0) } ?? .distantPast
        let end = date.map { TimeZone.current.start(of: $0) } ?? .distantFuture
        var descriptor = FetchDescriptor<EarlierTask>(predicate: #Predicate { task in
            (isAnyTask || task.id.starts(with: prefix)) && !ids.contains(task.id) && start <= task.effectiveFrom && task.effectiveFrom < end
        })
        descriptor.fetchLimit = 1
        return try !scheduler.context.fetch(descriptor).isEmpty
    }

    /// Whether a task has moved to the current tasks, and not to those of an earlier enrollment.
    private func isCurrent(_ move: MovedTasks.Move) -> Bool {
        move.set == set && move.enrollment == enrollment?.number ?? 1
    }

    /// Deletes tasks that have moved. One with an outcome that wasn't imported stays, so that nothing gets lost.
    private func deleteTasks(_ ids: Set<String>, importedAs completions: Set<String>) throws {
        let ids = Array(ids)
        let versions = try scheduler.context.fetch(FetchDescriptor<EarlierTask>(predicate: #Predicate { ids.contains($0.id) }))
        let incomplete = Set(versions.filter { !$0.outcomes.allSatisfy { completions.contains($0.completionID) } }.map(\.id))
        try scheduler.deleteAllVersions(of: versions.filter { $0.previousVersion == nil && !incomplete.contains($0.id) })
    }

    /// The date from which a task counts in the old scheduler, such as for "every 2 weeks".
    ///
    /// Some apps let their tasks start today whenever they are launched, which creates a new version every day. The rhythm of the last version counts, but
    /// the date is the earliest one that gives the same rhythm, so that the task has a past.
    private func startDate(of schedule: TaskSchedule, replacing versions: [EarlierTask], today: LocalDate) -> LocalDate? {
        let dates = versions.compactMap { EventTimes($0.schedule).firstDate }
        guard let latest = dates.last, latest <= today else {
            // The task starts in the future. It isn't due before that, whatever it did in the past.
            return dates.last
        }
        return dates.sorted().first { $0 >= latest || schedule.hasSameOccurrences(countingFrom: $0, asFrom: latest) }
    }

    /// The first day on which the user could do a task, as far as the new schedule describes that correctly.
    ///
    /// The new scheduler only knows the current schedule. If the task was due on other dates before, the user would see occurrences as missed that never
    /// existed. So the task only applies from the day after the last difference.
    private func firstDay(of definition: TaskDefinition, replacing versions: [EarlierTask], today: LocalDate) -> LocalDate? {
        let schedule = definition.schedule
        guard let startDate = schedule.startDate(stored: nil, today: today) else {
            return nil
        }
        guard schedule.rhythm != .once else {
            // It stays open until the user does it, and the completion of an earlier version needs an occurrence.
            return startDate
        }
        var earlier: [LocalDate: Int] = [:]
        // On a device that is further east, yesterday can still be today for a task, and its event is still to come.
        var lastDay = today.adding(days: -1)
        for version in versions {
            let eventTimes = EventTimes(version.schedule)
            lastDay = min(lastDay, LocalDate(.now, in: eventTimes.timeZone).adding(days: -1))
            // The old scheduler shows events from before the first version, but not from before any other.
            let start = version.previousVersion == nil ? .distantPast : version.effectiveFrom
            let end = min(version.nextVersion?.effectiveFrom ?? .distantFuture, .now)
            if start < end {
                for date in eventTimes.dates(in: start..<end) {
                    earlier[date, default: 0] += 1
                }
            }
        }
        var firstDay: LocalDate?
        if let first = earlier.keys.min(), first <= lastDay {
            let current = schedule.numberOfOccurrences(in: first...lastDay, startDate: startDate)
            let lastDifference = Set(earlier.keys).union(current.keys).filter { $0 <= lastDay && earlier[$0] != current[$0] }.max()
            firstDay = lastDifference?.adding(days: 1) ?? first
        }
        // If the task is over, it still needs an occurrence. Otherwise, it isn't stored, and its completions have nothing to point to.
        return schedule.lastOccurrence(ifOverOn: firstDay ?? today, startDate: startDate) ?? firstDay
    }
}


// MARK: Tasks that follow others

@available(iOS 18, macOS 15, watchOS 11, *)
extension MovingTasks {
    /// An event of a task that is due once.
    ///
    /// The old scheduler can't express that a task follows others. `StudyManager` gives the task a new version instead whenever the user has done one of them, and
    /// that version is due once.
    fileprivate struct DueEvent {
        /// The versions with this event. There are several if something else about the task has changed.
        var versions: [EarlierTask]
        /// The version that replaced this event with another one, if there is one.
        var successor: EarlierTask?

        /// Identifies the event among those of its task, also after the app was started again.
        var id: Date {
            versions[0].effectiveFrom
        }

        /// When the task got this event, because the user did what it follows.
        var triggeredAt: Date {
            versions[0].effectiveFrom
        }

        var start: Date {
            versions[0].schedule.startDate
        }
    }

    /// An event that the user has done, although the old scheduler has deleted its outcome.
    fileprivate struct DeletedEvent {
        let event: DueEvent
        let restoredEvent: MovedTasks.RestoredEvent
    }

    /// A time at which the user can have done a task, although it has no outcome.
    private struct UncertainTime {
        /// The new id of the task.
        let task: String
        let range: Swift::Range<Date>
        /// The start of the event that was still to come, if the task has got another one at the end of this time.
        var replacedEvent: Date?

        /// Whether the user can have done this task when one that follows it got its next event.
        ///
        /// - Parameters:
        ///   - date: When the other one got it.
        ///   - event: The start of the event of the other one that was still to come.
        ///   - isFollowUp: Whether this task follows the other one too.
        func contains(_ date: Date, replacing event: Date, isFollowUp: Bool) -> Bool {
            // Both can have changed because of what the user did, one a moment after the other.
            guard range.lowerBound <= date, date.timeIntervalSince(range.upperBound) < MovingTasks.tolerance else {
                return false
            }
            if isFollowUp, let replacedEvent, range.upperBound.timeIntervalSince(date) < MovingTasks.tolerance {
                // Both have got another event at the same time, so the user did the one that was due first.
                return replacedEvent <= event
            }
            return true
        }
    }

    /// A task that follows others.
    private struct FollowUp {
        let id: String
        let newID: String
        /// The events of the versions that are due once, the first one first.
        let events: [DueEvent]
    }

    /// `StudyManager` creates the next events a moment after the user has done something. Within this time, both count as the same moment.
    nonisolated fileprivate static var tolerance: TimeInterval {
        60
    }

    /// Whether a version was created since the first date that the new tasks are about.
    private func belongsToCurrentTasks(_ version: EarlierTask) -> Bool {
        belongsToCurrentTasks(version.effectiveFrom)
    }

    /// Whether something happened since the first date that the new tasks are about.
    private func belongsToCurrentTasks(_ date: Date) -> Bool {
        earliestDate.map { $0 <= LocalDate(date) } ?? true
    }

    /// Reads a task that follows others.
    private func followUp(_ id: String, movingTo newID: String) throws -> FollowUp {
        let latest = try scheduler.context.fetch(FetchDescriptor<EarlierTask>(predicate: #Predicate { $0.id == id && $0.nextVersion == nil })).first
        let versions = latest.map { Array($0.allVersions) } ?? []
        var events: [DueEvent] = []
        for (index, version) in versions.enumerated() where version.schedule.recurrence == nil {
            let previous = index > 0 ? versions[index - 1] : nil
            let hasPrevious = previous != nil && previous?.schedule.recurrence == nil
            if hasPrevious, previous?.schedule.startDate == version.schedule.startDate {
                events[events.count - 1].versions.append(version)
            } else {
                if hasPrevious {
                    events[events.count - 1].successor = version
                }
                events.append(DueEvent(versions: [version]))
            }
        }
        return FollowUp(id: id, newID: newID, events: events)
    }

    /// The completions that the old scheduler has deleted.
    private func deletedCompletions(for user: String, outcomes: [Outcome]) throws -> [EarlierCompletion] {
        let newIDs = try allNewIDs
        return try deletedEvents(outcomes: outcomes).flatMap { id, events in
            guard let newID = newIDs[id] else {
                return [EarlierCompletion]()
            }
            return events
                .filter { belongsToCurrentTasks($0.restoredEvent.doneAt) }
                .map { EarlierCompletion(restoring: $0, as: newID, for: user) }
        }
    }

    /// The events whose outcomes the old scheduler has deleted although the user did them, and when, by the ids of their tasks.
    ///
    /// This is decided when a task moves. For one that has moved already, it is what was decided then.
    private func deletedEvents(outcomes: [Outcome]) throws -> [String: [DeletedEvent]] {
        let movedTasks = try scheduler.updateMovedTasks()
        let versionsWithOutcome = Set(outcomes.map(\.task.persistentModelID))
        var deletedEvents: [String: [DeletedEvent]] = [:]
        for (id, move) in movedTasks.moves where move.set == set && !move.restoredEvents.isEmpty {
            deletedEvents[id] = try followUp(id, movingTo: move.newID).events.compactMap { event in
                guard let restoredEvent = move.restoredEvents[event.id],
                      versionsWithOutcome.isDisjoint(with: event.versions.map(\.persistentModelID)) else {
                    return nil
                }
                return DeletedEvent(event: event, restoredEvent: restoredEvent)
            }
        }
        guard !movedTasks.isIncomplete else {
            return deletedEvents
        }
        let newIDs = try allNewIDs
        let followUps = try self.newIDs
            .filter { movedTasks.moves[$0.key] == nil && triggers[$0.value] != nil }
            .map { try followUp($0.key, movingTo: $0.value) }
        let restored = deletedEvents.flatMap { id, events in events.map { (task: newIDs[id] ?? "", date: $0.restoredEvent.doneAt) } }
        let done = outcomes.compactMap { outcome in newIDs[outcome.task.id].map { (task: $0, date: outcome.completionDate) } }
        let deletedTasks = movedTasks.lastDeletedOutcomes.compactMap { id, date in
            newIDs[id].map { UncertainTime(task: $0, range: .distantPast..<date) }
        }
        let otherTasks = Set(followUps.flatMap { triggers[$0.newID, default: [:]].keys })
        let changedTasks = try newIDs.filter { otherTasks.contains($0.value) }.flatMap { id, newID in
            try timesWithoutOutcome(of: id, movingTo: newID)
        }
        let others = self.deletedEvents(
            of: followUps,
            done: done + restored,
            uncertain: deletedTasks + changedTasks,
            versionsWithOutcome: versionsWithOutcome
        )
        return deletedEvents.merging(others) { $1 }
    }

    /// The times at which the user can have done a task, although it has no outcome and nothing else tells it.
    ///
    /// Whenever a task gets a new version, the old scheduler deletes the outcomes of all events that are still to come. So if the user did one of them before,
    /// nothing tells that any more.
    private func timesWithoutOutcome(of id: String, movingTo newID: String) throws -> [UncertainTime] {
        /// If the task follows itself, the number of days.
        let ownDays = triggers[newID]?[newID]
        // Since the task has moved, the user doesn't see new versions any more. If it was only registered after that, they have never seen it.
        let move = scheduler.movedTasks.moves[id]
        let movedAt = move?.date ?? (move == nil ? .distantFuture : .distantPast)
        let latest = try scheduler.context.fetch(FetchDescriptor<EarlierTask>(predicate: #Predicate { $0.id == id && $0.nextVersion == nil })).first
        return (latest.map { Array($0.allVersions) } ?? []).compactMap { version -> UncertainTime? in
            guard let next = version.nextVersion, version.effectiveFrom < movedAt else {
                return nil
            }
            let schedule = version.schedule
            let change = next.effectiveFrom
            guard schedule.recurrence == nil else {
                guard ownDays == nil else {
                    return nil
                }
                // The user does the events of the current day, and not those of all days that are still to come. One that takes the whole day has started already.
                let eventTimes = EventTimes(schedule)
                let day = LocalDate(change, in: eventTimes.timeZone)
                let start = max(version.effectiveFrom, eventTimes.timeZone.start(of: day))
                let otherEvents = schedule.duration.isAllDay ? [] : eventTimes.dates(in: change..<eventTimes.timeZone.start(of: day.adding(days: 1)))
                return !otherEvents.isEmpty && start < change ? UncertainTime(task: newID, range: start..<change) : nil
            }
            guard version.effectiveFrom < change, change <= schedule.startDate else {
                return nil
            }
            var range = version.effectiveFrom..<change
            if let ownDays {
                // It gets its next event as soon as the user has done it, and that tells it. Only on one day, the next event would have been the same one.
                let day = LocalDate(schedule.startDate).adding(days: -ownDays)
                range = range.clamped(to: TimeZone.current.start(of: day)..<TimeZone.current.start(of: day.adding(days: 1)))
            }
            let hasNextEvent = range.upperBound == change && next.schedule.recurrence == nil && next.schedule.startDate != schedule.startDate
            return range.isEmpty ? nil : UncertainTime(task: newID, range: range, replacedEvent: hasNextEvent ? schedule.startDate : nil)
        }
    }

    /// Finds out which events of tasks that follow others the user has done, although there is no outcome.
    ///
    /// If the user does a task before its time, and it follows itself, `StudyManager` creates its next event right away. This deletes the outcome, because the old
    /// scheduler doesn't allow one after the end of a version. But the next event shows that the user has done the task, and when.
    ///
    /// Nothing else is restored, because it wouldn't be certain. If the next event was created after the time of this one, there would still be an outcome.
    ///
    /// - Parameters:
    ///   - followUps: The tasks.
    ///   - done: What the user has done for certain, as the new ids of the tasks and the dates.
    ///   - uncertain: When the user can have done tasks without any trace of it.
    ///   - versionsWithOutcome: All versions with an outcome.
    private func deletedEvents(
        of followUps: [FollowUp],
        done: [(task: String, date: Date)],
        uncertain: [UncertainTime],
        versionsWithOutcome: Set<PersistentIdentifier>
    ) -> [String: [DeletedEvent]] {
        var done = done
        var deletedEvents: [String: [DeletedEvent]] = [:]
        let replacedEvents = followUps
            .filter { triggers[$0.newID]?[$0.newID] != nil }
            .flatMap { task in task.events.compactMap { event in event.successor.map { (task: task, event: event, successor: $0) } } }
            .filter { $0.successor.effectiveFrom <= $0.event.start }
            // Two devices with the same old data have to restore the same.
            .sorted { ($0.event.start, $0.task.id) < ($1.event.start, $1.task.id) }
        for (task, event, successor) in replacedEvents where versionsWithOutcome.isDisjoint(with: event.versions.map(\.persistentModelID)) {
            let doneAt = successor.effectiveFrom
            let otherTriggers = Set(triggers[task.newID, default: [:]].keys).subtracting([task.newID])
            // If several tasks have got a new event at the same time, the user did the one that has an outcome, or else the one that was due first.
            let isExplained = done.contains { other in
                otherTriggers.contains(other.task) && abs(doneAt.timeIntervalSince(other.date)) < Self.tolerance
            }
            // This task doesn't lead to another event of a trigger that doesn't follow it. So if both have got one, the user did the trigger.
            let isTriggerDone = replacedEvents.contains { other in
                otherTriggers.contains(other.task.newID) && triggers[other.task.newID]?[task.newID] == nil
                    && abs(doneAt.timeIntervalSince(other.successor.effectiveFrom)) < Self.tolerance
            }
            // If the outcome of a trigger can have been deleted, nothing tells whether the user has done that one or the task itself.
            let isUncertain = uncertain.contains { other in
                otherTriggers.contains(other.task)
                    && other.contains(doneAt, replacing: event.start, isFollowUp: triggers[other.task]?[task.newID] != nil)
            }
            guard !isExplained, !isTriggerDone, !isUncertain else {
                continue
            }
            done.append((task.newID, doneAt))
            if belongsToCurrentTasks(doneAt) {
                deletedEvents[task.id, default: []].append(DeletedEvent(event: event, restoredEvent: MovedTasks.RestoredEvent(doneAt: doneAt)))
            }
        }
        return deletedEvents
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension MovingTasks {
    /// Records that the user has just done an event of a task that has moved already, on a screen that is still open.
    ///
    /// If the task follows itself, `StudyManager` creates the next event right away, and that can delete the outcome before it is imported.
    static func recordCompletion(_ outcome: Outcome, in scheduler: Scheduler) throws {
        let event = firstVersionWithSameEvent(as: outcome.task).effectiveFrom
        let restoredEvent = MovedTasks.RestoredEvent(doneAt: outcome.completionDate, outcome: outcome.id)
        try scheduler.updateMovedTasks { movedTasks in
            if outcome.task.schedule.recurrence == nil {
                movedTasks.restore(event, of: outcome.task.id, restoredEvent)
            }
        }
    }

    /// The first version with the same event as a version that is due once.
    private static func firstVersionWithSameEvent(as version: EarlierTask) -> EarlierTask {
        var version = version
        while let previous = version.previousVersion, previous.schedule.recurrence == nil, previous.schedule.startDate == version.schedule.startDate {
            version = previous
        }
        return version
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension EarlierCompletion {
    /// A completion that the old scheduler has deleted.
    ///
    /// - Parameters:
    ///   - deleted: The event that was completed.
    ///   - newID: The new id of the task.
    ///   - user: The reference to the user.
    @MainActor
    fileprivate init(restoring deleted: MovingTasks.DeletedEvent, as newID: String, for user: String) {
        let versions = deleted.event.versions
        let task = versions[versions.count - 1]
        let times = EventTimes(task.schedule)
        let start = task.schedule.startDate
        // Two devices with the same old data have to write the same.
        let id = DerivedID.make(from: [user, task.id, String(Int64(versions[0].effectiveFrom.timeIntervalSince1970 * 1000))])
        self.init(
            // If the outcome was known, it can have been imported before it was deleted.
            id: deleted.restoredEvent.outcome.map { $0.uuidString.lowercased() } ?? id,
            task: newID,
            date: times.date(of: start),
            time: times.time(of: start),
            completedAt: deleted.restoredEvent.doneAt,
            timeZone: times.timeZone,
            origin: Origin(task: task.id, effectiveFrom: task.effectiveFrom, start: start, restoredFrom: versions.map(\.effectiveFrom)),
            createdAt: deleted.event.triggeredAt
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Outcome {
    /// The id of the completion that this outcome becomes.
    var completionID: String {
        id.uuidString.lowercased()
    }
}
#endif
