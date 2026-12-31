//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import UserNotifications


/// Whether the app can send notifications.
enum ReminderPermission {
    case granted
    case denied
    /// The user hasn't been asked yet.
    case undecided
}


/// Delivers reminders. Tests replace the one of the system.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
protocol ReminderCenter {
    /// How many notifications the app can schedule in total.
    var limit: Int { get }

    func permission() async -> ReminderPermission
    /// Asks for the permission to deliver notifications without a sound or a banner. The user isn't asked.
    func requestQuietPermission() async throws
    /// All notifications that the app has scheduled, also those that aren't reminders.
    func pending() async -> [UNNotificationRequest]
    /// The identifiers and contents of all notifications that the user can still see.
    func delivered() async -> [(id: String, content: UNNotificationContent)]
    func add(_ request: UNNotificationRequest) async throws
    func removePending(_ ids: Set<String>) async
    func removeDelivered(_ ids: Set<String>) async

    /// Asks the system to let the app finish its work, also if it goes to the background.
    ///
    /// - Returns: What to call when the work is done.
    func beginBackgroundTime() -> @MainActor () -> Void
}
#endif
