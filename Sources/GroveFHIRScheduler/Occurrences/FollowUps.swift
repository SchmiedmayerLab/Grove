//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// An occurrence that was done or skipped, and that makes other tasks due.
///
/// This implements "When a trigger happens" in `docs/fhir-scheduler/occurrences.md`.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TriggerEvent: Sendable {
    let occurrence: TaskOccurrence.ID
    /// The day on which the user did or skipped the occurrence, where they were.
    let day: LocalDate
    /// Whether the user skipped the occurrence, or did so before they did it.
    let isSkipped: Bool

    /// The day on which a follow-up is due, before its active period is taken into account. It is `nil` if FHIR can't express it.
    ///
    /// - Parameters:
    ///   - task: The follow-up.
    ///   - days: The number of days after the trigger.
    fileprivate func dueDay(of task: TaskIdentifier, after days: Int64) -> LocalDate? {
        let firstDay = isSkipped ? max(day, occurrence.date) : day
        guard let dueDay = firstDay.adding(days: days) else {
            return nil
        }
        // Otherwise, a task that follows itself would lead to itself if the user does it early, and would never come again.
        return occurrence.task == task && dueDay <= occurrence.date ? occurrence.date.adding(days: days) : dueDay
    }
}


/// When a task is due that follows others.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FollowUps: Sendable {
    /// The dates on which the task is due, each with the id of the version that applies then.
    fileprivate(set) var versionIDs: [LocalDate: String] = [:]
    /// The occurrence to which each trigger leads. The task doesn't have it any more if its version has changed after the user did it.
    fileprivate(set) var occurrences: [TaskOccurrence.ID: TaskOccurrence.ID] = [:]
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskHistory {
    /// The occurrences that were done or skipped, in no particular order. It doesn't matter whether the task still has them.
    var triggerEvents: [TriggerEvent] {
        records.values.flatMap { records in
            Dictionary(grouping: records.filter { $0.trigger != nil }, by: \.occurrence).values.compactMap { records in
                // Only the first one counts. Otherwise, a follow-up that is already done could come again.
                records.min { lhs, rhs in
                    lhs.happenedAt == rhs.happenedAt ? lhs.id.isOrderedBefore(rhs.id) : lhs.happenedAt < rhs.happenedAt
                }?.trigger
            }
        }
    }

    /// The tasks that this one follows, in one of its versions.
    var triggers: Set<TaskIdentifier> {
        Set(versions.lazy.compactMap { $0.supported?.storedSchedule.triggers }.joined().map(\.task))
    }

    /// The dates on which a task is due that follows others.
    ///
    /// This implements "Which day a follow-up is due" in `docs/fhir-scheduler/occurrences.md`. The rules look simpler than they are: small changes can end a task
    /// that follows itself for good, or make it due twice as often. Change them only together with the simulation in `FollowUpSimulationTests`.
    ///
    /// - Parameters:
    ///   - task: The task.
    ///   - events: What happened to a task that this one follows.
    func followUps(of task: TaskIdentifier, after events: (TaskIdentifier) -> [TriggerEvent]) -> FollowUps {
        let versions = versions
            // Without an active period, a version can't be compared with others.
            .filter { $0.supported != nil }
            .sorted { $1.hasPriority(over: $0) }
            .compactMap(\.supported)
        var followUps = FollowUps()
        for trigger in triggers {
            let versions = versions.compactMap { version in
                let schedule = version.storedSchedule
                return schedule.triggers.first { $0.task == trigger }.map {
                    (id: version.id, period: schedule.period, days: $0.days, time: schedule.occurrenceTimes[0])
                }
            }
            for event in events(trigger) {
                // A task that didn't exist when the trigger happened has nothing to catch up on.
                let isPromised = versions.contains { $0.period.firstDay <= event.day }
                for version in versions {
                    guard let dueDay = event.dueDay(of: task, after: version.days), dueDay >= version.period.firstDay || isPromised else {
                        continue
                    }
                    let date = max(dueDay, version.period.firstDay)
                    // Looking for the version that applies is slow, and there can be thousands of events.
                    if version.period.contains(date), self.version(on: date)?.id == version.id {
                        followUps.versionIDs[date] = version.id
                        followUps.occurrences[event.occurrence] = TaskOccurrence.ID(task: task, date: date, time: version.time)
                        break
                    }
                    // The user has done it before the version changed. Otherwise, it would come again on another day. If they have done it in another version,
                    // it was the follow-up of another trigger.
                    let done = (records[date] ?? []).filter { $0.versionID == version.id && $0.trigger != nil }.map(\.occurrence)
                    if let first = done.min() {
                        // There can also be one at another time, if it comes from another scheduler.
                        followUps.occurrences[event.occurrence] = done.first { $0.time == version.time } ?? first
                        break
                    }
                }
            }
        }
        return followUps
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension OccurrenceRecord {
    /// What happens to other tasks because of this, or `nil` if the occurrence has failed.
    fileprivate var trigger: TriggerEvent? {
        switch status {
        case .completed: TriggerEvent(occurrence: occurrence, day: day, isSkipped: false)
        case .cancelled: TriggerEvent(occurrence: occurrence, day: day, isSkipped: true)
        case .failed, .enteredInError: nil
        }
    }
}
