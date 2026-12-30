//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
@testable import GroveFHIRScheduler
import Testing
import UserNotifications


/// Tests which reminders there are after something has changed. See "Reminders" in `docs/fhir-scheduler/behavior.md`.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct ReminderUpdateTests {
    /// A device on Monday, 4 January 2027, 8:00. Its scheduler doesn't know the reminders, so nothing updates them by itself.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class Device {
        let clock: FHIRSchedulerTests.Clock
        let scheduler: FHIRScheduler
        let center = TestReminderCenter()
        let reminders: TaskReminders

        init(limit: Int = 30) throws {
            let clock = try FHIRSchedulerTests.Clock("2027-01-04T08:00:00Z")
            self.clock = clock
            scheduler = FHIRScheduler(
                identifierSystem: "https://example.org/tasks",
                backend: OnDeviceSchedulerBackend(persistence: .inMemory),
                environment: FHIRScheduler.Environment(now: { clock.now }, timeZone: { clock.timeZone })
            )
            reminders = TaskReminders(wholeDayTime: "09:00", limit: limit)
            reminders.start(for: scheduler, with: center, constraint: nil)
        }

        func register(_ tasks: [TaskDefinition], revision: Int = 1) async throws {
            #expect(try await scheduler.setTasks(tasks, of: .main, revision: revision) == .done)
            await reminders.update()
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func task(_ id: String, at time: LocalTime = "09:00", count: Int) -> TaskDefinition {
        let schedule = TaskSchedule.daily(at: time, ending: .after(occurrences: count))
        return TaskDefinition(id: id, title: "\(id)", schedule: schedule, completionPolicy: .anytime, reminder: .atStart)
    }

    /// At 8:00 in London, it is already 17:00 in Tokyo, so the reminder of this day is over.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(Notification.Name.NSCalendarDayChanged, 24.0, "Europe/London"), (.NSSystemTimeZoneDidChange, 0, "Asia/Tokyo")])
    func newDayOrTimeZone(name: Notification.Name, hours: Double, timeZone: String) async throws {
        let device = try Device(limit: 2)
        let notificationCenter = NotificationCenter()
        device.reminders.updateWhenTheDayChanges(accordingTo: notificationCenter)
        try await device.register([Self.task("a", count: 5)])
        try #require(device.center.summary == ["01-04 09:00 a", "01-05 09:00 a"])
        device.clock.now += hours * 60 * 60
        device.clock.timeZone = try #require(TimeZone(identifier: timeZone))
        // The module doesn't say from when on it listens, so one notification could be too early.
        while device.center.summary != ["01-05 09:00 a", "01-06 09:00 a"] {
            notificationCenter.post(name: name, object: nil)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func remindersOfATaskFormAGroup() async throws {
        let device = try Device()
        try await device.register([Self.task("a", count: 3), Self.task("b", count: 2)])
        let groups = Dictionary(grouping: device.center.requests.values, by: \.content.threadIdentifier)
        #expect(groups.values.map { $0.map(\.content.title).sorted() }.sorted { $0.count > $1.count } == [["a", "a", "a"], ["b", "b"]])
    }

    /// The user can still see the reminder from 9:00, but there isn't anything to do at 9:00 any more.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func deliveredReminderOfAnOccurrenceThatIsGone(hasEnded: Bool) async throws {
        let device = try Device()
        try await device.register([Self.task("a", count: 1), Self.task("b", count: 1)])
        let request = try #require(device.center.requests.values.first { $0.content.title == "a" })
        device.center.visible = device.center.requests.mapValues(\.content)
        device.center.requests = [:]
        device.clock.now += 90 * 60
        await device.reminders.update()
        #expect(device.center.visible.count == 2)
        let moved = hasEnded ? [] : [Self.task("a", at: "10:00", count: 1)]
        try await device.register([Self.task("b", count: 1)] + moved, revision: 2)
        let id = try #require(TaskOccurrence.ID(reminder: request.content))
        #expect(device.scheduler.occurrence(id) == nil)
        #expect(device.center.visible.values.map(\.title) == ["b"])
        #expect(device.center.summary == (hasEnded ? [] : ["01-04 10:00 a"]))
    }

    /// The follow-up is only due once the user has done the first task, and not any more if they undo that.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUp() async throws {
        let device = try Device()
        let first = TaskDefinition(id: "first", title: "first", schedule: .once(on: "2027-01-04"), completionPolicy: .anytime)
        let threeDaysLater = TaskSchedule.once(at: "12:00", starting: .after("first", days: 3))
        let second = TaskDefinition(id: "second", title: "second", schedule: threeDaysLater, reminder: .atStart)
        try await device.register([first, second])
        #expect(device.center.summary.isEmpty)
        let occurrence = try #require(device.scheduler.occurrences(on: "2027-01-04").first)
        try await device.scheduler.complete(occurrence)
        await device.reminders.update()
        #expect(device.center.summary == ["01-07 12:00 second"])
        try await device.scheduler.undoCompletion(of: occurrence)
        await device.reminders.update()
        #expect(device.center.summary.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func contentThatCannotBeRead() {
        func id(_ occurrence: Any?) -> TaskOccurrence.ID? {
            let content = UNMutableNotificationContent()
            content.userInfo[ReminderFormat.occurrenceKey] = occurrence
            return TaskOccurrence.ID(reminder: content)
        }
        let valid = ["system": "https://example.org/tasks", "value": "a", "date": "2027-01-04", "time": "09:00:00"]
        let task = TaskIdentifier(system: "https://example.org/tasks", value: "a")
        #expect(id(valid) == TaskOccurrence.ID(task: task, date: "2027-01-04", time: "09:00"))
        #expect(id(valid.filter { $0.key != "time" }) == TaskOccurrence.ID(task: task, date: "2027-01-04", time: nil))
        for key in ["system", "value", "date"] {
            #expect(id(valid.filter { $0.key != key }) == nil, "without \(key)")
        }
        for (key, text) in [("date", "2027-02-30"), ("date", ""), ("time", "25:00:00"), ("time", "")] {
            #expect(id(valid.merging([key: text]) { $1 }) == nil, "\(key): \(text)")
        }
        #expect(id("2027-01-04") == nil)
    }
}
#endif
