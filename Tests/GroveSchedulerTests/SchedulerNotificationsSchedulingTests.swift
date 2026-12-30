//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Grove
@testable import GroveScheduler
import GroveTesting
import Testing
import UserNotifications


/// Vetoes based on state isolated to the Standard, which it can only reach by awaiting it.
private actor AsyncVetoingStandard: Standard, SchedulerNotificationsConstraint {
    private var vetoedTaskIds: Set<String>

    init(vetoedTaskIds: Set<String>) {
        self.vetoedTaskIds = vetoedTaskIds
    }

    @MainActor
    func shouldScheduleNotifications(for task: borrowing GroveScheduler.Task) async -> Bool {
        let taskId = task.id
        return await !isVetoed(taskId)
    }

    @MainActor
    func notificationContent(for task: borrowing GroveScheduler.Task, content: borrowing UNMutableNotificationContent) {
        content.subtitle = "Customized"
    }

    private func isVetoed(_ taskId: String) -> Bool {
        vetoedTaskIds.contains(taskId)
    }
}


/// Vetoes based on main-actor state, with a synchronous implementation of the asynchronous requirement.
private actor SyncVetoingStandard: Standard, SchedulerNotificationsConstraint {
    @MainActor private let vetoedTaskIds: Set<String>

    init(vetoedTaskIds: Set<String>) {
        self.vetoedTaskIds = vetoedTaskIds
    }

    @MainActor
    func shouldScheduleNotifications(for task: borrowing GroveScheduler.Task) -> Bool {
        !vetoedTaskIds.contains(task.id)
    }

    @MainActor
    func notificationContent(for task: borrowing GroveScheduler.Task, content: borrowing UNMutableNotificationContent) {
        content.subtitle = "Customized"
    }
}


/// Implements only the content customization, relying on the default for ``SchedulerNotificationsConstraint/shouldScheduleNotifications(for:)``.
private actor ContentOnlyStandard: Standard, SchedulerNotificationsConstraint {
    @MainActor
    func notificationContent(for task: borrowing GroveScheduler.Task, content: borrowing UNMutableNotificationContent) {}
}


/// Tests how ``SchedulerNotifications`` turns tasks into notification requests.
///
/// Unit tests have no notification center, so these tests call ``SchedulerNotifications/addNotificationRequests(for:using:in:limit:add:)``
/// directly, with a closure that records (or rejects) the requests in place of the notification center.
/// The tasks are created with notifications disabled, so that the scheduler doesn't start a real rebuild of the pending notifications.
@Suite
@MainActor
struct SchedulerNotificationsSchedulingTests {
    private struct Setup {
        let scheduler: Scheduler
        let schedulerNotifications: SchedulerNotifications
        let range: Range<Date>
    }

    /// Records the requests passed to the `add` closure, and rejects those of some tasks.
    private struct NotificationCenterRecorder {
        let rejectedTaskIds: Set<String>
        private(set) var added: [UNNotificationRequest] = []
        private(set) var rejected: [UNNotificationRequest] = []

        init(rejecting rejectedTaskIds: Set<String> = []) {
            self.rejectedTaskIds = rejectedTaskIds
        }

        mutating func add(_ request: UNNotificationRequest) throws {
            if let taskId = request.taskId, rejectedTaskIds.contains(taskId) {
                rejected.append(request)
                throw UNError(.notificationInvalidNoContent)
            }
            added.append(request)
        }
    }


    private func makeSetup(standard: some Standard, allDayNotificationTime: NotificationTime = NotificationTime(hour: 9)) -> Setup {
        let scheduler = Scheduler(persistence: .inMemory)
        let schedulerNotifications = SchedulerNotifications(allDayNotificationTime: allDayNotificationTime)
        withDependencyResolution(standard: standard) {
            schedulerNotifications
            scheduler
        }
        let now = Date.now
        return Setup(
            scheduler: scheduler,
            schedulerNotifications: schedulerNotifications,
            range: now..<now.addingTimeInterval(schedulerNotifications.schedulingInterval)
        )
    }

    /// Creates a daily task, which ``SchedulerNotifications`` schedules via a single, repeating calendar trigger.
    private func createDailyTask(id: String, in setup: Setup) throws -> GroveScheduler.Task {
        // An hour from now, so that no occurrence is ongoing (which would start before the range does).
        let time = Calendar.current.dateComponents([.hour, .minute], from: setup.range.lowerBound.addingTimeInterval(60 * 60))
        return try setup.scheduler.createOrUpdateTask(
            id: id,
            title: "Daily Task",
            instructions: "",
            schedule: .daily(hour: try #require(time.hour), minute: try #require(time.minute), startingAt: .yesterday, duration: .minutes(5))
        ).task
    }

    /// Creates a task with a single upcoming event, which ``SchedulerNotifications`` schedules via a time interval trigger.
    private func createOnceTask(id: String, in setup: Setup) throws -> GroveScheduler.Task {
        try setup.scheduler.createOrUpdateTask(
            id: id,
            title: "Once Task",
            instructions: "",
            schedule: .once(at: setup.range.lowerBound.addingTimeInterval(2 * 60 * 60), duration: .minutes(5))
        ).task
    }

    /// Creates a task that occurs every other day, which ``SchedulerNotifications`` schedules one event at a time.
    private func createEveryOtherDayTask(id: String, in setup: Setup) throws -> GroveScheduler.Task {
        let time = Calendar.current.dateComponents([.hour, .minute], from: setup.range.lowerBound.addingTimeInterval(60 * 60))
        return try setup.scheduler.createOrUpdateTask(
            id: id,
            title: "Every Other Day Task",
            instructions: "",
            schedule: .daily(
                interval: 2,
                hour: try #require(time.hour),
                minute: try #require(time.minute),
                startingAt: .yesterday,
                duration: .minutes(5)
            )
        ).task
    }


    @Test(arguments: [false, true])
    func vetoedTasksGetNoNotifications(synchronousVeto: Bool) async throws {
        let vetoedTaskIds: Set<String> = ["daily-vetoed", "once-vetoed"]
        let standard: any Standard = synchronousVeto
            ? SyncVetoingStandard(vetoedTaskIds: vetoedTaskIds)
            : AsyncVetoingStandard(vetoedTaskIds: vetoedTaskIds)
        let setup = makeSetup(standard: standard)
        let tasks = [
            try createDailyTask(id: "daily-vetoed", in: setup),
            try createDailyTask(id: "daily", in: setup),
            try createOnceTask(id: "once-vetoed", in: setup),
            try createOnceTask(id: "once", in: setup)
        ]

        var recorder = NotificationCenterRecorder()
        let unscheduledEvents = try await setup.schedulerNotifications.addNotificationRequests(
            for: tasks,
            using: setup.scheduler,
            in: setup.range,
            limit: 30
        ) { try recorder.add($0) }

        #expect(recorder.added.map(\.taskId) == ["daily", "once"])
        #expect(recorder.added[0].trigger is UNCalendarNotificationTrigger)
        #expect(recorder.added[1].trigger is UNTimeIntervalNotificationTrigger)
        #expect(recorder.added.allSatisfy { $0.content.subtitle == "Customized" })
        // The vetoed tasks' events also don't count as pending, so they don't schedule a background refresh.
        #expect(unscheduledEvents.isEmpty)
    }

    @Test
    func tasksAreScheduledWithoutVetoImplementation() async throws {
        let setup = makeSetup(standard: ContentOnlyStandard())
        let tasks = [
            try createDailyTask(id: "daily", in: setup),
            try createOnceTask(id: "once", in: setup)
        ]

        var recorder = NotificationCenterRecorder()
        let unscheduledEvents = try await setup.schedulerNotifications.addNotificationRequests(
            for: tasks,
            using: setup.scheduler,
            in: setup.range,
            limit: 30
        ) { try recorder.add($0) }

        #expect(recorder.added.map(\.taskId) == ["daily", "once"])
        #expect(unscheduledEvents.isEmpty)
    }

    @Test
    func failedRequestDoesNotStopTheRemainingTasks() async throws {
        let setup = makeSetup(standard: ContentOnlyStandard())
        let tasks = [
            try createDailyTask(id: "daily-rejected", in: setup),
            try createOnceTask(id: "once-rejected", in: setup),
            try createDailyTask(id: "daily", in: setup),
            try createOnceTask(id: "once", in: setup)
        ]

        var recorder = NotificationCenterRecorder(rejecting: ["daily-rejected", "once-rejected"])
        let unscheduledEvents = try await setup.schedulerNotifications.addNotificationRequests(
            for: tasks,
            using: setup.scheduler,
            in: setup.range,
            limit: 30
        ) { try recorder.add($0) }

        #expect(recorder.added.map(\.taskId) == ["daily", "once"])
        // Each rejected request is tried once, and its events are dropped from the work set rather than retried.
        #expect(recorder.rejected.map(\.taskId) == ["daily-rejected", "once-rejected"])
        #expect(recorder.rejected[0].trigger is UNCalendarNotificationTrigger)
        #expect(recorder.rejected[1].trigger is UNTimeIntervalNotificationTrigger)
        #expect(unscheduledEvents.isEmpty)
    }

    @Test
    func failedRequestsDoNotCountTowardsTheLimit() async throws {
        let setup = makeSetup(standard: ContentOnlyStandard())
        let tasks = [
            try createEveryOtherDayTask(id: "rejected", in: setup),
            try createEveryOtherDayTask(id: "accepted", in: setup)
        ]

        var recorder = NotificationCenterRecorder(rejecting: ["rejected"])
        let limit = 5
        let unscheduledEvents = try await setup.schedulerNotifications.addNotificationRequests(
            for: tasks,
            using: setup.scheduler,
            in: setup.range,
            limit: limit
        ) { try recorder.add($0) }

        #expect(recorder.added.count == limit)
        #expect(recorder.added.allSatisfy { $0.taskId == "accepted" && $0.trigger is UNTimeIntervalNotificationTrigger })
        #expect(recorder.rejected.count == limit)
        // Both tasks have events left over, which the next refresh picks up.
        #expect(Set(unscheduledEvents.map(\.task.id)) == ["rejected", "accepted"])
    }

    @Test
    func repeatingTriggerWithoutNextDateFallsBackToSingleEvents() async throws {
        let setup = makeSetup(standard: ContentOnlyStandard())
        let time = Calendar.current.dateComponents([.hour, .minute], from: setup.range.lowerBound.addingTimeInterval(60 * 60))
        let hour = try #require(time.hour)
        let minute = try #require(time.minute)
        let daily = Schedule.daily(hour: hour, minute: minute, startingAt: .yesterday, duration: .minutes(5))
        // A matching hint for day 32 of a month, so that the repeating calendar trigger has no next date.
        // (A date that merely doesn't exist, such as February 30, doesn't do: the trigger rolls it over into the next month.)
        let hint = Schedule.NotificationMatchingHint.components(month: nil, day: 32, hour: hour, minute: minute, second: 0, weekday: nil)
        let triggerComponents = try #require(
            hint.dateComponents(calendar: .current, preferredNotificationTime: nil, allDayNotificationTime: NotificationTime(hour: 9))
        )
        try #require(UNCalendarNotificationTrigger(dateMatching: triggerComponents, repeats: true).nextTriggerDate() == nil)
        let task = try setup.scheduler.createOrUpdateTask(
            id: "daily",
            title: "Daily Task",
            instructions: "",
            schedule: Schedule(startingAt: daily.start, duration: daily.duration, recurrence: daily.recurrence, notificationIntervalHint: hint)
        ).task
        let events = try setup.scheduler.queryEvents(for: task, in: setup.range)
        try #require(events.count > 1)

        var recorder = NotificationCenterRecorder()
        let unscheduledEvents = try await setup.schedulerNotifications.addNotificationRequests(
            for: [task],
            using: setup.scheduler,
            in: setup.range,
            limit: 64
        ) { try recorder.add($0) }

        // Each event gets its own request, rather than the loop never finishing.
        #expect(recorder.added.count == events.count)
        #expect(recorder.added.allSatisfy { $0.trigger is UNTimeIntervalNotificationTrigger })
        #expect(unscheduledEvents.isEmpty)
    }

    /// The repeating trigger of a whole-day task can only express "every day" or "every week on this weekday".
    ///
    /// Monthly and yearly tasks must not get one, since their notification would be delivered every day.
    @Test(arguments: [Calendar.RecurrenceRule.Frequency.daily, .weekly, .monthly, .yearly], [true, false])
    func onlyDailyAndWeeklyWholeDayTasksUseRepeatingTrigger(frequency: Calendar.RecurrenceRule.Frequency, hasStarted: Bool) async throws {
        // At midnight, so that the trigger would next fire tomorrow (at any time of day), which is also when the task occurs next.
        let midnight = NotificationTime(hour: 0)
        let setup = makeSetup(standard: ContentOnlyStandard(), allDayNotificationTime: midnight)
        let calendar = Calendar.current
        let day = calendar.component(.day, from: .tomorrow)
        let start = hasStarted ? try #require(calendar.date(byAdding: .day, value: -7, to: .tomorrow)) : .tomorrow
        let schedule: Schedule = switch frequency {
        case .daily:
            .daily(hour: 0, minute: 0, startingAt: start, duration: .allDay)
        case .weekly:
            .weekly(hour: 0, minute: 0, startingAt: start, duration: .allDay)
        case .monthly:
            .monthly(day: day, hour: 0, minute: 0, startingAt: start, duration: .allDay)
        default:
            .yearly(month: calendar.component(.month, from: .tomorrow), day: day, hour: 0, minute: 0, startingAt: start, duration: .allDay)
        }
        let task = try setup.scheduler.createOrUpdateTask(
            id: "whole-day",
            title: "Whole-Day Task",
            instructions: "",
            schedule: schedule,
            notificationTime: midnight
        ).task

        let now = setup.range.lowerBound
        var recorder = NotificationCenterRecorder()
        let unscheduledEvents = try await setup.schedulerNotifications.addNotificationRequests(
            for: [task],
            using: setup.scheduler,
            // Two weeks, so that there is only one monthly occurrence. Four weeks can have two if the clocks change in between.
            in: now..<now.addingTimeInterval(14 * 24 * 60 * 60),
            limit: 64
        ) { try recorder.add($0) }

        #expect(recorder.added.count == 1)
        #expect(unscheduledEvents.isEmpty)
        let trigger = try #require(recorder.added.first?.trigger)
        #expect(trigger.repeats == (frequency == .daily || frequency == .weekly))
    }

    @Test
    func cancellationStopsScheduling() async throws {
        let setup = makeSetup(standard: ContentOnlyStandard())
        let tasks = [
            try createOnceTask(id: "once-1", in: setup),
            try createOnceTask(id: "once-2", in: setup)
        ]

        var numAttempts = 0
        await #expect(throws: CancellationError.self) {
            _ = try await setup.schedulerNotifications.addNotificationRequests(
                for: tasks,
                using: setup.scheduler,
                in: setup.range,
                limit: 30
            ) { _ in
                numAttempts += 1
                throw CancellationError()
            }
        }
        #expect(numAttempts == 1)
    }
}


extension UNNotificationRequest {
    fileprivate var taskId: String? {
        content.userInfo[SchedulerNotifications.notificationTaskIdKey] as? String
    }
}
