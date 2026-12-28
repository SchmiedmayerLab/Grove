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
import SwiftData


/// Reads the tasks of the old scheduler that move to a task set of the new one.
///
/// This implements `docs/fhir-scheduler/migration.md`.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
struct MovingTasks: EarlierScheduler {
    private typealias EarlierTask = GroveScheduler::Task

    let scheduler: Scheduler
    /// The new ids of the tasks, by the ids that they have in the old scheduler.
    let newIDs: [String: String]
    /// The first date that the new tasks are about. Everything before that belongs to other tasks, which had the same ids in the old scheduler.
    let earliestDate: LocalDate?
    /// The new ids of tasks that were due once before that date. They aren't stored, but the old scheduler doesn't show them any more.
    let tasksOfThePast: [String]

    func adapt(_ definition: TaskDefinition, today: LocalDate, for user: String) throws -> TaskDefinition {
        try scheduler.userDidSignIn(user)
        let movedTasks = scheduler.movedTasks
        // The user has never seen a task in the old scheduler that had already moved for someone else.
        let ids = newIDs.filter { $0.value == definition.id && !movedTasks.hadMoved($0.key, beforeSignInOf: user) }.map(\.key)
        let versions = try scheduler.context.fetch(FetchDescriptor<EarlierTask>(
            predicate: #Predicate { ids.contains($0.id) },
            sortBy: [SortDescriptor(\.effectiveFrom)]
        ))
        guard let latest = versions.last else {
            return definition
        }
        /// The day on which the user signed in, if someone else has used the old scheduler before.
        let signInDay = movedTasks.users.first { $0.hasID(user) }?.since.map { LocalDate($0) }
        let isOnce = definition.schedule.rhythm == .once
        if isOnce, let signInDay, LocalDate(latest.effectiveFrom) < signInDay {
            // It was created for someone else, and was due for them.
            return definition
        }
        if tasksOfThePast.contains(definition.id) {
            return definition
        }
        var definition = definition
        if definition.schedule.start == .whenRegistered, let startDate = startDate(of: definition.schedule, replacing: versions, today: today) {
            definition.schedule.start = .initially(startDate)
        }
        if definition.firstDay == nil, let firstDay = firstDay(of: definition, replacing: versions, today: today) {
            definition.firstDay = isOnce ? firstDay : max(firstDay, signInDay ?? firstDay, definition.earliestDay ?? firstDay)
        }
        return definition
    }

    func completions(of user: String) throws -> [EarlierCompletion] {
        try scheduler.userDidSignIn(user)
        var descriptor = FetchDescriptor<Outcome>()
        descriptor.relationshipKeyPathsForPrefetching = [\.task]
        var times: [PersistentIdentifier: EventTimes] = [:]
        return try scheduler.context.fetch(descriptor).compactMap { outcome in
            let task = outcome.task
            guard let newID = newIDs[task.id], scheduler.isOutcome(outcome, of: user) else {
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
                origin: EarlierCompletion.Origin(task: task.id, effectiveFrom: task.effectiveFrom, start: outcome.occurrenceStartDate)
            )
        }
    }

    func didImportCompletions(of tasks: Set<String>) throws {
        try scheduler.updateMovedTasks { movedTasks in
            for (id, newID) in newIDs {
                if tasks.contains(newID) || tasksOfThePast.contains(newID) {
                    movedTasks.insert(id)
                } else if movedTasks.users.count == 1 {
                    // The server has refused the task after it had moved, so the user gets the old one back. If the device had several users, it can
                    // have moved for another one of them.
                    movedTasks.remove(id)
                }
            }
        }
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
        let startDate = schedule.startDate(stored: nil, today: today)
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


@available(iOS 18, macOS 15, watchOS 11, *)
extension Outcome {
    /// The id of the completion that this outcome becomes.
    var completionID: String {
        id.uuidString.lowercased()
    }
}
#endif
