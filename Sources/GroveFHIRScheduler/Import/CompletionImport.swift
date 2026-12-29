//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import ModelsR4


/// Finds the occurrences of completions that come from another scheduler.
///
/// This implements "Converting a completion" in `docs/fhir-scheduler/migration.md`.
@available(iOS 18, macOS 15, watchOS 11, *)
struct CompletionImport: Sendable {
    /// The exact text for the user's reference.
    let subject: String
    /// The system of the identifiers of all registered tasks.
    let identifierSystem: String
    /// The current date on this device.
    let today: LocalDate
    /// The current time on this device.
    let now: DateTime

    /// The resources for all completions that aren't stored yet.
    ///
    /// If only some of them can be stored, the next import gives the same result, because it assigns the others in the same order.
    ///
    /// - Parameters:
    ///   - completions: All completions of the other scheduler, also those that are stored already.
    ///   - state: What is stored. A task without any version is left out, because its completions would have nothing to point to.
    func resources(for completions: [EarlierCompletion], in state: SchedulerState) -> [ModelsR4.Task] {
        // A completion that was restored must never replace what was imported for the same event, such as that the user has skipped it.
        let allCompletions = completions.sorted { ($0.completedAt, $0.id) < ($1.completedAt, $1.id) }
        let completions = completions.filter { completion in
            state.recordIDs.contains(completion.id) || state.importedVersions.isDisjoint(with: completion.origin.restoredVersions)
        }
        var state = state
        var resources: [ModelsR4.Task] = []
        var followUps: [(completion: EarlierCompletion, trigger: EarlierCompletion?)] = []
        for (id, completions) in Dictionary(grouping: completions, by: \.task).sorted(by: { $0.key < $1.key }) {
            let task = TaskIdentifier(system: identifierSystem, value: id)
            guard let history = state.histories[task], completions.contains(where: { !state.recordIDs.contains($0.id) }) else {
                continue
            }
            var others: [EarlierCompletion] = []
            for completion in completions {
                let trigger = trigger(of: completion, in: history, among: allCompletions)
                if trigger != nil || schedule(for: completion, in: history)?.triggers.isEmpty == false {
                    followUps.append((completion, trigger))
                } else {
                    others.append(completion)
                }
            }
            // They must not take the date and time of one that is assigned later.
            let reserved = followUps.filter { $0.completion.task == id }.map { ownOccurrence(of: $0.completion) }
            resources += self.resources(for: others, of: task, in: history, imported: state.recordIDs, reserved: Set(reserved))
        }
        state.add(resources)
        // Each of these can lead to the next one, so they have to be assigned in the order in which the user did them.
        followUps.removeAll { state.recordIDs.contains($0.completion.id) }
        followUps.sort { ($0.completion.completedAt, $0.completion.id) < ($1.completion.completedAt, $1.completion.id) }
        for (completion, trigger) in followUps {
            let task = TaskIdentifier(system: identifierSystem, value: completion.task)
            guard let history = state.histories[task] else {
                continue
            }
            let occurrence = followUp(for: completion, after: trigger, of: task, in: state)
            if let resource = resource(for: completion, of: occurrence, in: history) {
                state.add([resource])
                resources.append(resource)
            }
        }
        return resources
    }

    /// The resources for the completions of a task that doesn't follow others.
    private func resources(
        for completions: [EarlierCompletion],
        of task: TaskIdentifier,
        in history: TaskHistory,
        imported: Set<String>,
        reserved: Set<TaskOccurrence.ID>
    ) -> [ModelsR4.Task] {
        var resources: [ModelsR4.Task] = []
        let ids = Set(completions.map(\.id))
        /// The occurrences that already have a completion from this device.
        var taken = Set(history.records.values.joined().filter { ids.contains($0.id) }.map(\.occurrence))
        func add(_ completion: EarlierCompletion, of occurrence: TaskOccurrence.ID) {
            taken.insert(occurrence)
            resources += resource(for: completion, of: occurrence, in: history).map { [$0] } ?? []
        }
        var remaining: [EarlierCompletion] = []
        for completion in completions where !imported.contains(completion.id) {
            let occurrence = TaskOccurrence.ID(task: task, date: completion.date, time: completion.time)
            if history.scheduledOccurrences(of: task, on: completion.date).contains(occurrence) {
                add(completion, of: occurrence)
            } else {
                remaining.append(completion)
            }
        }
        for completion in remaining.sorted(by: { ($0.origin.start, $0.id) < ($1.origin.start, $1.id) }) {
            let occurrence = nearestOccurrence(to: completion, of: task, in: history, without: taken.union(reserved))
                // It is still shown, on its own date (R7).
                ?? TaskOccurrence.ID(task: task, date: completion.date, time: completion.time)
            add(completion, of: occurrence)
        }
        return resources
    }

    /// The schedule that applies on the date of a completion, or else the latest one.
    private func schedule(for completion: EarlierCompletion, in history: TaskHistory) -> StoredSchedule? {
        (history.version(on: completion.date) ?? StoredTask(history).latest)?.supported?.storedSchedule
    }

    /// The completion because of which the other scheduler has created an event, if the task follows it here.
    private func trigger(of completion: EarlierCompletion, in history: TaskHistory, among completions: [EarlierCompletion]) -> EarlierCompletion? {
        let triggers = history.triggers
        guard let createdAt = completion.createdAt, !triggers.isEmpty else {
            return nil
        }
        /// How long after another completion the event was created.
        func delay(after other: EarlierCompletion) -> TimeInterval {
            createdAt.timeIntervalSince(other.completedAt)
        }
        return completions
            .filter { $0.id != completion.id && triggers.contains(TaskIdentifier(system: identifierSystem, value: $0.task)) }
            // The other scheduler creates it a moment later. A completion that was restored has the time of an event, and several are created one after another.
            .filter { (-1..<60).contains(delay(after: $0)) }
            .min { abs(delay(after: $0)) < abs(delay(after: $1)) }
    }

    /// The occurrence for the completion of a task that follows others.
    ///
    /// The old date doesn't help, because a study can have changed the number of days since. But the event was created in the moment in which the user did what
    /// it follows, and that belongs to an occurrence here.
    private func followUp(
        for completion: EarlierCompletion,
        after trigger: EarlierCompletion?,
        of task: TaskIdentifier,
        in state: SchedulerState
    ) -> TaskOccurrence.ID {
        let history = state.histories[task] ?? TaskHistory()
        if let trigger, let followUp = occurrence(of: trigger, in: state).flatMap({ history.followUps.occurrences[$0] }) {
            return followUp
        }
        // It is still shown, and it can still lead to others (R7). If the trigger isn't known, the day can be calculated.
        guard trigger == nil, let createdAt = completion.createdAt, let schedule = schedule(for: completion, in: history),
              let days = schedule.triggers.map(\.days).min(), let date = LocalDate(createdAt, in: completion.timeZone).adding(days: days),
              history.version(on: date)?.supported?.storedSchedule == schedule else {
            return ownOccurrence(of: completion)
        }
        return TaskOccurrence.ID(task: task, date: date, time: schedule.occurrenceTimes[0])
    }

    /// The occurrence on the old date and at the old time of a completion.
    private func ownOccurrence(of completion: EarlierCompletion) -> TaskOccurrence.ID {
        TaskOccurrence.ID(task: TaskIdentifier(system: identifierSystem, value: completion.task), date: completion.date, time: completion.time)
    }

    /// The occurrence for which a completion of the other scheduler was imported, or `nil` if it wasn't, or if the user has undone it since.
    private func occurrence(of completion: EarlierCompletion, in state: SchedulerState) -> TaskOccurrence.ID? {
        let records = state.histories[TaskIdentifier(system: identifierSystem, value: completion.task)]?.records.values.joined()
        let versions = completion.origin.restoredVersions
        return records?.first { record in
            // What was imported for the same event before stands in for a completion that is only restored.
            record.id == completion.id || record.earlierVersion.map(versions.contains) ?? false
        }?.occurrence
    }

    /// The free occurrence for a completion that doesn't fit any occurrence exactly.
    private func nearestOccurrence(
        to completion: EarlierCompletion,
        of task: TaskIdentifier,
        in history: TaskHistory,
        without taken: Set<TaskOccurrence.ID>
    ) -> TaskOccurrence.ID? {
        /// The number of seconds between the completion and an occurrence. An occurrence that takes the whole day starts at midnight.
        func distance(to occurrence: TaskOccurrence.ID) -> Int64 {
            let days = occurrence.date.dayNumber - completion.date.dayNumber
            return abs(days * 86_400 + Int64((occurrence.time ?? .midnight).secondOfDay - (completion.time ?? .midnight).secondOfDay))
        }
        // A task that is due once is done, also if it has moved to another day since. If that day isn't over, the user should do it again (D18).
        // The time zone of such a task is unknown, so its old date can be wrong by one day.
        let oneTimeSchedules = history.versions.compactMap { $0.supported?.storedSchedule }.filter { $0.rhythm == .once }
        let oneTimeDates = oneTimeSchedules.compactMap(\.startDate)
            // The version that applies there can also repeat, or follow others.
            .filter { date in
                (history.version(on: date)?.supported?.storedSchedule).map { $0.rhythm == .once && $0.triggers.isEmpty } ?? false
            }
            .filter { $0 < today || abs($0.dayNumber - completion.date.dayNumber) <= 1 }
        return Set(oneTimeDates + [completion.date])
            .flatMap { history.scheduledOccurrences(of: task, on: $0) }
            .filter { !taken.contains($0) }
            .min { lhs, rhs in
                let (lhsDistance, rhsDistance) = (distance(to: lhs), distance(to: rhs))
                return lhsDistance == rhsDistance ? lhs < rhs : lhsDistance < rhsDistance
            }
    }

    /// The resource for a completion, or `nil` if it can't be stored.
    private func resource(for completion: EarlierCompletion, of occurrence: TaskOccurrence.ID, in history: TaskHistory) -> ModelsR4.Task? {
        let stored = StoredTask(history)
        // If no version applies on the date of the occurrence, another one stands in for it.
        let versions = [
            history.version(on: occurrence.date),
            stored.latest,
            stored.lastWritten,
            history.versions.max { $1.wasWritten(after: $0) }
        ]
        guard let version = versions.lazy.compactMap(\.self).first(where: { $0.id.isFHIRID }),
              // This only fails for a date that FHIR can't express.
              let completedAt = try? ExchangeInstant.fhirDateTime(completion.completedAt, offsetIn: completion.timeZone) else {
            return nil
        }
        var resource = ModelsR4.Task(
            status: completion.skipReason == nil ? .completed : .cancelled,
            of: occurrence,
            id: completion.id,
            versionID: version.id,
            subject: subject,
            at: completedAt,
            writtenAt: now,
            reason: completion.skipReason
        )
        resource.extension? += completion.origin.fhirExtension(in: completion.timeZone).map { [$0] } ?? []
        return resource
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension EarlierCompletion.Origin {
    /// The extension for this origin. It leaves out what FHIR can't express, such as `Date.distantPast`, because it is only information.
    fileprivate func fhirExtension(in timeZone: TimeZone) -> ModelsR4.Extension? {
        var parts = task.isEmpty ? [] : [Extension(url: SchedulerFormat.Part.task, value: .string(FHIRPrimitive(FHIRString(task))))]
        for (url, date) in [(SchedulerFormat.Part.effectiveFrom, effectiveFrom), (SchedulerFormat.Part.start, start)] {
            if let dateTime = try? ExchangeInstant.fhirDateTime(date, offsetIn: timeZone) {
                parts.append(Extension(url: url, value: .dateTime(FHIRPrimitive(dateTime))))
            }
        }
        if !restoredFrom.isEmpty {
            parts.append(Extension(url: SchedulerFormat.Part.restored, value: .boolean(true)))
        }
        return parts.isEmpty ? nil : Extension(extension: parts, url: SchedulerFormat.Extension.migratedFrom)
    }
}
