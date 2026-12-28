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
    /// The new ids of the tasks, by the ids that they have in the old scheduler.
    let newIDs: [String: String]
    /// The new ids of the tasks that follow others, each with the ids of those and the number of days since.
    let triggers: [String: [String: Int]]
    /// The first date that the new tasks are about. Everything before that belongs to other tasks, which had the same ids in the old scheduler.
    let earliestDate: LocalDate?
    /// The new ids of tasks that were due once before that date. They aren't stored, but the old scheduler doesn't show them any more.
    let tasksOfThePast: [String]
    /// Why the user skipped a task, or `nil` if they did it.
    let skipReason: @MainActor (Outcome) -> CodeableConcept?

    func adapt(_ definition: TaskDefinition, today: LocalDate, for user: String) throws -> TaskDefinition {
        try scheduler.userDidSignIn(user)
        let movedTasks = scheduler.movedTasks
        // The user has never seen a task in the old scheduler that had already moved for someone else.
        let ids = newIDs.filter { $0.value == definition.id && !movedTasks.hadMoved($0.key, beforeSignInOf: user) }.map(\.key)
        let versions = try scheduler.context.fetch(FetchDescriptor<EarlierTask>(
            predicate: #Predicate { ids.contains($0.id) },
            sortBy: [SortDescriptor(\.effectiveFrom)]
        ))
        if triggers[definition.id] != nil {
            var definition = definition
            // The user has done the first trigger on that day, so every follow-up that the old scheduler has shown is on that day or later.
            let dates = try ids.flatMap { id in
                try involvedTask(id, movingTo: definition.id).events.filter { belongs($0.versions[0], to: user) }.map(\.triggeredAt)
            }
            definition.firstDay = dates.min().map { LocalDate($0) } ?? definition.firstDay
            return definition
        }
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
        let outcomes = try scheduler.context.fetch(descriptor)
        let followUps = try followUps(of: user, outcomes: outcomes)
        var times: [PersistentIdentifier: EventTimes] = [:]
        return followUps.restored + outcomes.compactMap { outcome in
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
                origin: EarlierCompletion.Origin(task: task.id, effectiveFrom: task.effectiveFrom, start: outcome.occurrenceStartDate),
                skipReason: skipReason(outcome),
                triggeredAt: followUps.triggerDates[task.persistentModelID]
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

    /// A task that follows others, or that others follow.
    private struct InvolvedTask {
        let id: String
        let newID: String
        /// All versions, in the order in which they replaced each other.
        let versions: [EarlierTask]
        /// The events of the versions that are due once, the first one first.
        let events: [DueEvent]

        /// Whether the task was a repeating one at a point in time.
        func repeats(at date: Date) -> Bool {
            versions.last { $0.effectiveFrom < date }?.schedule.recurrence != nil
        }
    }

    /// An event that the user has done, although it has no outcome.
    private struct RestoredEvent {
        let task: InvolvedTask
        let event: DueEvent
        /// The version that was created because the user had done the event.
        let evidence: EarlierTask

        var doneAt: Date {
            evidence.effectiveFrom
        }
    }

    /// What the user has done, as far as the old scheduler knows, and what was restored until now.
    private struct Progress {
        private var completions: [(task: String, date: Date)]
        private var versions: Set<PersistentIdentifier>
        private(set) var restored: [RestoredEvent] = []

        init(_ outcomes: [Outcome], newIDs: [String: String]) {
            completions = outcomes.compactMap { outcome in newIDs[outcome.task.id].map { ($0, outcome.completionDate) } }
            versions = Set(outcomes.map(\.task.persistentModelID))
        }

        func isDone(_ event: DueEvent) -> Bool {
            event.versions.contains { versions.contains($0.persistentModelID) }
        }

        /// Whether a task can have got an event because the user did one of some others.
        ///
        /// `StudyManager` creates the events a moment after the user has done something, one after another.
        func hasTrigger(among tasks: some Sequence<String>, forEventAt date: Date) -> Bool {
            let tasks = Set(tasks)
            return completions.contains { tasks.contains($0.task) && abs(date.timeIntervalSince($0.date)) < 60 }
        }

        mutating func restore(_ event: RestoredEvent) {
            completions.append((event.task.newID, event.doneAt))
            versions.formUnion(event.event.versions.map(\.persistentModelID))
            restored.append(event)
        }
    }

    /// Whether a version was created while a user was signed in, and since the first date that the tasks are about.
    private func belongs(_ version: EarlierTask, to user: String) -> Bool {
        guard earliestDate.map({ $0 <= LocalDate(version.effectiveFrom) }) ?? true else {
            return false
        }
        let versions = Array(version.allVersions)
        guard let index = versions.firstIndex(where: { $0 === version }) else {
            return false
        }
        return scheduler.movedTasks.owner(ofVersionAt: index, in: versions.map(\.effectiveFrom), of: version.id)?.hasID(user) ?? true
    }

    /// Reads a task that follows others, or that others follow.
    private func involvedTask(_ id: String, movingTo newID: String) throws -> InvolvedTask {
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
        return InvolvedTask(id: id, newID: newID, versions: versions, events: events)
    }

    /// What the versions of all tasks say that follow others.
    ///
    /// If the user does a task before its time and it then gets a new version, `StudyManager` deletes the outcome. But the tasks that follow it still show that the
    /// user has done it. Only what must have been deleted in this way is restored.
    ///
    /// - Returns: The completions without an outcome, and when each version's event was triggered.
    private func followUps(
        of user: String,
        outcomes: [Outcome]
    ) throws -> (restored: [EarlierCompletion], triggerDates: [PersistentIdentifier: Date]) {
        guard !triggers.isEmpty else {
            return ([], [:])
        }
        let involved = Set(triggers.keys).union(triggers.values.flatMap(\.keys))
        // Two devices with the same old data have to restore the same, so the order must not be random.
        let tasks = try newIDs.filter { involved.contains($0.value) }.sorted { $0.key < $1.key }.map { try involvedTask($0.key, movingTo: $0.value) }
        var triggerDates: [PersistentIdentifier: Date] = [:]
        for event in tasks.filter({ triggers[$0.newID] != nil }).flatMap(\.events) {
            for version in event.versions {
                triggerDates[version.persistentModelID] = event.triggeredAt
            }
        }
        var progress = Progress(outcomes, newIDs: newIDs)
        restoreSeries(of: tasks, in: &progress)
        restoreTriggers(of: tasks, in: &progress)
        let restored = progress.restored.filter { belongs($0.evidence, to: user) }.map { restored in
            EarlierCompletion(
                restoring: restored.event.versions,
                as: restored.task.newID,
                at: restored.doneAt,
                triggeredAt: triggers[restored.task.newID] == nil ? nil : restored.event.triggeredAt,
                for: user
            )
        }
        return (restored, triggerDates)
    }

    /// Restores the events of tasks that follow themselves. The user has done one if the task got another event before its time.
    ///
    /// If it got one afterwards, the outcome wasn't deleted. So if there is none, the user has done something else that the task follows.
    private func restoreSeries(of tasks: [InvolvedTask], in progress: inout Progress) {
        let replaced = tasks
            .filter { triggers[$0.newID]?[$0.newID] != nil }
            .flatMap { task in
                task.events.compactMap { event in event.successor.map { RestoredEvent(task: task, event: event, evidence: $0) } }
            }
            .filter { $0.doneAt <= $0.event.start }
            // If several tasks have got a new event at the same time, the user did the one that was due first.
            .sorted { ($0.event.start, $0.task.id) < ($1.event.start, $1.task.id) }
        for candidate in replaced where !progress.isDone(candidate.event) {
            let others = triggers[candidate.task.newID, default: [:]].keys.filter { $0 != candidate.task.newID }
            if !progress.hasTrigger(among: others, forEventAt: candidate.doneAt) {
                progress.restore(candidate)
            }
        }
    }

    /// Restores what the user must have done because a task that follows it has got an event, if nothing else explains that.
    ///
    /// The outcome was only deleted if the user did it before its time, and if it got another text before that time too. The study can also have changed what the
    /// task follows, so the number of days has to be right.
    private func restoreTriggers(of tasks: [InvolvedTask], in progress: inout Progress) {
        let followUps = tasks
            .flatMap { task in task.events.map { (triggers: triggers[task.newID, default: [:]], event: $0) } }
            .filter { !$0.triggers.isEmpty }
            .sorted { $0.event.triggeredAt < $1.event.triggeredAt }
        for (triggers, followUp) in followUps where !progress.hasTrigger(among: triggers.keys, forEventAt: followUp.triggeredAt) {
            let date = followUp.triggeredAt
            let possibleTriggers = tasks.filter { triggers[$0.newID] != nil }
            // It isn't known which event of a repeating task the user did.
            guard !possibleTriggers.contains(where: { $0.repeats(at: date) }) else {
                continue
            }
            let candidate = possibleTriggers
                .filter { task in triggers[task.newID].map { LocalDate(date).adding(days: $0) == LocalDate(followUp.start) } ?? false }
                .compactMap { task in
                    task.events.last { $0.triggeredAt < date }.map { RestoredEvent(task: task, event: $0, evidence: followUp.versions[0]) }
                }
                .filter { !progress.isDone($0.event) }
                .filter { $0.event.versions.contains { date < $0.effectiveFrom && $0.effectiveFrom <= $0.schedule.startDate } }
                .min { ($0.event.start, $0.task.id) < ($1.event.start, $1.task.id) }
            if let candidate {
                progress.restore(candidate)
            }
        }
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
    ///   - triggeredAt: When the user did what the event follows, or `nil` if it doesn't follow anything.
    ///   - user: The reference to the user.
    @MainActor
    fileprivate init(restoring versions: [GroveScheduler::Task], as newID: String, at date: Date, triggeredAt: Date?, for user: String) {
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
            origin: Origin(task: task.id, effectiveFrom: task.effectiveFrom, start: start, isRestored: true),
            triggeredAt: triggeredAt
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
