//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import Grove
@testable import GroveFHIRScheduler
import Testing
import UserNotifications


@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TaskRemindersTests {
    /// Keeps the notifications instead of delivering them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private final class Center: ReminderCenter {
        let limit = 64
        var permission = ReminderPermission.granted
        var asked = 0
        var requests: [String: UNNotificationRequest] = [:]
        var visible: [String: UNNotificationContent] = [:]
        /// The identifiers of all notifications that were added.
        var added: [String] = []

        /// The titles and times of the pending notifications, in the order of their dates.
        var summary: [String] {
            requests.values.map { request in
                let date = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
                let time = String(format: "%02d-%02d %02d:%02d", date?.month ?? 0, date?.day ?? 0, date?.hour ?? 0, date?.minute ?? 0)
                return "\(time) \(request.content.title)"
            }
                .sorted()
        }

        func permission() async -> ReminderPermission {
            permission
        }

        func requestQuietPermission() async throws {
            asked += 1
            permission = .granted
        }

        func pending() async -> [UNNotificationRequest] {
            Array(requests.values)
        }

        func delivered() async -> [(id: String, content: UNNotificationContent)] {
            visible.map { ($0.key, $0.value) }
        }

        func add(_ request: UNNotificationRequest) async throws {
            requests[request.identifier] = request
            added.append(request.identifier)
        }

        func removePending(_ ids: Set<String>) async {
            requests = requests.filter { !ids.contains($0.key) }
        }

        func removeDelivered(_ ids: Set<String>) async {
            visible = visible.filter { !ids.contains($0.key) }
        }

        /// Delivers the next notification.
        func deliverNext() throws -> TaskOccurrence.ID {
            let request = try #require(requests.values.min { $0.identifier < $1.identifier })
            requests[request.identifier] = nil
            visible[request.identifier] = request.content
            return try #require(TaskOccurrence.ID(reminder: request.content))
        }
    }

    private actor QuietStandard: Standard, TaskRemindersConstraint {
        @MainActor
        func shouldRemind(of occurrence: TaskOccurrence) async -> Bool {
            occurrence.id.task.value != "muted"
        }

        @MainActor
        func prepareReminder(_ content: UNMutableNotificationContent, for occurrence: TaskOccurrence) {
            content.title += "!"
            content.userInfo = [:]
        }
    }

    private static let set = "https://example.org/set"
    nonisolated private static let timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    private let center: AnyObject

    init() {
        if #available(iOS 18, macOS 15, watchOS 11, *) {
            center = Center()
        } else {
            center = NSNull()
        }
    }

    /// A scheduler on Monday, 4 January 2027, 8:00 in Berlin.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func makeScheduler(_ backend: (any SchedulerBackend)? = InMemorySchedulerBackend()) -> FHIRScheduler {
        let now = Date(timeIntervalSince1970: 1_799_046_000)
        return FHIRScheduler(
            identifierSystem: "https://example.org/tasks",
            backend: backend,
            environment: FHIRScheduler.Environment(now: { now }, timeZone: { Self.timeZone })
        )
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func task(_ id: String, title: TaskText = "Title", at time: LocalTime = "09:00", count: Int = 3) -> TaskDefinition {
        TaskDefinition(
            id: id,
            title: title,
            instructions: "Instructions",
            category: .questionnaire,
            schedule: .daily(at: time, ending: .after(occurrences: count)),
            completionPolicy: .anytime,
            reminder: .atStart
        )
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func contentOfAReminder() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        await reminders.update()
        let request = try #require(center.requests.values.first)
        #expect(center.requests.count == 1)
        #expect(request.content.title == "Title")
        #expect(request.content.body == "Instructions")
        #expect(request.content.sound == .default)
        #expect(request.content.categoryIdentifier.hasSuffix(".tasks.reminder.category.questionnaire"))
        #expect(!request.content.threadIdentifier.isEmpty)
        // The other scheduler removes everything with this prefix.
        #expect(!request.identifier.contains(".scheduler.notification"))
        let id = try #require(TaskOccurrence.ID(reminder: request.content))
        #expect(scheduler.occurrence(id)?.title.text == "Title")
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(!trigger.repeats)
        // The reminder stays at its local time if the user travels.
        #expect(trigger.dateComponents.timeZone == nil)
        #expect(trigger.dateComponents.year == 2027)
        #expect(TaskOccurrence.ID(reminder: UNNotificationContent()) == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func remindersFollowTheTasks() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        // As long as nothing is known, reminders from the last start stay.
        let old = UNNotificationRequest(identifier: ReminderFormat.prefix + ".old", content: UNNotificationContent(), trigger: nil)
        try await center.add(old)
        await reminders.update()
        #expect(center.requests.count == 1)
        try await scheduler.register([task("a")], as: Self.set, revision: 1)
        await reminders.update()
        #expect(center.summary == ["01-04 09:00 Title", "01-05 09:00 Title", "01-06 09:00 Title"])
        // Nothing has changed, so nothing is scheduled again.
        let count = center.added.count
        await reminders.update()
        #expect(center.added.count == count)
        let today = try #require(scheduler.occurrences(on: "2027-01-04").first)
        try await scheduler.complete(today)
        await reminders.update()
        #expect(center.summary == ["01-05 09:00 Title", "01-06 09:00 Title"])
        try await scheduler.undoCompletion(of: today)
        await reminders.update()
        #expect(center.summary.count == 3)
        try await scheduler.register([task("a", title: "New", at: "10:00")], as: Self.set, revision: 2)
        await reminders.update()
        #expect(center.summary == ["01-04 10:00 New", "01-05 10:00 New", "01-06 10:00 New"])
        try await scheduler.end(Self.set, run: 1, on: "2027-01-04")
        await reminders.update()
        #expect(center.requests.isEmpty)
    }

    /// A reminder that the user can still see disappears when they have done the task, also on another device.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deliveredReminderDisappears() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        await reminders.update()
        let id = try center.deliverNext()
        center.visible["other"] = UNNotificationContent()
        await reminders.update()
        #expect(center.visible.count == 2)
        try await scheduler.complete(try #require(scheduler.occurrence(id)))
        await reminders.update()
        #expect(Array(center.visible.keys) == ["other"])
    }

    /// The next user must never see the reminders of the one before.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func signingOutRemovesAllReminders() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a")], as: Self.set, revision: 1)
        await reminders.update()
        _ = try center.deliverNext()
        let other = UNNotificationRequest(identifier: "other", content: UNNotificationContent(), trigger: nil)
        try await center.add(other)
        scheduler.disconnect()
        reminders.userDidSignOut()
        // The next user signs in before the reminders are updated, and has no data yet.
        scheduler.connect(to: InMemorySchedulerBackend(subject: "Patient/2"))
        await reminders.update()
        #expect(Array(center.requests.keys) == ["other"])
        #expect(center.visible.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [ReminderPermission.undecided, .granted, .denied], [true, false])
    func permission(permission: ReminderPermission, startsQuietly: Bool) async throws {
        let center = try #require(center as? Center)
        center.permission = permission
        let scheduler = makeScheduler()
        let reminders = TaskReminders(wholeDayTime: "09:00", startsQuietly: startsQuietly)
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([TaskDefinition(id: "a", title: "Title", schedule: .daily())], as: Self.set, revision: 1)
        await reminders.update()
        // Without reminders, there is no reason to ask for anything.
        #expect(center.asked == 0)
        try await scheduler.register([task("a")], as: Self.set, revision: 2)
        await reminders.update()
        let isQuiet = permission == .undecided && startsQuietly
        #expect(center.asked == (isQuiet ? 1 : 0))
        #expect(center.requests.count == (isQuiet || permission == .granted ? 3 : 0))
        // The user allows them later.
        center.permission = .granted
        await reminders.update()
        #expect(center.requests.count == 3)
    }

    /// The system drops notifications above its limit, so there has to be room for those of the rest of the app.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(0, 30), (34, 30), (50, 14), (64, 0), (70, 0)])
    func otherNotificationsKeepTheirPlace(numberOfOthers: Int, expected: Int) async throws {
        let center = try #require(center as? Center)
        for index in 0..<numberOfOthers {
            try await center.add(UNNotificationRequest(identifier: "other \(index)", content: UNNotificationContent(), trigger: nil))
        }
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a", count: 100), task("b", count: 100)], as: Self.set, revision: 1)
        for _ in 0..<2 {
            await reminders.update()
            #expect(center.requests.count == numberOfOthers + expected)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func appCanChangeAndLeaveOutReminders() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders(wholeDayTime: "10:30", limit: 2)
        reminders.start(for: scheduler, with: center, constraint: QuietStandard())
        let wholeDay = TaskDefinition(id: "a", title: "Title", schedule: .daily(ending: .after(occurrences: 5)), reminder: .atStart)
        try await scheduler.register([task("muted"), wholeDay], as: Self.set, revision: 1)
        await reminders.update()
        #expect(center.summary == ["01-04 10:30 Title!", "01-05 10:30 Title!"])
        // The app can't remove what the scheduler needs.
        #expect(center.requests.values.allSatisfy { TaskOccurrence.ID(reminder: $0.content) != nil })
    }

    /// Changes update the reminders without the app doing anything.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refreshUpdatesTheReminders() async throws {
        let center = try #require(center as? Center)
        let backend = InMemorySchedulerBackend()
        let scheduler = makeScheduler(backend)
        try await scheduler.register([task("a")], as: Self.set, revision: 1)
        let other = makeScheduler(backend)
        let reminders = TaskReminders()
        reminders.start(for: other, with: center, constraint: nil)
        other.use(reminders)
        #expect(await other.refreshInBackground())
        #expect(center.summary.count == 3)
        // The user completes the task on the first device.
        try await scheduler.complete(try #require(scheduler.occurrences(on: "2027-01-04").first))
        while center.summary.count != 2 {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        other.disconnect()
        while !center.requests.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
    }

    /// Shortly before a reminder, the device should learn what the user did elsewhere.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(nil, 24), (0.5, 1), (1.5, 1), (5, 4), (30, 24)] as [(Double?, Double)])
    func nextBackgroundRefresh(hoursUntilReminder: Double?, expected: Double) {
        let now = Date(timeIntervalSince1970: 1_799_046_000)
        let refresh = TaskReminders.nextRefresh(after: now, before: hoursUntilReminder.map { now.addingTimeInterval($0 * 3600) })
        #expect(refresh == now.addingTimeInterval(expected * 3600))
    }
}
#endif
