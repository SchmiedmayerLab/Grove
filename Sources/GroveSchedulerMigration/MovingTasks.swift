//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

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
    private typealias EarlierTask = GroveScheduler::Task

    let scheduler: Scheduler
    /// The URI of the task set.
    let set: String
    /// The new ids of the tasks, by the ids that they have in the old scheduler.
    let newIDs: [String: String]
    /// The beginning of the ids that all tasks of the study have in the old scheduler, also those that the study doesn't have any more.
    let studyPrefix: String
    /// The new ids of the tasks that follow others, each with the ids of those.
    let triggers: [String: Set<String>]
    /// The first date that the new tasks are about. Everything before that belongs to other tasks, which had the same ids in the old scheduler.
    let earliestDate: LocalDate?
    /// The new ids of tasks that were due once before that date. They aren't stored, but the old scheduler doesn't show them any more.
    let tasksOfThePast: [String]
    /// Why the user skipped a task, or `nil` if they did it.
    let skipReason: @MainActor (Outcome) -> CodeableConcept?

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
            let movedTasks = try scheduler.updateMovedTasks()
            let moveDates = movedTasks.moves.compactMap { id, move -> LocalDate? in
                guard move.set == set, move.newID != definition.id, let date = move.date.map({ LocalDate($0) }) else {
                    return nil
                }
                // The study can have removed the task since. Then only the date tells whether it belongs to the current enrollment.
                let isCurrent = newIDs[id].map { $0 == move.newID } ?? earliestDate.map { date > $0 } ?? true
                return isCurrent ? date : nil
            }
            let moveDate = moveDates.min()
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
        let movedTasks = try scheduler.updateMovedTasks()
        // The study can have removed a task, or changed its component, since it has moved.
        let allNewIDs = newIDs.merging(movedTasks.moves.filter { $0.value.set == set }.mapValues(\.newID)) { current, _ in current }
        var descriptor = FetchDescriptor<Outcome>()
        descriptor.relationshipKeyPathsForPrefetching = [\.task]
        let outcomes = try scheduler.context.fetch(descriptor)
        var times: [PersistentIdentifier: EventTimes] = [:]
        return try deletedCompletions(for: user, without: movedTasks, outcomes: outcomes) + outcomes.compactMap { outcome in
            let task = outcome.task
            guard let newID = allNewIDs[task.id] else {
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
                createdAt: task.schedule.recurrence == nil ? firstVersionWithSameEvent(as: task).effectiveFrom : nil
            )
        }
    }

    func didImport(_ completions: Set<String>, of tasks: Set<String>, isConfirmed: Bool) throws {
        // A task that has only just moved can still be on a screen.
        let unusedTasks = scheduler.tasksMovedBeforeStart
        let ids = Array(newIDs.keys)
        let latestVersions = FetchDescriptor<EarlierTask>(predicate: #Predicate { ids.contains($0.id) && $0.nextVersion == nil })
        let existingIDs = Set(try scheduler.context.fetch(latestVersions).filter(belongsToCurrentTasks).map(\.id))
        let movedTasks = try scheduler.updateMovedTasks { movedTasks in
            for (id, newID) in newIDs {
                guard tasks.contains(newID) || tasksOfThePast.contains(newID) else {
                    // The server has refused the task after it had moved, so the user gets the old one back.
                    movedTasks.remove(id)
                    continue
                }
                movedTasks.insert(id, as: newID, in: set, at: existingIDs.contains(id) ? .now : nil)
                if isConfirmed, unusedTasks.contains(id) {
                    movedTasks.finish(id)
                }
            }
        }
        if isConfirmed {
            try deleteTasks(movedTasks.finished.intersection(newIDs.keys).intersection(unusedTasks), importedAs: completions)
        }
    }

    /// Whether the old scheduler has a version of a task of the study that belongs to the current enrollment.
    private func hasStudyTask(exceptFor ids: [String] = [], createdBefore date: LocalDate? = nil) throws -> Bool {
        let prefix = studyPrefix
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
    private struct DueEvent {
        /// The versions with this event. There are several if something else about the task has changed.
        var versions: [EarlierTask]
        /// The version that replaced this event with another one, if there is one.
        var successor: EarlierTask?

        /// When the task got this event, because the user did what it follows.
        var triggeredAt: Date {
            versions[0].effectiveFrom
        }

        var start: Date {
            versions[0].schedule.startDate
        }
    }

    /// A task that follows others.
    private struct FollowUp {
        let id: String
        let newID: String
        /// The events of the versions that are due once, the first one first.
        let events: [DueEvent]
    }

    /// Whether a version was created since the first date that the new tasks are about.
    private func belongsToCurrentTasks(_ version: EarlierTask) -> Bool {
        earliestDate.map { $0 <= LocalDate(version.effectiveFrom) } ?? true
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

    /// The first version with the same event as a version that is due once.
    private func firstVersionWithSameEvent(as version: EarlierTask) -> EarlierTask {
        var version = version
        while let previous = version.previousVersion, previous.schedule.recurrence == nil, previous.schedule.startDate == version.schedule.startDate {
            version = previous
        }
        return version
    }

    /// The completions that the old scheduler has deleted.
    ///
    /// If the user does a task before its time, and it follows itself, `StudyManager` creates its next event right away. This deletes the outcome, because the old
    /// scheduler doesn't allow one after the end of a version. But the next event shows that the user has done the task, and when.
    ///
    /// Nothing else is restored, because it wouldn't be certain. If the next event was created after the time of this one, there would still be an outcome. For the
    /// same reason, nothing is restored any more once the migration has deleted something itself.
    private func deletedCompletions(for user: String, without movedTasks: MovedTasks, outcomes: [Outcome]) throws -> [EarlierCompletion] {
        guard !movedTasks.isIncomplete else {
            return []
        }
        // If a trigger can have been deleted already, nothing tells whether the user has done that one or the task itself.
        let finished = movedTasks.finished
        let finishedTriggers = Set(finished.compactMap { newIDs[$0] })
        let followUps = try newIDs
            .filter { !finished.contains($0.key) && triggers[$0.value]?.subtracting([$0.value]).isDisjoint(with: finishedTriggers) == true }
            .map { try followUp($0.key, movingTo: $0.value) }
        let versionsWithOutcome = Set(outcomes.map(\.task.persistentModelID))
        var done = outcomes.compactMap { outcome in newIDs[outcome.task.id].map { (task: $0, date: outcome.completionDate) } }
        var restored: [EarlierCompletion] = []
        let replacedEvents = followUps
            .filter { triggers[$0.newID]?.contains($0.newID) == true }
            .flatMap { task in task.events.compactMap { event in event.successor.map { (task: task, event: event, successor: $0) } } }
            .filter { $0.successor.effectiveFrom <= $0.event.start }
            // Two devices with the same old data have to restore the same.
            .sorted { ($0.event.start, $0.task.id) < ($1.event.start, $1.task.id) }
        for (task, event, successor) in replacedEvents where versionsWithOutcome.isDisjoint(with: event.versions.map(\.persistentModelID)) {
            let doneAt = successor.effectiveFrom
            // If several tasks have got a new event at the same time, the user did the one that has an outcome, or else the one that was due first.
            let isExplained = done.contains { other in
                other.task != task.newID && triggers[task.newID]?.contains(other.task) == true && abs(doneAt.timeIntervalSince(other.date)) < 60
            }
            guard !isExplained else {
                continue
            }
            done.append((task.newID, doneAt))
            if belongsToCurrentTasks(successor) {
                restored.append(EarlierCompletion(restoring: event.versions, as: task.newID, at: doneAt, createdAt: event.triggeredAt, for: user))
            }
        }
        return restored
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension EarlierCompletion {
    /// A completion that the old scheduler has deleted.
    ///
    /// - Parameters:
    ///   - versions: The versions of the task with the event that was completed, the first one first.
    ///   - newID: The new id of the task.
    ///   - date: When the user completed the event.
    ///   - createdAt: When the event was created, because the user did what it follows.
    ///   - user: The reference to the user.
    @MainActor
    fileprivate init(restoring versions: [GroveScheduler::Task], as newID: String, at date: Date, createdAt: Date, for user: String) {
        let task = versions[versions.count - 1]
        let times = EventTimes(task.schedule)
        let start = task.schedule.startDate
        self.init(
            // Two devices with the same old data have to write the same.
            id: DerivedID.make(from: [user, task.id, String(Int64(versions[0].effectiveFrom.timeIntervalSince1970 * 1000))]),
            task: newID,
            date: times.date(of: start),
            time: times.time(of: start),
            completedAt: date,
            timeZone: times.timeZone,
            origin: Origin(task: task.id, effectiveFrom: task.effectiveFrom, start: start, restoredFrom: versions.map(\.effectiveFrom)),
            createdAt: createdAt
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
