//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Grove
@testable import GroveFHIRScheduler
@_spi(APISupport) @_spi(TestingSupport) @testable import GroveScheduler
@testable import GroveSchedulerMigration
import GroveTesting
import struct ModelsR4.CodeableConcept
import Testing


/// A device with an app that contains both schedulers.
///
/// The old scheduler always uses the current time, so all dates of the tests are relative to today.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
final class Device {
    static let set = "https://example.org/my-app/tasks/task-sets/main"

    let old: Scheduler
    let new: FHIRScheduler
    let migration: SchedulerMigration
    let today = LocalDate(.now)

    /// The events of the old scheduler until the end of today, such as "bp -3 09:00 done", with their dates relative to today.
    var oldEvents: [String] {
        get throws {
            try old.queryEvents(for: Self.date(-10_000)..<Self.date(1))
                .map { event in
                    let times = EventTimes(event.task.schedule)
                    let date = times.date(of: event.occurrence.start)
                    return describe(event.task.id, date, times.time(of: event.occurrence.start), isDone: event.isCompleted)
                }
        }
    }

    /// The occurrences of the new scheduler until the end of today, in the same form.
    var newOccurrences: [String] {
        new.occurrences(in: today.adding(days: -10_000)...today).map { occurrence in
            describe(occurrence.id.task.value, occurrence.date, occurrence.time, isDone: occurrence.state == .done)
        }
    }

    init(
        _ backend: (any FHIRScheduler.Backend)? = OnDeviceSchedulerBackend(persistence: .inMemory),
        persistence: Scheduler.PersistenceConfiguration = .inMemory,
        skipReason: @escaping @MainActor (Outcome) -> CodeableConcept? = { _ in nil }
    ) {
        migration = SchedulerMigration(skipReason: skipReason)
        old = Scheduler(persistence: persistence)
        new = FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", backend: backend)
        withDependencyResolution {
            old
            new
            migration
        }
    }

    /// A point in time, a number of days from today.
    nonisolated static func date(_ days: Int, hour: Int = 0, minute: Int = 0) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: .now)) ?? .now
        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? .now
    }

    /// The schedule of a task that takes the whole day, as a device in a time zone would have created it.
    nonisolated static func wholeDays(startingOn day: Int, every interval: Int, in timeZone: TimeZone = .current) throws -> Schedule {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let recurrence = Calendar.RecurrenceRule(calendar: calendar, frequency: .daily, interval: interval)
        return try wholeDays(startingAt: timeZone.start(of: LocalDate(.now).adding(days: day)), recurrence)
    }

    /// The schedule of a task that takes the whole day, with exactly this start.
    nonisolated static func wholeDays(startingAt start: Date, _ recurrence: Calendar.RecurrenceRule?) throws -> Schedule {
        let schedule = Schedule(startingAt: start, duration: .allDay, recurrence: recurrence)
        // The initializer moves the start to midnight on this device, so it has to be changed afterwards.
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(schedule)) as? [String: Any])
        json["startDate"] = start.timeIntervalSinceReferenceDate
        return try JSONDecoder().decode(Schedule.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Creates a task in the old scheduler, or a new version of it, that applies since a number of days before today.
    @discardableResult
    func createOldTask(_ id: String = "bp", since days: Int, _ schedule: Schedule) throws -> GroveScheduler::Task {
        try old.createOrUpdateTask(
            id: id,
            title: "Title",
            instructions: "Instructions",
            schedule: schedule,
            effectiveFrom: Self.date(days),
            shadowedOutcomesHandling: .delete
        ).task
    }

    /// Completes events in the old scheduler, given as numbers of days from today.
    func completeOldEvents(_ id: String = "bp", on days: Int...) throws {
        for day in days {
            let event = try #require(try old.queryEvents(for: Self.date(day)..<Self.date(day + 1)).first { $0.task.id == id && !$0.isCompleted })
            try event.complete(ignoreCompletionPolicy: true)
        }
    }

    @discardableResult
    func migrate(_ tasks: TaskDefinition..., renamed: [String: String] = [:], revision: Int = 1) async throws -> FHIRScheduler.TaskSetStatus {
        try await migration.register(tasks, as: .main, revision: revision, renamed: renamed)
    }

    private func describe(_ task: String, _ date: LocalDate, _ time: LocalTime?, isDone: Bool) -> String {
        "\(task) \(date.dayNumber - today.dayNumber) \(time?.description.prefix(5) ?? "all day")\(isDone ? " done" : "")"
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    init(_ id: String, _ schedule: TaskSchedule) {
        self.init(id: id, title: "Title", schedule: schedule, completionPolicy: .anytime)
    }
}
