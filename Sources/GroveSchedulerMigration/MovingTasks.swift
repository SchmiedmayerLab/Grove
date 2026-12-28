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

    func adapt(_ definition: TaskDefinition, today: LocalDate, for user: String) throws -> TaskDefinition {
        let ids = newIDs.filter { $0.value == definition.id }.map(\.key)
        let versions = try scheduler.context.fetch(FetchDescriptor<EarlierTask>(
            predicate: #Predicate { ids.contains($0.id) },
            sortBy: [SortDescriptor(\.effectiveFrom)]
        ))
        guard !versions.isEmpty, try belongs(to: user) else {
            return definition
        }
        var definition = definition
        if definition.schedule.start == .whenRegistered, let startDate = startDate(of: definition.schedule, replacing: versions) {
            definition.schedule.start = .initially(startDate)
        }
        definition.firstDay = definition.firstDay ?? firstDay(of: definition, replacing: versions, today: today)
        return definition
    }

    func completions(of user: String) throws -> [EarlierCompletion] {
        guard try belongs(to: user) else {
            return []
        }
        var descriptor = FetchDescriptor<Outcome>()
        descriptor.relationshipKeyPathsForPrefetching = [\.task]
        var times: [PersistentIdentifier: EventTimes] = [:]
        return try scheduler.context.fetch(descriptor).compactMap { outcome in
            let task = outcome.task
            guard let newID = newIDs[task.id] else {
                return nil
            }
            // Reading a schedule is slow, and many outcomes have the same one.
            let eventTimes = times[task.persistentModelID] ?? EventTimes(task.schedule)
            times[task.persistentModelID] = eventTimes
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
        try scheduler.updateMovedTasks { $0.ids.formUnion(newIDs.filter { tasks.contains($0.value) }.keys) }
    }

    /// Whether the data of the old scheduler belongs to a user. The first user who asks gets it.
    private func belongs(to user: String) throws -> Bool {
        if scheduler.movedTasks.owner == user {
            return true
        }
        if scheduler.movedTasks.owner != nil {
            // Without any outcomes, nothing of the last user is left. Everything that the old scheduler records from now on belongs to this one.
            var descriptor = FetchDescriptor<Outcome>()
            descriptor.fetchLimit = 1
            guard try scheduler.context.fetchIdentifiers(descriptor).isEmpty else {
                return false
            }
        }
        try scheduler.updateMovedTasks { $0.owner = user }
        return true
    }

    /// The date from which a task counts in the old scheduler, such as for "every 2 weeks".
    ///
    /// Some apps let their tasks start today whenever they are launched, which creates a new version every day. The rhythm of the last version counts, but
    /// the date is the earliest one that gives the same rhythm, so that the task has a past.
    private func startDate(of schedule: TaskSchedule, replacing versions: [EarlierTask]) -> LocalDate? {
        let dates = versions.compactMap(\.firstDate)
        guard let latest = dates.last else {
            return nil
        }
        // Rhythms that agree for four years, which contain a leap year, agree for longer too.
        let range = latest...latest.adding(days: 4 * 366)
        let occurrences = schedule.numberOfOccurrences(in: range, startDate: latest)
        return dates.sorted().first { $0 >= latest || schedule.numberOfOccurrences(in: range, startDate: $0) == occurrences }
    }

    /// The first day on which the user could do a task, as far as the new schedule describes that correctly.
    ///
    /// The new scheduler only knows the current schedule. If the task was due on other dates before, the user would see occurrences as missed that never
    /// existed. So the task only applies from the day after the last difference.
    private func firstDay(of definition: TaskDefinition, replacing versions: [EarlierTask], today: LocalDate) -> LocalDate? {
        let startDate = definition.schedule.startDate(stored: nil, today: today)
        guard definition.schedule.rhythm != .once else {
            // It stays open until the user does it, and the completion of an earlier version needs an occurrence.
            return startDate
        }
        var earlier: [LocalDate: Int] = [:]
        for version in versions {
            // The old scheduler shows events from before the first version, but not from before any other.
            let start = version.previousVersion == nil ? .distantPast : version.effectiveFrom
            let end = min(version.nextVersion?.effectiveFrom ?? .distantFuture, .now)
            guard start < end else {
                continue
            }
            let eventTimes = EventTimes(version.schedule)
            for event in version.schedule.occurrences(in: start..<end) {
                earlier[eventTimes.date(of: event.start), default: 0] += 1
            }
        }
        let yesterday = today.adding(days: -1)
        guard let first = earlier.keys.min(), first <= yesterday else {
            return nil
        }
        let current = definition.schedule.numberOfOccurrences(in: first...yesterday, startDate: startDate)
        let lastDifference = Set(earlier.keys).union(current.keys).filter { $0 <= yesterday && earlier[$0] != current[$0] }.max()
        return lastDifference?.adding(days: 1) ?? first
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveScheduler::Task {
    /// The local date of the first event, also if it lies before this version.
    fileprivate var firstDate: LocalDate? {
        schedule.occurrences().first { _ in true }.map { EventTimes(schedule).date(of: $0.start) }
    }
}
#endif
