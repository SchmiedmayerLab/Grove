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
    ///   - versions: All versions that this device has of the tasks that follow others.
    ///   - state: What is stored. A task without any version is left out, because its completions would have nothing to point to.
    func resources(for completions: [EarlierCompletion], versions: Set<EarlierVersion>, in state: SchedulerState) -> [ModelsR4.Task] {
        // A completion that was restored must never replace what was imported for the same event, such as that the user has skipped it.
        let completions = completions.filter { completion in
            state.recordIDs.contains(completion.id) || !completion.origin.restoredFrom.contains { date in
                EarlierVersion(of: completion.origin.task, from: date).map(state.importedVersions.contains) ?? false
            }
        }
        var state = state
        var resources: [ModelsR4.Task] = []
        var followUps: [EarlierCompletion] = []
        for (id, completions) in Dictionary(grouping: completions, by: \.task).sorted(by: { $0.key < $1.key }) {
            let task = TaskIdentifier(system: identifierSystem, value: id)
            guard let history = state.histories[task], completions.contains(where: { !state.recordIDs.contains($0.id) }) else {
                continue
            }
            // The task can have followed others only in some of its versions.
            let (relative, others) = completions.reduce(into: ([EarlierCompletion](), [EarlierCompletion]())) { result, completion in
                let triggers = history.version(on: completion.date)?.supported?.storedSchedule.triggers
                if triggers.map({ !$0.isEmpty }) ?? (completion.triggeredAt != nil) {
                    result.0.append(completion)
                } else {
                    result.1.append(completion)
                }
            }
            resources += self.resources(for: others, of: task, in: history, imported: state.recordIDs)
            followUps += relative
        }
        // Each of these can lead to the next one, so they have to be assigned in the order in which the user did them.
        state.add(resources)
        for completion in followUps.filter({ !state.recordIDs.contains($0.id) }).sorted(by: { ($0.completedAt, $0.id) < ($1.completedAt, $1.id) }) {
            let task = TaskIdentifier(system: identifierSystem, value: completion.task)
            guard let history = state.histories[task] else {
                continue
            }
            let occurrence = followUp(for: completion, of: task, in: history, versions: versions)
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
        imported: Set<String>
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
            let occurrence = nearestOccurrence(to: completion, of: task, in: history, without: taken)
                // It is still shown, on its own date (R7).
                ?? TaskOccurrence.ID(task: task, date: completion.date, time: completion.time)
            add(completion, of: occurrence)
        }
        return resources
    }

    /// The occurrence for the completion of a task that follows others.
    ///
    /// The old date doesn't help, because a study can have changed the number of days since. What the event followed is the same in both schedulers.
    ///
    /// - Parameter versions: All versions that this device has of the tasks that follow others.
    private func followUp(
        for completion: EarlierCompletion,
        of task: TaskIdentifier,
        in history: TaskHistory,
        versions: Set<EarlierVersion>
    ) -> TaskOccurrence.ID {
        let triggerDay = completion.triggeredAt.map { LocalDate($0, in: completion.timeZone) }
        func distance(to date: LocalDate) -> Int64 {
            let days = if let triggerDay {
                (history.followUps[date]?.triggerDays ?? []).map { $0.dayNumber - triggerDay.dayNumber }
            } else {
                [date.dayNumber - completion.date.dayNumber]
            }
            return days.map(abs).min() ?? .max
        }
        let imported = history.records.values.joined().filter { $0.earlierVersion != nil }
        let taken = Set(imported.filter { $0.earlierVersion.map(versions.contains) ?? false }.map(\.occurrence))
        // Another device can have done the same one. But a day away, it would be the one before or after it.
        let takenByAnyDevice = Set(imported.map(\.occurrence))
        let nearest = history.followUps.keys
            // In another time zone, the user can have done the trigger on another day.
            .filter { distance(to: $0) <= 1 }
            .flatMap { history.scheduledOccurrences(of: task, on: $0) }
            .filter { !(distance(to: $0.date) == 0 ? taken : takenByAnyDevice).contains($0) }
            .min { (distance(to: $0.date), $0) < (distance(to: $1.date), $1) }
        if let nearest {
            return nearest
        }
        // It is still shown, and it can still lead to others (R7).
        let schedules = [history.version(on: completion.date), StoredTask(history).latest].compactMap { $0?.supported?.storedSchedule }
        guard let triggerDay, let schedule = schedules.first(where: { !$0.triggers.isEmpty }),
              let date = schedule.triggers.compactMap({ triggerDay.adding(days: $0.days) }).min() else {
            return TaskOccurrence.ID(task: task, date: completion.date, time: completion.time)
        }
        return TaskOccurrence.ID(task: task, date: date, time: schedule.occurrenceTimes[0])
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
