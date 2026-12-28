//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import GroveNotifications
import UserNotifications


/// The notification center of the system.
@available(iOS 18, macOS 15, watchOS 11, *)
struct SystemReminderCenter: ReminderCenter {
    let notifications: Notifications

    var limit: Int {
        Notifications.pendingNotificationsLimit
    }

    func permission() async -> ReminderPermission {
        switch await notifications.notificationSettings().authorizationStatus {
        case .notDetermined: .undecided
        case .denied: .denied
        default: .granted
        }
    }

    func requestQuietPermission() async throws {
        _ = try await notifications.requestNotificationAuthorization(options: [.alert, .sound, .badge, .provisional])
    }

    func pending() async -> [UNNotificationRequest] {
        await notifications.pendingNotificationRequests()
    }

    func delivered() async -> [(id: String, content: UNNotificationContent)] {
        await notifications.deliveredNotifications().map { ($0.request.identifier, $0.request.content) }
    }

    func add(_ request: UNNotificationRequest) async throws {
        try await notifications.add(request: request)
    }

    func removePending(_ ids: Set<String>) async {
        await notifications.removePendingNotificationRequests { ids.contains($0.identifier) }
    }

    func removeDelivered(_ ids: Set<String>) async {
        await notifications.removeDeliveredNotifications { ids.contains($0.request.identifier) }
    }
}
#endif
