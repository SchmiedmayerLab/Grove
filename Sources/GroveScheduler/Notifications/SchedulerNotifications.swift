//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Algorithms
#if canImport(BackgroundTasks) // not available on watchOS
import BackgroundTasks
#endif
public import Foundation
public import Grove
public import GroveFoundation
import GroveLegacyIdentifiers
import GroveLocalStorage
import GroveNotifications
import SwiftData
import struct SwiftUI.AppStorage
public import UserNotifications


/// Manage notifications for the Scheduler.
///
/// Notifications can be automatically scheduled for Tasks that are scheduled using the ``Scheduler`` module. You configure a Task for automatic notification scheduling by
/// setting the ``Task/scheduleNotifications`` property.
///
/// - Note: The `SchedulerNotifications` module is automatically configured by the `Scheduler` module using default configuration options. If you want to
///     customize the configuration, just provide the configured module in your `configuration` section of your
///     [`GroveAppDelegate`](../../Grove/Grove.docc/Grove.md).
///
/// ### Automatic Scheduling
///
/// The ``Schedule`` of a ``Task`` supports specifying complex recurrence rules to describe how the ``Event``s of a `Task` recur.
/// These can not always be mapped to repeating notification triggers. Therefore, events need to be scheduled individually requiring much more notification requests.
/// Apple limits the total pending notification requests to `64` per application. GroveScheduler, by default, doesn't schedule more than `30` local notifications at a time for events
/// that occur within the next 4 weeks.
///
/// - Important: Make sure to add  the [Background Modes](https://developer.apple.com/documentation/xcode/configuring-background-execution-modes)
///     capability and enable the **Background fetch** option. GroveScheduler automatically schedules background tasks to update the scheduled notifications.
///     Background tasks are currently not supported on watchOS. Background tasks are generally not supported on macOS.
///
/// ### Time Sensitive Notifications
/// All notifications for events that do not have an ``Schedule/Duration-swift.enum/allDay`` duration, are automatically scheduled as [time-sensitive](https://developer.apple.com/documentation/usernotifications/unnotificationinterruptionlevel/timesensitive)
/// notifications.
///
/// - Important: Make sure to add the "Time Sensitive Notifications" entitlement to your application to support delivering time-sensitive notifications.
///
/// ### Notification Authorization
///
/// In order for a user to receive notifications, you have to [request authorization](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications#Explicitly-request-authorization-in-context)
/// from the user to deliver notifications.
///
/// By default, GroveScheduler will try to request [provisional notification authorization](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications#Use-provisional-authorization-to-send-trial-notifications).
/// Provisional authorization doesn't require explicit user authorization, however limits notification to be delivered quietly to the notification center only.
/// To disable this behavior use the ``automaticallyRequestProvisionalAuthorization`` option.
///
/// - Important: To ensure that notifications are delivered as alerts and can play sound, request explicit authorization from the user. Once the user received their first provisional notification
///     and taped the "Keep" button, notifications will always be delivered quietly but the authorization status will change to `authorized`, making it impossible to request notification authorization
///     for alert-based notification again.
///
/// There are cases where we cannot reliably detect when to re-schedule notifications. For example a user might turn off notifications in the settings app and turn them back on without ever
/// opening the application. In these cases, we never have the opportunity to schedule or update notifications if the users doesn't open up the application again.
///
/// - Important: If you disable ``automaticallyRequestProvisionalAuthorization``, make sure to call ``Scheduler/manuallyScheduleNotificationRefresh()`` once
///     you requested notification authorization from the user. Otherwise, GroveScheduler won't schedule notifications properly.
///
/// ### Notifications for Completed Events
///
/// When notifications are enabled for a task, the Grove Scheduler module sends alerts based on the task’s schedule.
/// However, it does **not** send notifications for ``Event``s that have already been marked as complete.
/// Other scheduled ``Event``s will continue to trigger notifications as expected.
///
/// To prevent notifications for a specific event, call ``Event/complete()`` to mark that event as complete.
///
/// You can schedule a ``Task`` with notifications enabled and selectively disable notifications for individual ``Event``s as needed.
///
/// #### 1. Create or update a recurring task with daily notifications
/// ```swift
/// try scheduler.createOrUpdateTask(
///     id: "task-id",
///     title: "Daily Task Reminder",
///     instructions: "Remember to complete your daily task!",
///     category: .questionnaire,
///     schedule: .daily(hour: 9, minute: 0, startingAt: .today),
///     scheduleNotifications: true
/// )
/// ```
///
/// #### 2. Disable notifications for specific upcoming events by marking them as complete
///
/// You can define a function to preemptively complete a set of upcoming events, preventing notifications from being triggered by the Grove Scheduler or other application logic.
/// The example below marks all relevant ``Event``s as complete for the specified number of days ahead:
/// ```swift
/// @MainActor
/// func completeAllEvents(for taskID: String, daysAhead: Int) throws {
///     guard let endDate = Calendar.current.date(byAdding: .day, value: daysAhead, to: .now) else { return }
///
///     let events = try scheduler.queryEvents(for: today..<endDate, predicate: #Predicate { $0.id == taskID })
///     for event in events {
///         try event.complete()
///     }
/// }
/// ```
///
///
/// ## Topics
///
/// ### Configuration
/// - ``init()``
/// - ``init(notificationLimit:schedulingInterval:allDayNotificationTime:notificationPresentation:automaticallyRequestProvisionalAuthorization:)``
///
/// ### Properties
/// - ``notificationLimit``
/// - ``schedulingInterval``
/// - ``allDayNotificationTime``
/// - ``notificationPresentation``
/// - ``automaticallyRequestProvisionalAuthorization``
///
/// ### Notification Identifiers
/// - ``notificationId(for:)-(Task)``
/// - ``notificationId(for:)-(Event)``
/// - ``notificationCategory(for:)``
/// - ``notificationThreadIdentifier(for:)``
/// - ``notificationTaskIdKey``
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
public final class SchedulerNotifications: Module, DefaultInitializable, EnvironmentAccessible, Sendable {
    @Application(\.logger)
    private var logger

    @Application(\.notificationSettings)
    private var notificationSettings
    @Application(\.requestNotificationAuthorization)
    private var requestNotificationAuthorization

    @Dependency(Notifications.self)
    private var notifications
    @Dependency(LocalStorage.self)
    private var localStorage

    @StandardActor private var standard: any Standard

    /// The limit of notification requests that should be pre-scheduled at a time.
    ///
    /// This options limits the maximum amount of local notifications request that GroveScheduler schedules.
    ///
    /// - Note: Default is `30`.
    nonisolated public let notificationLimit: Int
    /// The time period for which we should schedule events in advance.
    ///
    /// - Note: Default is `4` weeks.
    nonisolated public let schedulingInterval: TimeInterval

    /// The time at which we schedule notifications for all day events.
    ///
    /// - Note: Default is 9 AM.
    nonisolated public let allDayNotificationTime: NotificationTime

    /// Defines the presentation of scheduler notifications if they are delivered when the app is in foreground.
    nonisolated public let notificationPresentation: UNNotificationPresentationOptions

    private let cal = Calendar.current

    /// Automatically request provisional notification authorization if notification authorization isn't determined yet.
    ///
    /// If the module attempts to schedule notifications for its task and detects that notification authorization isn't determined yet, it automatically
    /// requests [provisional notification authorization](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications#Use-provisional-authorization-to-send-trial-notifications).
    nonisolated public let automaticallyRequestProvisionalAuthorization: Bool // swiftlint:disable:this identifier_name

    /// Make sure we aren't running multiple notification scheduling at the same time.
    private let scheduleNotificationAccess = AsyncSemaphore()

    /// Small flag that helps us to debounce multiple calls to schedule notifications.
    ///
    /// This flag is set once the scheduling notifications task is queued and reset once it starts running.
    /// As we are running on the same actor, we know that if the flag is true, we do not need to start another task as we are still in the same call stack
    /// and the task that is about to run will still see our changes.
    private var queuedForNextTick = false

    private var backgroundTaskRegistered = false

    /// Store the earliest refresh date of the background task.
    ///
    /// In the case that background tasks are not enabled, we still want to schedule notifications on a best-effort approach.
    @AppStorage(SchedulerNotifications.earliestScheduleRefreshDateStorageKey)
    private var earliestScheduleRefreshDate: Date?

    @AppStorage(SchedulerNotifications.authorizationDisallowedLastSchedulingStorageKey)
    private var authorizationDisallowedLastScheduling = false

    // periphery:ignore - collected via Mirror by the module system to inject the modifier
    @Modifier private var scenePhaseRefresh = NotificationScenePhaseScheduling()

    /// Default configuration.
    nonisolated public required convenience init() {
        self.init(notificationLimit: 30)
    }

    /// Configure the scheduler notifications module.
    /// - Parameters:
    ///   - notificationLimit: The limit of notification requests that should be pre-scheduled at a time.
    ///   - schedulingInterval: The time period for which we should schedule events in advance.
    ///     The interval must be greater than one week.
    ///   - allDayNotificationTime: The time at which we schedule notifications for all day events.
    ///   - notificationPresentation: Defines the presentation of scheduler notifications if they are delivered when the app is in foreground.
    ///   - automaticallyRequestProvisionalAuthorization: Automatically request provisional notification authorization if notification authorization isn't determined yet.
    nonisolated public init(
        notificationLimit: Int = 30,
        schedulingInterval: Duration = .weeks(4),
        allDayNotificationTime: NotificationTime = NotificationTime(hour: 9),
        notificationPresentation: UNNotificationPresentationOptions = [.list, .badge, .banner, .sound],
        automaticallyRequestProvisionalAuthorization: Bool = true // swiftlint:disable:this identifier_name
    ) {
        self.notificationLimit = notificationLimit
        self.schedulingInterval = Double(schedulingInterval.components.seconds)
        self.allDayNotificationTime = allDayNotificationTime
        self.notificationPresentation = notificationPresentation
        self.automaticallyRequestProvisionalAuthorization = automaticallyRequestProvisionalAuthorization
        precondition(schedulingInterval >= .weeks(1), "The scheduling interval must be at least 1 week.")
    }

    /// Carries the two scheduler preferences forward from their pre-Grove UserDefaults keys.
    ///
    /// Losing `authorizationDisallowedLastScheduling` is not cosmetic: a user who denied notification
    /// authorization before the update and grants it afterwards is only rescheduled because this flag
    /// survives — with it reset, ``checkForInitialScheduling(scheduler:)`` never re-checks and the
    /// user receives no reminders until a task definition happens to change.
    nonisolated static func migrateLegacyPreferences(defaults: UserDefaults = .standard) {
        let renames = [
            (LegacyPreferenceKey.schedulerEarliestRefreshDate, earliestScheduleRefreshDateStorageKey),
            (LegacyPreferenceKey.schedulerAuthorizationDisallowed, authorizationDisallowedLastSchedulingStorageKey)
        ]
        for (legacy, current) in renames {
            guard let value = defaults.object(forKey: legacy) else {
                continue
            }
            if defaults.object(forKey: current) == nil {
                defaults.set(value, forKey: current)
                LegacyIdentifierReport.encountered(legacy, in: "GroveScheduler")
            }
            defaults.removeObject(forKey: legacy)
        }
    }

    /// Whether a launch or a return to the foreground has to rebuild the pending notifications itself, in place of the background refresh task.
    ///
    /// A rebuild that leaves upcoming events without a notification (because of the ``notificationLimit``) stores the date by which the pending
    /// notifications need their next refresh; with a registered background task, the task runs then.
    /// Without one, the first launch or return to the foreground on or after that date does the rebuild. Before that date, no rebuild is needed.
    /// - Parameters:
    ///   - backgroundTaskRegistered: Whether the background refresh task is registered.
    ///   - earliestRefreshDate: The date stored by the last rebuild, or `nil` if it stored none.
    ///   - now: The current date.
    nonisolated static func isRefreshDueWithoutBackgroundTask(
        backgroundTaskRegistered: Bool,
        earliestRefreshDate: Date?,
        now: Date = .now
    ) -> Bool {
        guard !backgroundTaskRegistered, let earliestRefreshDate else {
            return false
        }
        return earliestRefreshDate <= now
    }

    /// Configures the module.
    @_documentation(visibility: internal)
    public func configure() {
        Self.migrateLegacyPreferences()
        purgeLegacyEventNotifications()
    }

    func scheduleNotificationsUpdate(using scheduler: Scheduler) {
        guard !queuedForNextTick else {
            return
        }
        // Persisted before the work is queued: a refresh follows data changes (most critically the
        // study identifier rewrite, whose pending notifications reference the rewritten rows), and a
        // process killed between the queueing and the rebuild must not lose it. Cleared only when a
        // rebuild completes; `checkForInitialScheduling` re-runs a leftover on the next launch.
        if scheduler.storeOutlivesProcess {
            UserDefaults.standard.set(true, forKey: Self.pendingNotificationRefreshStorageKey)
        }
        queuedForNextTick = true
        Swift::Task { @MainActor in
            await Swift::Task.yield()
            queuedForNextTick = false
            await _scheduleNotificationsUpdate(using: scheduler)
        }
    }

    func registerProcessingTask(using scheduler: Scheduler) {
        if Self.backgroundFetchEnabled {
            #if os(macOS) || os(watchOS)
            preconditionFailure("BackgroundFetch was enabled even though it isn't supported on this platform.")
            #else
            backgroundTaskRegistered = BGTaskScheduler.shared.register(
                forTaskWithIdentifier: PermittedBackgroundTaskIdentifier.resolved.rawValue,
                using: .main
            ) { [weak scheduler, weak self] task in
                guard let self,
                      let scheduler,
                      let backgroundTask = task as? BGAppRefreshTask else {
                    return
                }
                MainActor.assumeIsolated {
                    handleNotificationsRefresh(for: backgroundTask, using: scheduler)
                }
            }
            #endif
        } else {
            #if os(macOS)
            logger.debug("Background fetch is not supported. Skipping registering background task for notification scheduling.")
            #elseif os(watchOS)
            logger.debug("Background fetch is currently not supported. Skipping registering background task for notification scheduling.")
            #else
            logger.debug("Background fetch is not enabled. Skipping registering background task for notification scheduling.")
            #endif
        }
        Swift::Task { @MainActor in
            await self.checkForInitialScheduling(scheduler: scheduler)
        }
    }

    func checkForInitialScheduling(scheduler: Scheduler) async {
        var scheduleNotificationUpdate = false

        if scheduler.storeOutlivesProcess, UserDefaults.standard.bool(forKey: Self.pendingNotificationRefreshStorageKey) {
            // Consumed immediately rather than on completion: one retry per launch is the designed
            // guarantee (a kill between the study row rewrite committing and its refresh running),
            // and consuming here keeps a persistent flag from turning every later launch — or every
            // test-host construction — into another refresh attempt.
            UserDefaults.standard.removeObject(forKey: Self.pendingNotificationRefreshStorageKey)
            scheduleNotificationUpdate = true
        }

        if authorizationDisallowedLastScheduling {
            let status = await notificationSettings().authorizationStatus
            let nowAllowed = switch status {
            case .notDetermined, .denied:
                false
            case .authorized, .provisional, .ephemeral:
                true
            @unknown default:
                false
            }

            if nowAllowed {
                logger.debug("Notification Authorization now allows scheduling. Scheduling notifications...")
                scheduleNotificationUpdate = true
            }
        }

        // fallback plan if we do not have background fetch enabled
        if Self.isRefreshDueWithoutBackgroundTask(
            backgroundTaskRegistered: backgroundTaskRegistered,
            earliestRefreshDate: earliestScheduleRefreshDate
        ) {
            logger.debug("Background task failed to register and we passed earliest refresh date. Manually scheduling...")
            scheduleNotificationUpdate = true
        }

        if scheduleNotificationUpdate {
            scheduleNotificationsUpdate(using: scheduler)
        }
    }

    private func _scheduleNotificationsUpdate(using scheduler: Scheduler) async {
        do {
            try await scheduleNotificationAccess.waitCheckingCancellation()
        } catch {
            return // cancellation
        }
        defer {
            scheduleNotificationAccess.signal()
        }
        let task = Swift::Task { @MainActor in
            await Swift::Task.yield()
            try await scheduleNotifications(for: scheduler)
            if scheduler.storeOutlivesProcess {
                UserDefaults.standard.removeObject(forKey: Self.pendingNotificationRefreshStorageKey)
            }
            // (Also consumed at launch by `checkForInitialScheduling`; clearing here as well simply
            // avoids one redundant refresh when the rebuild did complete.)
        }
        #if !(os(macOS) || os(watchOS))
        let identifier = _Application.shared.beginBackgroundTask(withName: "Scheduler Notifications") {
            task.cancel()
        }
        defer {
            _Application.shared.endBackgroundTask(identifier)
        }
        #endif
        do {
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch _ as CancellationError {
        } catch {
            logger.error("Failed to schedule notifications for tasks: \(error)")
        }
    }
}


// MARK: - Notification Scheduling

@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerNotifications {
    // swiftlint:disable:next function_body_length
    private func scheduleNotifications(for scheduler: borrowing Scheduler) async throws {
        // 1: remove all pending notification requests scheduled by GroveScheduler
        await notifications.removePendingNotificationRequests { request in
            request.isGroveSchedulerRequest
        }

        // 2: cancel any pending/upcoming background notification scheduling registrations
        #if !(os(macOS) || os(watchOS))
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: PermittedBackgroundTaskIdentifier.resolved.rawValue)
        // Also the pre-Grove identifier: after the app's Info.plist moves to the new identifier,
        // `resolved` no longer names a request submitted by an earlier launch. Cancelling an
        // identifier with no pending request is a no-op, so this is free once the transition is over.
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: PermittedBackgroundTaskIdentifier.legacyNotificationsScheduling.rawValue)
        #endif
        earliestScheduleRefreshDate = nil

        let now = Date.now // ensure consistency in queries
        guard try scheduler.hasTasksWithNotifications(for: now...) else {
            // this check is important. We know that not a single task (from now on) has notifications enabled.
            // Therefore, we do not need to schedule a background task to refresh notifications, or do anything else.
            return
        }

        // 3: create new requests, based on the tasks, their schedules, etc
        let settings = await notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            guard automaticallyRequestProvisionalAuthorization else {
                logger.error("Could not schedule notifications. Authorization status is not yet determined.")
                authorizationDisallowedLastScheduling = true
                return
            }
            do {
                _ = try await requestNotificationAuthorization(options: [.alert, .sound, .badge, .provisional])
                logger.debug("Request provisional notification authorization to deliver event notifications.")
            } catch {
                logger.error("Failed to request provisional notification authorization: \(error)")
                authorizationDisallowedLastScheduling = true
                throw error
            }
        case .authorized, .provisional, .ephemeral:
            break // continue to schedule notifications
        case .denied:
            logger.debug("The user denied to receive notifications. Aborting to schedule notifications.")
            authorizationDisallowedLastScheduling = true
            return
        @unknown default:
            logger.error("Unknown notification authorization status: \(String(describing: settings.authorizationStatus))")
            authorizationDisallowedLastScheduling = true // we basically retry
            return
        }

        authorizationDisallowedLastScheduling = false

        /// the amount of "slots" which would be currently available to other modules to schedule notifications.
        let remainingNotificationSlots = await Notifications.pendingNotificationsLimit
            - notifications.pendingNotificationRequests().count
            - notificationLimit
        // if remainingNotificationSlots is negative, we need to lower our limit, because there is simply not enough space for us
        let currentSchedulerLimit = min(notificationLimit, notificationLimit + remainingNotificationSlots)

        let range = now..<now.addingTimeInterval(schedulingInterval)
        let tasks = try scheduler.queryTasks(for: range, predicate: #Predicate { $0.scheduleNotifications })
        let unscheduledEvents = try await addNotificationRequests(
            for: tasks,
            using: scheduler,
            in: range,
            limit: currentSchedulerLimit
        ) { request in
            try await notifications.add(request: request)
        }

        if let earliestNonScheduledEvent = unscheduledEvents.min(by: { $0.occurrence.start < $1.occurrence.start }) {
            // register a background refresh for the earliest event we did not schedule a notification for
            scheduleNotificationsRefresh(nextThreshold: earliestNonScheduledEvent.occurrence.start)
        }
    }

    // swiftlint:disable function_body_length
    /// Adds the notification requests for the upcoming events of the given tasks.
    ///
    /// Leaves out tasks that have moved to another scheduler, and every task for which the Standard's ``SchedulerNotificationsConstraint/shouldScheduleNotifications(for:)`` returns `false`.
    /// A request that can't be added is logged and skipped, so that it doesn't keep the remaining tasks from getting their notifications.
    /// - Parameters:
    ///   - tasks: The tasks that have notifications enabled.
    ///   - scheduler: The scheduler to query the tasks' events from.
    ///   - range: The time range to schedule notifications for. Its lower bound is the current date.
    ///   - limit: The maximum number of requests to add.
    ///   - add: Adds a request to the notification center.
    /// - Returns: The events that didn't get a notification because the limit was reached.
    func addNotificationRequests(
        for tasks: [Task],
        using scheduler: borrowing Scheduler,
        in range: Range<Date>,
        limit: Int,
        add: @MainActor (UNNotificationRequest) async throws -> Void
    ) async throws -> [Event] {
        let now = range.lowerBound
        let constraint = standard as? any SchedulerNotificationsConstraint
        var upcomingEventsByTask: [[Event]] = []
        // This has to happen before anything is awaited, because moved tasks can be deleted meanwhile.
        let tasks = tasks.filter { !scheduler.movedTasks.ids.contains($0.id) }
        for task in tasks {
            if let constraint, await !constraint.shouldScheduleNotifications(for: task) {
                continue
            }
            upcomingEventsByTask.append(try scheduler.queryEvents(for: task, in: range).filter { !$0.isCompleted })
        }
        var numScheduledNotificationRequests = 0

        /// Adds a request, logging instead of throwing if it fails (e.g., because iOS rejects its content).
        /// - Returns: Whether the request was added.
        func addRequest(_ request: UNNotificationRequest, for task: Task) async throws -> Bool {
            do {
                try await add(request)
                return true
            } catch let error as CancellationError {
                throw error
            } catch {
                logger.error("Failed to schedule notification \(request.identifier) for task \(task.id): \(error)")
                return false
            }
        }

        // as long as possible ...
        while true {
            // ... while we haven't yet reached the notification scheduling limits, and while there are still un-scheduled events ...
            guard numScheduledNotificationRequests < limit, upcomingEventsByTask.contains(where: { !$0.isEmpty }) else {
                break
            }
            // ... we go over each task's list of upcoming events ...
            for idx in upcomingEventsByTask.indices {
                var upcomingEventsForCurrentTask: [Event] {
                    get { upcomingEventsByTask[idx] }
                    set { upcomingEventsByTask[idx] = newValue }
                }
                // ... make sure that there are events left for this task (which haven't been scheduled yet) ...
                guard let event = upcomingEventsForCurrentTask.first else {
                    // ... if no events are left for this task we can immediately continue onto the next one
                    continue
                }
                let cal = event.task.schedule.recurrence?.calendar ?? cal
                // ... we check whether this task's events are equidistant wrt to their start dates ...
                let eventsDistances = upcomingEventsForCurrentTask.adjacentPairs().map { event0, event1 in
                    // Note that we're intentionally using DateComponents here, instead of simply calling timeIntervalSince;
                    // the reason being that the Calendar/DateComponents approach will be correct w.r.t. to eg leap years, DST transitions, etc.
                    cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: event0.occurrence.start, to: event1.occurrence.start)
                }
                func scheduleSingleEvent() async throws {
                    let content = event.task.notificationContent()
                    constraint?.notificationContent(for: event.task, content: content)
                    let notificationDate = if let notificationTime = event.task.notificationTime {
                        notificationTime.date(in: event.occurrence.start, using: cal)
                    } else {
                        Schedule.notificationTime(
                            for: event.occurrence.start,
                            duration: event.occurrence.schedule.duration,
                            allDayNotificationTime: allDayNotificationTime
                        )
                    }
                    let request = UNNotificationRequest(
                        identifier: Self.notificationId(for: event),
                        content: content,
                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: notificationDate.timeIntervalSinceNow, repeats: false)
                    )
                    if try await addRequest(request, for: event.task) {
                        numScheduledNotificationRequests += 1
                    }
                }
                if implies(upcomingEventsForCurrentTask.count > 1, Set(eventsDistances).count == 1),
                   case let hint = event.task.schedule.notificationMatchingHint,
                   hint != .none,
                   event.task.schedule.canBeScheduledAsRepeatingCalendarTrigger(
                    preferredNotificationTime: event.task.notificationTime,
                    allDayNotificationTime: allDayNotificationTime,
                    now: now
                   ),
                   let triggerDateComponents = hint.dateComponents(
                    calendar: cal,
                    preferredNotificationTime: event.task.notificationTime,
                    allDayNotificationTime: allDayNotificationTime
                   ) {
                    // ... if they are (and we actually have multiple events), we can schedule them via a single, repeating UNCalendarNotificationTrigger ...
                    let content = event.task.notificationContent()
                    constraint?.notificationContent(for: event.task, content: content)
                    let trigger = UNCalendarNotificationTrigger(
                        dateMatching: triggerDateComponents,
                        repeats: true
                    )
                    let nextTriggerDate = if let notificationTime = event.task.notificationTime {
                        notificationTime.date(in: event.occurrence.start, using: cal)
                    } else {
                        event.occurrence.start
                    }
                    // (A trigger without a next date should be practically unreachable. It takes the individual scheduling branch below,
                    // which, unlike skipping the task, removes the event from our workset and therefore can't stall the loop.)
                    if let nextNotificationTriggerDate = trigger.nextTriggerDate(), nextNotificationTriggerDate == nextTriggerDate {
                        // ... if the notification would actually get delivered at the date of the next event, we can use this trigger ...
                        // reasons why this wouldn't work: we have a daily event, but its supposed to start only 2 days from now.
                        // the UNUserNotificationRequest API doesn't let us express this (you can't specify a start and/or end date),
                        // so if we were to schedule it via the UNCalendarNotificationRequest, we'd get notifications starting tomorrow,
                        // even though we'd want them to start 2 days from now.
                        let request = UNNotificationRequest(
                            identifier: Self.notificationId(for: event.task),
                            content: content,
                            trigger: trigger
                        )
                        if try await addRequest(request, for: event.task) {
                            numScheduledNotificationRequests += 1
                        }
                        // ... we have scheduled all events for this task (or failed to, which `addRequest` logged; the next rebuild tries again),
                        // and can therefore remove them all from our workset
                        upcomingEventsForCurrentTask.removeAll()
                    } else {
                        // ... otherwise we'll have to schedule it via the individual scheduling branch
                        upcomingEventsForCurrentTask.removeFirst()
                        try await scheduleSingleEvent()
                    }
                } else {
                    // ... if the events are not spaced equidistant, we need to schedule them individually
                    upcomingEventsForCurrentTask.removeFirst()
                    try await scheduleSingleEvent()
                }
            }
        }

        return upcomingEventsByTask.flatMap { $0 }
    }
    // swiftlint:enable function_body_length
}


// MARK: - NotificationHandler

@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerNotifications: NotificationHandler {
    public func receiveIncomingNotification(_ notification: UNNotification) async -> UNNotificationPresentationOptions? {
        guard notification.request.isGroveSchedulerRequest else {
            return nil // we are not responsible
        }

        return notificationPresentation
    }
}


// MARK: - Background Tasks

@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerNotifications {
    @usableFromInline static var uiBackgroundModes: Set<BackgroundMode> {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        return modes.map { modes in
            modes.reduce(into: Set()) { partialResult, rawValue in
                partialResult.insert(BackgroundMode(rawValue: rawValue))
            }
        } ?? []
    }

    @inlinable static var backgroundFetchEnabled: Bool {
#if os(macOS) || os(watchOS)
        false
#else
        uiBackgroundModes.contains(.fetch)
#endif
    }

    private func scheduleNotificationsRefresh(nextThreshold: Date = .nextWeek) {
        let earliestBeginDate = min(nextThreshold, .nextWeek)

        earliestScheduleRefreshDate = earliestBeginDate

        if backgroundTaskRegistered {
            #if os(macOS) || os(watchOS)
            preconditionFailure("Background Task was set to be registered, but isn't available on this platform.")
            #else
            let request = BGAppRefreshTaskRequest(identifier: PermittedBackgroundTaskIdentifier.resolved.rawValue)
            request.earliestBeginDate = earliestBeginDate

            do {
                logger.debug("Scheduling background task with earliest begin date \(earliestBeginDate)...")
                try BGTaskScheduler.shared.submit(request)
            } catch let error as BGTaskScheduler.Error {
#if targetEnvironment(simulator)
                if case .unavailable = error.code {
                    logger.warning(
                            """
                            Failed to schedule notifications processing task for GroveScheduler: \
                            Background tasks are not available on simulator devices!
                            """
                    )
                    return
                }
#endif
                logger.error("Failed to schedule notifications processing task for GroveScheduler: \(error.code)")
            } catch {
                logger.error("Failed to schedule notifications processing task for GroveScheduler: \(error)")
            }
            #endif
        } else {
            logger.debug("Setting earliest schedule refresh to \(earliestBeginDate). Will attempt to update schedule on next app launch.")
        }
    }

#if !os(watchOS)
    /// Call to handle execution of the background processing task that updates scheduled notifications.
    /// - Parameters:
    ///   - processingTask:
    ///   - scheduler: The scheduler to retrieve the events from.
    @available(macOS, unavailable)
    private func handleNotificationsRefresh(for processingTask: BGAppRefreshTask, using scheduler: Scheduler) {
        let task = Swift::Task { @MainActor in
            do {
                try await scheduleNotificationAccess.waitCheckingCancellation()
            } catch {
                return // cancellation
            }

            defer {
                scheduleNotificationAccess.signal()
            }

            do {
                try await scheduleNotifications(for: scheduler)
                processingTask.setTaskCompleted(success: true)
            } catch {
                logger.error("Failed to update notifications: \(error)")
                processingTask.setTaskCompleted(success: false)
            }
        }

        processingTask.expirationHandler = {
            task.cancel()
        }
    }
#endif
}

// MARK: - Legacy Notifications

@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalStorageKeys {
    fileprivate static let legacyTasks = LocalStorageKey<[LegacyTaskModel]>(
        // From the vault: scheduler 1.0 wrote here, and a rename would orphan those notifications.
        LegacyNotifications.schedulerOneDotZeroTasks,
        setting: .encryptedUsingKeychain(),
        encoder: JSONEncoder(),
        decoder: JSONDecoder()
    )
}

@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerNotifications {
    /// Cancel scheduled and delivered notifications of the legacy GroveScheduler 1.0
    fileprivate func purgeLegacyEventNotifications() {
        let legacyTasks: [LegacyTaskModel]
        do {
            legacyTasks = try localStorage.load(.legacyTasks) ?? []
        } catch {
            let nsError = error as NSError
            if nsError.domain == CocoaError.errorDomain
                && (nsError.code == CocoaError.fileReadNoSuchFile.rawValue || nsError.code == CocoaError.fileNoSuchFile.rawValue ) {
                return
            }
            logger.warning("Failed to read legacy task storage entries: \(error)")
            return
        }

        for task in legacyTasks {
            for event in task.events {
                event.cancelNotification()
            }
        }

        // We don't support migration, so just remove it.
        do {
            try localStorage.delete(.legacyTasks)
        } catch {
            logger.warning("Failed to remove legacy scheduler task storage: \(error)")
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension UNNotificationRequest {
    var isGroveSchedulerRequest: Bool {
        SchedulerNotifications.isSchedulerNotification(identifier)
    }
}

@inline(__always)
func implies(_ lhs: Bool, _ rhs: @autoclosure () -> Bool) -> Bool {
    !lhs || rhs()
}
#endif
// swiftlint:disable:this file_length
