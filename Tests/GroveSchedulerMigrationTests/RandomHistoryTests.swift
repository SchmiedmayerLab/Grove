//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
@_spi(APISupport) @_spi(TestingSupport) @testable import GroveScheduler
@testable import GroveSchedulerMigration
import Testing


/// Lets old tasks with random histories move, and checks what the user sees afterwards.
///
/// All tests share the main actor, and a time limit includes the time in which a test waits for the others.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct RandomHistoryTests {
    /// Random numbers that are the same for the same seed (SplitMix64).
    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// A schedule in both schedulers.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private struct Rhythm {
        let old: Schedule
        let new: TaskSchedule

        @MainActor
        static func random(startingOn day: Int, using generator: inout Generator) throws -> Rhythm {
            let start = Device.date(day)
            let hour = [6, 9, 18].randomElement(using: &generator) ?? 9
            let time = LocalTime(hour: hour) ?? .midnight
            switch Int.random(in: 0..<7, using: &generator) {
            case 0:
                let interval = Int.random(in: 1...4, using: &generator)
                return Rhythm(old: .daily(interval: interval, hour: hour, minute: 0, startingAt: start), new: .daily(every: interval, at: time))
            case 1:
                let interval = Int.random(in: 1...3, using: &generator)
                let weekday = Locale.Weekday.mondayFirst.randomElement(using: &generator) ?? .monday
                return Rhythm(
                    old: .weekly(interval: interval, weekday: weekday, hour: hour, minute: 0, startingAt: start),
                    new: .weekly(every: interval, on: weekday, at: time)
                )
            case 2:
                let dayOfMonth = Int.random(in: 1...31, using: &generator)
                return Rhythm(
                    old: .monthly(day: dayOfMonth, hour: hour, minute: 0, startingAt: start),
                    new: .monthly(onDay: dayOfMonth, at: time)
                )
            case 3:
                let interval = Int.random(in: 1...3, using: &generator)
                let count = Int.random(in: 1...40, using: &generator)
                return Rhythm(
                    old: .daily(interval: interval, hour: hour, minute: 0, startingAt: start, end: .afterOccurrences(count)),
                    new: .daily(every: interval, at: time, ending: .after(occurrences: count))
                )
            case 4:
                // Weeks can start on another day here, so an interval would not be the same in both.
                let weekdays = Set(Locale.Weekday.mondayFirst.shuffled(using: &generator).prefix(3))
                let recurrence = Calendar.RecurrenceRule.weekly(
                    calendar: .current,
                    weekdays: weekdays.map { .every($0) },
                    hours: [hour],
                    minutes: [0],
                    seconds: [0]
                )
                return Rhythm(
                    old: Schedule(startingAt: Device.date(day, hour: hour), recurrence: recurrence),
                    new: TaskSchedule(rhythm: .weekly(every: 1, weekdays: weekdays), times: [time])
                )
            case 5:
                let interval = Int.random(in: 1...3, using: &generator)
                return Rhythm(old: try Device.wholeDays(startingOn: day, every: interval), new: .daily(every: interval))
            default:
                return Rhythm(old: .once(at: Device.date(day, hour: hour)), new: .once(at: time))
            }
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nothingIsLostAndNothingDoneIsMissed() async throws {
        for seed in 0..<UInt64(60) {
            var generator = Generator(state: seed)
            let device = Device()
            var day = -Int.random(in: 0...120, using: &generator)
            var new: TaskSchedule = .daily()
            var changes = 0
            repeat {
                // The tasks of a study count from the enrollment, which is before most of their versions.
                let rhythm = try Rhythm.random(startingOn: day - Int.random(in: 0...20, using: &generator), using: &generator)
                try device.createOldTask(since: day, rhythm.old)
                new = rhythm.new
                changes += 1
                day += Int.random(in: 1...60, using: &generator)
            } while day <= 0
            let events = try device.old.queryEvents(for: Device.date(-10_000)..<Device.date(1)).filter { _ in Bool.random(using: &generator) }
            for event in events {
                try event.complete(ignoreCompletionPolicy: true)
            }
            var times: [Date: EventTimes] = [:]
            let before = try device.old.queryEvents(for: Device.date(-10_000)..<Device.date(1)).map { event in
                let eventTimes = times[event.task.effectiveFrom] ?? EventTimes(event.task.schedule)
                times[event.task.effectiveFrom] = eventTimes
                return (date: eventTimes.date(of: event.occurrence.start), isDone: event.isCompleted)
            }

            #expect(try await device.migrate(TaskDefinition("bp", new)) == .done)
            // It can already be tomorrow in the time zone of a task.
            let dates = device.today.adding(days: -10_000)...device.today.adding(days: 1)
            let after = device.new.occurrences(in: dates).filter { $0.date <= device.today || $0.state == .done }
            // Another start of the app changes nothing.
            try await device.migrate(TaskDefinition("bp", new))
            #expect(device.new.occurrences(in: dates).filter { $0.date <= device.today || $0.state == .done } == after, "seed \(seed)")
            // Every completion is there exactly once.
            #expect(after.flatMap(\.completions).count == events.count, "seed \(seed)")
            #expect(try device.migration.unimportedOutcomes().isEmpty, "seed \(seed)")
            let missed = after.filter { $0.state == .open && $0.date < device.today }
            if new.rhythm == .once {
                // It stays open on its day, until the user has done it.
                #expect(missed.isEmpty || events.isEmpty, "seed \(seed)")
                continue
            }
            // The time zones above have no daylight saving time, which can move two whole-day events of the old scheduler to the same date.
            let doneDates = after.filter { $0.state == .done }.map(\.date)
            #expect(Set(doneDates) == Set(before.filter(\.isDone).map(\.date)), "seed \(seed)")
            #expect(doneDates.count == events.count || events.contains { $0.occurrence.schedule.duration.isAllDay }, "seed \(seed)")
            // What is shown as missed was open in the old scheduler too.
            var open = before.filter { !$0.isDone }.map(\.date)
            for occurrence in missed {
                let index = open.firstIndex(of: occurrence.date)
                // A task that is over needs an occurrence for its completions.
                let isLast = device.new.occurrences(in: occurrence.date...device.today.adding(days: 400)).filter { $0.version != nil }.count == 1
                #expect(index != nil || isLast, "seed \(seed): \(occurrence.date) wasn't open")
                index.map { _ = open.remove(at: $0) }
            }
            // Without any change of the schedule, nothing is left out. The two schedulers only differ in short months.
            if changes == 1, ![29, 30, 31].contains(where: { new.rhythm == .monthly(every: 1, day: $0) }) {
                #expect(!open.contains { $0 < device.today }, "seed \(seed)")
            }
        }
    }

    /// Creates a daily task, one that is due every 3 days, and a first ECG that leads to others, and completes some of them in the past.
    ///
    /// The ECGs are recorded as `StudyManager` does it. The old scheduler deletes the outcomes of those that were done before noon.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func createHistory(in device: Device, startingOn start: Int, using generator: inout Generator) throws {
        try device.createOldTask("bp", since: start, .daily(hour: 9, minute: 0, startingAt: Device.date(start)))
        try device.createOldTask("walk", since: start, .daily(interval: 3, hour: 18, minute: 0, startingAt: Device.date(start)))
        try device.createOldTask("first", since: start, .once(at: Device.date(start + 1, hour: 12)))
        for event in try device.old.queryEvents(for: Device.date(start)..<Device.date(0)) where event.task.id != "first" && Bool.random(using: &generator) {
            try event.complete(ignoreCompletionPolicy: true).setValue(forKey: \.completionDate, to: event.occurrence.start)
        }
        var day = start + 1
        while day < 0 {
            let date = Device.date(day, hour: Int.random(in: 6...20, using: &generator))
            let events = try device.old.queryEvents(for: Device.date(-1000)..<Device.date(1000), predicate: #Predicate { $0.id == "first" || $0.id == "ecg" })
            let outcome = try #require(events.last { !$0.isCompleted }).complete(ignoreCompletionPolicy: true)
            outcome.setValue(forKey: \.completionDate, to: date)
            try device.old.createOrUpdateTask(
                id: "ecg",
                title: "Title",
                instructions: "Instructions",
                schedule: .once(at: Device.date(day + 5, hour: 12)),
                effectiveFrom: date,
                shadowedOutcomesHandling: .delete
            )
            day += Int.random(in: 1...9, using: &generator)
        }
        try device.old.context.save()
    }

    /// The app is started several times, online or not, and closed while it deletes the old data. The result has to be the same as if nothing had been deleted.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletingTheOldDataChangesNothing() async throws {
        var numberOfInterruptions = 0
        for seed in 0..<UInt64(12) {
            var generator = Generator(state: seed)
            let start = -Int.random(in: 12...40, using: &generator)
            let historySeed = generator.next()
            let tasks = [
                TaskDefinition("bp", .daily(at: "09:00")),
                TaskDefinition("walk", .daily(every: 3, at: "18:00")),
                TaskDefinition("first", .once(on: LocalDate(Device.date(start + 1)), at: "12:00")),
                TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: "first", days: 5), .init(task: "ecg", days: 5)])))
            ]
            func describe(_ device: Device) -> [String] {
                device.new.occurrences(in: device.today.adding(days: -100)...device.today.adding(days: 30)).map { "\($0.id) \($0.state)" }
            }
            let reference = Device()
            var history = Generator(state: historySeed)
            try createHistory(in: reference, startingOn: start, using: &history)
            #expect(try await reference.migration.register(tasks, as: Device.set, revision: 1) == .done)

            // The old scheduler can still use it after this test.
            let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
            let backend = await SimulatedServerBackend(server: SimulatedServer(), isOnline: true)
            let numberOfStarts = Int.random(in: 3...5, using: &generator)
            for index in 0..<numberOfStarts {
                let device = Device(backend, persistence: .onDisk(directory: directory))
                if index == 0 {
                    history = Generator(state: historySeed)
                    try createHistory(in: device, startingOn: start, using: &history)
                }
                await backend.setOnline(index == numberOfStarts - 1 || Int.random(in: 0..<3, using: &generator) > 0)
                let status = try await device.migration.register(tasks, as: Device.set, revision: 1)
                await backend.send()
                await device.new.refresh()
                let movedTasks = device.old.movedTasks
                if status == .done, movedTasks.ids.count == tasks.count, movedTasks.lastDeletedOutcomes.isEmpty, device.new.pendingChanges.isEmpty, Bool.random(using: &generator) {
                    // The next start gets this far, and is interrupted before the versions are deleted too.
                    try device.old.updateMovedTasks { movedTasks in
                        for id in movedTasks.ids {
                            movedTasks.delete(id, lastDoneAt: .now)
                        }
                    }
                    let context = try device.old.context
                    try device.old.queryAllOutcomes().forEach(context.delete)
                    try context.save()
                    numberOfInterruptions += 1
                }
                // The app is closed, so nothing of it goes on.
                device.new.disconnect()
            }
            let device = Device(backend, persistence: .onDisk(directory: directory))
            #expect(try await device.migration.register(tasks, as: Device.set, revision: 1) == .done, "seed \(seed)")
            #expect(describe(device) == describe(reference), "seed \(seed)")
            #expect(try device.old.queryAllTasks().isEmpty, "seed \(seed)")
        }
        #expect(numberOfInterruptions > 0)
    }
}
