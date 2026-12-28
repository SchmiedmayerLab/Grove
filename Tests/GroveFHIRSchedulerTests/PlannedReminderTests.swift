//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import Testing


@Suite(.timeLimit(.minutes(1)))
@MainActor
struct PlannedReminderTests {
    nonisolated private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    /// Monday, 4 January 2027, 8:00 in Berlin.
    nonisolated private static let now = Date(timeIntervalSince1970: 1_799_046_000)

    /// Registers tasks, and describes their reminders as `<task> <date and time>`.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func reminders(
        for tasks: [TaskDefinition],
        count: Int,
        after now: Date = now,
        in timeZone: TimeZone = berlin,
        completing completed: [LocalDate] = [],
        where isIncluded: (TaskOccurrence) async -> Bool = { _ in true }
    ) async throws -> [String] {
        let environment = FHIRScheduler.Environment(now: { Self.now }, timeZone: { timeZone })
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: OnDeviceSchedulerBackend(persistence: .inMemory), environment: environment)
        #expect(try await scheduler.register(tasks, as: "https://example.org/set", revision: 1) == .done)
        for occurrence in completed.flatMap({ scheduler.occurrences(on: $0) }) {
            try await scheduler.complete(occurrence)
        }
        let state = try #require(scheduler.connectedState)
        let reminders = await PlannedReminder.next(count, in: state, after: now, in: timeZone, wholeDayTime: "09:00", where: isIncluded)
        let style = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false)
        return reminders.map { "\($0.occurrence.id.task.value) \($0.date.formatted(style))" }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func task(_ id: String, _ schedule: TaskSchedule, _ reminder: TaskDefinition.Reminder? = .atStart) -> TaskDefinition {
        TaskDefinition(id: id, title: "Title", schedule: schedule, completionPolicy: .anytime, reminder: reminder)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func timeOfTheReminder() async throws {
        let date: LocalDate = "2027-01-05"
        #expect(try await reminders(for: [task("a", .once(on: date, at: "14:30"))], count: 5) == ["a 2027-01-05T14:30:00"])
        #expect(try await reminders(for: [task("a", .once(on: date))], count: 5) == ["a 2027-01-05T09:00:00"])
        #expect(try await reminders(for: [task("a", .once(on: date, at: "14:30"), .at("07:15"))], count: 5) == ["a 2027-01-05T07:15:00"])
        #expect(try await reminders(for: [task("a", .once(on: date), .at("20:00"))], count: 5) == ["a 2027-01-05T20:00:00"])
        #expect(try await reminders(for: [task("a", .once(on: date), nil)], count: 5).isEmpty)
    }

    /// A reminder in the past would be delivered right away.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func onlyFutureRemindersOfOpenOccurrences() async throws {
        let daily = [task("a", .daily(at: "08:00", ending: .after(occurrences: 4)))]
        // It is exactly 8:00 now.
        #expect(try await reminders(for: daily, count: 5) == ["a 2027-01-05T08:00:00", "a 2027-01-06T08:00:00", "a 2027-01-07T08:00:00"])
        #expect(try await reminders(for: daily, count: 5, after: Self.now.addingTimeInterval(-1)).first == "a 2027-01-04T08:00:00")
        #expect(try await reminders(for: daily, count: 5, completing: ["2027-01-06"]) == ["a 2027-01-05T08:00:00", "a 2027-01-07T08:00:00"])
    }

    /// The next reminder of every task comes first, so that a daily task doesn't leave out the reminder of a rare one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextReminderOfEveryTaskComesFirst() async throws {
        let survey: LocalDate = "2027-01-25"
        let tasks = [task("daily", .daily(at: "09:00")), task("evening", .daily(at: "18:00")), task("survey", .once(on: survey))]
        #expect(try await reminders(for: tasks, count: 6) == [
            "daily 2027-01-04T09:00:00", "evening 2027-01-04T18:00:00", "survey 2027-01-25T09:00:00",
            "daily 2027-01-05T09:00:00", "evening 2027-01-05T18:00:00", "daily 2027-01-06T09:00:00"
        ])
    }

    /// If there are few reminders, the device schedules them long before they are due, because the app might not be opened for a while.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func fewRemindersAreScheduledFarAhead() async throws {
        let far: LocalDate = "2027-12-01"
        let tooFar: LocalDate = "2028-06-01"
        #expect(try await reminders(for: [task("a", .once(on: far)), task("b", .once(on: tooFar))], count: 5) == ["a 2027-12-01T09:00:00"])
        #expect(try await reminders(for: [task("a", .monthly())], count: 20).count == 13)
    }

    /// A task that is due twice a day, but has one time for its reminder, needs only one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func occurrencesWithTheSameReminderTimeShareIt() async throws {
        let twice = task("a", TaskSchedule(rhythm: .daily(every: 1), times: ["10:00", "18:00"], end: .after(occurrences: 4)), .at("09:30"))
        #expect(try await reminders(for: [twice], count: 5) == ["a 2027-01-04T09:30:00", "a 2027-01-05T09:30:00"])
        let atStart = task("a", TaskSchedule(rhythm: .daily(every: 1), times: ["10:00", "18:00"], end: .after(occurrences: 2)))
        #expect(try await reminders(for: [atStart], count: 5) == ["a 2027-01-04T10:00:00", "a 2027-01-04T18:00:00"])
        // Two tasks at the same time are two different things to do.
        let sameTime = [task("a", .once(at: "10:00")), task("b", .once(at: "10:00"))]
        #expect(try await reminders(for: sameTime, count: 5) == ["a 2027-01-04T10:00:00", "b 2027-01-04T10:00:00"])
    }

    /// On 28 March 2027, there is no 2:30 in Berlin.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func timeThatDoesNotExist() async throws {
        let date: LocalDate = "2027-03-28"
        #expect(try await reminders(for: [task("a", .once(on: date, at: "02:30"))], count: 5) == ["a 2027-03-28T03:30:00"])
    }

    /// Reminders that the app leaves out don't take the place of others.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func excludedRemindersMakeRoomForOthers() async throws {
        let survey: LocalDate = "2027-03-01"
        let twice = task("a", TaskSchedule(rhythm: .daily(every: 1), times: ["10:00", "18:00"], end: .after(occurrences: 200)), .at("09:30"))
        let tasks = [twice, task("survey", .once(on: survey))]
        // The scheduler looks further ahead if the app doesn't want the ones that it finds first.
        #expect(try await reminders(for: tasks, count: 10) { $0.id.task.value != "a" } == ["survey 2027-03-01T09:00:00"])
        // The occurrence in the evening gets the reminder if the app leaves out the one in the morning.
        #expect(try await reminders(for: [twice], count: 2) { $0.time != "10:00" } == ["a 2027-01-04T09:30:00", "a 2027-01-05T09:30:00"])
        #expect(try await reminders(for: tasks, count: 0).isEmpty)
    }

    /// In Nuuk, the clocks change from 23:00 to 0:00 on 27 March 2027. An occurrence at 23:30 is on the next day then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func reminderThatTheClockChangeMovesToTheNextDay() async throws {
        let nuuk = try #require(TimeZone(identifier: "America/Nuuk"))
        let tasks = [task("a", .once(on: "2027-03-27", at: "23:30"))]
        let midnight = nuuk.date(of: "2027-03-28", at: "00:00")
        #expect(try await reminders(for: tasks, count: 5, after: midnight.addingTimeInterval(5 * 60), in: nuuk) == ["a 2027-03-28T00:30:00"])
        #expect(try await reminders(for: tasks, count: 5, after: midnight.addingTimeInterval(35 * 60), in: nuuk).isEmpty)
    }
}
