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
    /// Those that fit an occurrence exactly come first. If only some of them can be stored, the next import therefore gives the same result.
    ///
    /// - Parameters:
    ///   - completions: All completions of the other scheduler, also those that are stored already.
    ///   - state: What is stored. A task without any version is left out, because its completions would have nothing to point to.
    func resources(for completions: [EarlierCompletion], in state: SchedulerState) -> [ModelsR4.Task] {
        var exact: [ModelsR4.Task] = []
        var others: [ModelsR4.Task] = []
        for (id, completions) in Dictionary(grouping: completions, by: \.task).sorted(by: { $0.key < $1.key }) {
            let task = TaskIdentifier(system: identifierSystem, value: id)
            guard let history = state.histories[task], completions.contains(where: { !state.recordIDs.contains($0.id) }) else {
                continue
            }
            let ids = Set(completions.map(\.id))
            /// The occurrences that already have a completion from this device.
            var taken = Set(history.records.values.joined().filter { ids.contains($0.id) }.map(\.occurrence))
            var remaining: [EarlierCompletion] = []
            for completion in completions where !state.recordIDs.contains(completion.id) {
                let occurrence = TaskOccurrence.ID(task: task, date: completion.date, time: completion.time)
                if history.scheduledOccurrences(of: task, on: completion.date).contains(occurrence) {
                    taken.insert(occurrence)
                    exact += resource(for: completion, of: occurrence, in: history).map { [$0] } ?? []
                } else {
                    remaining.append(completion)
                }
            }
            for completion in remaining.sorted(by: { ($0.origin.start, $0.id) < ($1.origin.start, $1.id) }) {
                let occurrence = nearestOccurrence(to: completion, of: task, in: history, without: taken)
                    // It is still shown, on its own date (R7).
                    ?? TaskOccurrence.ID(task: task, date: completion.date, time: completion.time)
                taken.insert(occurrence)
                others += resource(for: completion, of: occurrence, in: history).map { [$0] } ?? []
            }
        }
        return exact + others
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
        let oneTimeDates = history.versions.compactMap { $0.supported?.storedSchedule }
            .filter { $0.rhythm == .once }
            .map(\.startDate)
            .filter { history.version(on: $0)?.supported?.storedSchedule.rhythm == .once }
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
        let versions = [
            history.version(on: occurrence.date),
            TaskHistory.latest(of: history.versions),
            history.versions.max { $1.wasWritten(after: $0) }
        ]
        guard let version = versions.lazy.compactMap(\.self).first(where: { $0.id.isFHIRID }),
              // This only fails for a date that FHIR can't express.
              let completedAt = try? ExchangeInstant.fhirDateTime(completion.completedAt, offsetIn: completion.timeZone) else {
            return nil
        }
        var resource = ModelsR4.Task(
            completing: occurrence,
            id: completion.id,
            versionID: version.id,
            subject: subject,
            at: completedAt,
            writtenAt: now,
            result: nil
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
        return parts.isEmpty ? nil : Extension(extension: parts, url: SchedulerFormat.Extension.migratedFrom)
    }
}
