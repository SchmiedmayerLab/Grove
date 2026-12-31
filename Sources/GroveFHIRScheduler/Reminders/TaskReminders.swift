//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
public import Grove
import GroveFoundation
import GroveNotifications
import OSLog
#if os(iOS) || os(visionOS)
public import UIKit
#endif
public import UserNotifications


/// Reminds the user of open occurrences.
///
/// ``FHIRScheduler`` uses this module by itself. An app only adds it to its configuration to change a setting:
///
/// ```swift
/// Configuration {
///     FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks")
///     TaskReminders(wholeDayTime: "10:00")
/// }
/// ```
///
/// Every device schedules the reminders for its user. It updates them whenever something changes, when the app becomes active, and when the system
/// refreshes the app in the background.
///
/// The system only keeps a few scheduled notifications for every app. If the app isn't opened or refreshed for a long time, the reminders run out.
///
/// ### Asking the user
///
/// As soon as there is a reminder, the module requests the authorization to deliver notifications quietly, without asking the user. The authorization
/// status is `provisional` from then on, and not `notDetermined`. An app that asks the user later has to do so for both. The user can also decide on a
/// quiet notification itself. If they choose to keep them quiet, the app can't ask any more.
///
/// ### Refreshing in the background
///
/// Without this, a device can remind the user of something that they already did on another device, and the reminders run out earlier.
/// To turn it on for an iOS app, add these to its `Info.plist`:
///
/// - `fetch` to `UIBackgroundModes`
/// - `$(PRODUCT_BUNDLE_IDENTIFIER).tasks.refresh` to `BGTaskSchedulerPermittedIdentifiers`
///
/// The scheduler has to be a part of the app's `Configuration` then. The system doesn't accept a refresh from a module that is loaded later.
///
/// The system decides when it refreshes the app. This can be many hours later than the scheduler has asked for, for example in the morning after a night.
///
/// iOS only keeps one request for such a refresh per app. If your app has its own, don't add the identifier above, and call ``FHIRScheduler/refresh()``
/// when it runs. An app that also uses the module `GroveScheduler` removes the identifier of that module, `$(PRODUCT_BUNDLE_IDENTIFIER).scheduler.refresh`.
///
/// If the system wakes up your app for another reason, such as a silent push notification, call ``FHIRScheduler/refresh()`` as well.
///
/// ### Opening the task
///
/// To react when the user taps a reminder, implement `NotificationHandler` in your `Standard` or in a module:
///
/// ```swift
/// func handleNotificationAction(_ response: UNNotificationResponse) async {
///     if let id = TaskOccurrence.ID(reminder: response.notification.request.content) {
///         // Open the occurrence.
///     }
/// }
/// ```
///
/// ## Topics
///
/// ### Settings
/// - ``init(wholeDayTime:limit:presentation:startsQuietly:)``
///
/// ### Changing single reminders
/// - ``TaskRemindersConstraint``
/// - ``update()``
/// - ``notificationCategory(for:)``
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
public final class TaskReminders: Module, DefaultInitializable, EnvironmentAccessible {
    /// When the user is reminded of an occurrence that takes the whole day, unless its task has another time.
    nonisolated public let wholeDayTime: LocalTime

    nonisolated private let limit: Int
    nonisolated private let presentation: UNNotificationPresentationOptions
    nonisolated private let startsQuietly: Bool

    @Dependency(Notifications.self) private var notifications
    @StandardActor private var standard: any Standard
    // periphery:ignore - Grove finds it by reflection
    @Modifier private var modifier = UpdateRemindersWhenActive()

    private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "TaskReminders")
    private weak var scheduler: FHIRScheduler?
    private var center: (any ReminderCenter)?
    private var constraint: (any TaskRemindersConstraint)?
    /// Only one update may run at a time. Every user has their own lock, because an update can wait for a long time for the app to decide.
    private var lock = AsyncSemaphore()
    /// Held while the system adds or removes reminders, which only takes a moment, and never while the app decides. A reminder can therefore not arrive
    /// after the ones of its user were removed.
    private let centerLock = AsyncSemaphore()
    private var scheduledUpdate: Task<Void, Never>?
    /// Whether a user has signed out since the last update. Their reminders have to go, even if the next user is already there.
    private var hasSignedOut = false

    /// Creates the module with the default settings.
    nonisolated public convenience init() {
        self.init(wholeDayTime: "09:00")
    }

    /// Creates the module.
    ///
    /// - Parameters:
    ///   - wholeDayTime: When the user is reminded of an occurrence that takes the whole day, unless its task has another time. This isn't stored with the
    ///     tasks, so the apps for other platforms have to use the same time.
    ///   - limit: How many reminders are scheduled at the same time. The system allows 64 notifications per app, so this leaves some for others.
    ///   - presentation: How a reminder is shown if it arrives while the user is using the app.
    ///   - startsQuietly: Whether reminders are delivered quietly as long as the user hasn't decided about notifications. They then appear in the
    ///     Notification Center without a sound or a banner, and the user isn't asked. The authorization status is `provisional` then. If this is `false`,
    ///     there are no reminders until the app has asked.
    nonisolated public init(
        wholeDayTime: LocalTime,
        limit: Int = 30,
        presentation: UNNotificationPresentationOptions = [.list, .banner, .sound],
        startsQuietly: Bool = true
    ) {
        self.wholeDayTime = wholeDayTime
        self.limit = limit
        self.presentation = presentation
        self.startsQuietly = startsQuietly
    }

    /// The category of the notification for a task, which your app can use to add actions or a custom appearance.
    ///
    /// - Parameter category: The category of the task.
    nonisolated public static func notificationCategory(for category: TaskDefinition.Category) -> String {
        "\(ReminderFormat.prefix).category.\(category.system)|\(category.code)"
    }

    /// Updates all reminders. This happens by itself, unless ``TaskRemindersConstraint`` has another answer than before.
    public func update() async {
        let lock = lock
        await lock.wait()
        defer {
            lock.signal()
        }
        guard let center, lock === self.lock else {
            return
        }
        if hasSignedOut {
            hasSignedOut = false
            await centerLock.wait()
            // The app can have removed the scheduler in the meantime.
            await removeReminders(from: center) { _ in true }
            centerLock.signal()
            // Another user can have signed in and out while this was waiting.
            guard lock === self.lock else {
                return
            }
        }
        // As long as the data of the user isn't there, the reminders from the last start of the app are the best that there is.
        guard let scheduler, let state = scheduler.connectedState else {
            return
        }
        await update(for: state, now: scheduler.environment.now(), in: scheduler.environment.timeZone(), with: center, holding: lock)
    }
}


// MARK: Updating

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskReminders {
    /// When the app should be refreshed in the background.
    ///
    /// Shortly before the next reminder, the device should learn whether the user has already completed the task on another device. Without a reminder, it
    /// still has to learn about new tasks.
    static func nextRefresh(after now: Date, before nextReminder: Date?) -> Date {
        let hour: TimeInterval = 60 * 60
        return min(max((nextReminder ?? .distantFuture).addingTimeInterval(-hour), now.addingTimeInterval(hour)), now.addingTimeInterval(24 * hour))
    }

    /// Connects the reminders to the scheduler, when Grove configures it.
    func start(for scheduler: FHIRScheduler) {
        start(for: scheduler, with: SystemReminderCenter(notifications: notifications), constraint: standard as? any TaskRemindersConstraint)
        updateWhenTheDayChanges(accordingTo: .default)
    }

    /// Updates the reminders when a new day begins, or when the user travels to another time zone.
    func updateWhenTheDayChanges(accordingTo notificationCenter: NotificationCenter) {
        for name in [Notification.Name.NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            Task { [weak self] in
                for await _ in notificationCenter.notifications(named: name).map({ _ in }) {
                    self?.updateSoon()
                }
            }
        }
    }

    func start(for scheduler: FHIRScheduler, with center: any ReminderCenter, constraint: (any TaskRemindersConstraint)?) {
        self.scheduler = scheduler
        self.center = center
        self.constraint = constraint
    }

    /// Updates the reminders after a short time, so that many changes in a row only cause one update.
    func updateSoon() {
        guard scheduledUpdate == nil else {
            return
        }
        // The user can leave the app right after they have completed a task.
        let end = center?.beginBackgroundTime()
        scheduledUpdate = Task {
            try? await Task.sleep(for: .milliseconds(200))
            scheduledUpdate = nil
            await update()
            end?()
        }
    }

    /// Removes all reminders of the user who has signed out.
    func userDidSignOut() {
        hasSignedOut = true
        // An update for the user can still be waiting for the app's answer. Neither the removal nor the next user may wait for it.
        lock = AsyncSemaphore()
        let end = center?.beginBackgroundTime()
        Task {
            await update()
            end?()
        }
    }

    /// Updates the reminders for a user.
    ///
    /// - Parameter lock: The lock of the user, which the caller holds. If the user signs out, there is another one, and the update ends without doing
    ///     anything else.
    private func update(
        for state: SchedulerState,
        now: Date,
        in timeZone: TimeZone,
        with center: any ReminderCenter,
        holding lock: AsyncSemaphore
    ) async {
        let numberOfOthers = await center.pending().count { !ReminderFormat.isReminder($0.identifier) }
        let limit = max(min(limit, center.limit - numberOfOthers), 0)
        let reminders = await PlannedReminder.next(limit, in: state, after: now, in: timeZone, wholeDayTime: wholeDayTime) { occurrence in
            // The app isn't asked about a user who has signed out in the meantime.
            guard lock === self.lock else {
                return false
            }
            return await constraint?.shouldRemind(of: occurrence) ?? true
        }
        await centerLock.wait()
        defer {
            centerLock.signal()
        }
        guard lock === self.lock else {
            return
        }
        let requests = reminders.map { reminder in
            UNNotificationRequest(reminder, in: timeZone) { content in
                constraint?.prepareReminder(content, for: reminder.occurrence)
            }
        }
        let ids = Set(requests.map(\.identifier))
        let pending = await center.pending()
        await center.removePending(Set(pending.map(\.identifier).filter { ReminderFormat.isReminder($0) && !ids.contains($0) }))
        // A reminder that the user can still see disappears when its occurrence isn't open any more.
        await removeReminders(from: center, pending: false) { occurrence in
            occurrence.flatMap(state.occurrence(_:))?.state != .open
        }
        #if os(iOS) || os(visionOS)
        BackgroundRefresh.schedule(after: Self.nextRefresh(after: now, before: reminders.map(\.date).min()))
        #endif
        guard !requests.isEmpty, await isAllowed(by: center) else {
            return
        }
        for (reminder, newRequest) in zip(reminders, requests) {
            let current = pending.first { $0.identifier == newRequest.identifier }
            // If the system has started the app in the background, the app may not have registered its tasks. The texts from its string catalog are only known
            // in the reminders then, and the stored ones can be older.
            let request = state.registeredTasks.contains(reminder.occurrence.id.task) ? newRequest : newRequest.withTexts(of: current)
            if current?.isEquivalent(to: request) == true {
                continue
            }
            guard lock === self.lock else {
                return
            }
            do {
                try await center.add(request)
            } catch {
                logger.error("The reminder '\(request.identifier)' couldn't be scheduled: \(error)")
            }
        }
    }

    private func isAllowed(by center: any ReminderCenter) async -> Bool {
        let permission = await center.permission()
        guard permission == .undecided, startsQuietly else {
            return permission == .granted
        }
        do {
            try await center.requestQuietPermission()
            return await center.permission() == .granted
        } catch {
            logger.error("The permission for quiet reminders couldn't be requested: \(error)")
            return false
        }
    }

    /// Removes the reminders for which a closure returns `true`. It gets `nil` if a reminder doesn't say to which occurrence it belongs.
    private func removeReminders(from center: any ReminderCenter, pending: Bool = true, where isRemoved: (TaskOccurrence.ID?) -> Bool) async {
        func ids(_ notifications: [(id: String, content: UNNotificationContent)]) -> Set<String> {
            Set(notifications.filter { ReminderFormat.isReminder($0.id) && isRemoved(TaskOccurrence.ID(reminder: $0.content)) }.map(\.id))
        }
        if pending {
            await center.removePending(ids(await center.pending().map { ($0.identifier, $0.content) }))
        }
        await center.removeDelivered(ids(await center.delivered()))
    }
}


#if os(iOS) || os(visionOS)
@available(iOS 18, *)
extension TaskReminders: LifecycleHandler {
    /// Registers the refresh in the background. Grove only calls this for modules in the app's configuration, and the system doesn't accept it later.
    @_documentation(visibility: internal)
    public func willFinishLaunchingWithOptions(_ application: UIApplication, launchOptions: [UIApplication.LaunchOptionsKey: Any]) {
        guard scheduler != nil else {
            return
        }
        BackgroundRefresh.register {
            guard let scheduler = self.scheduler else {
                return false
            }
            return await scheduler.refresh()
        }
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskReminders: NotificationHandler {
    public func receiveIncomingNotification(_ notification: UNNotification) async -> UNNotificationPresentationOptions? {
        ReminderFormat.isReminder(notification.request.identifier) ? presentation : nil
    }
}
#endif
