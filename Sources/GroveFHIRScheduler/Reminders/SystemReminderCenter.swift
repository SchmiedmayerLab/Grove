//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Grove
import GroveNotifications
#if os(iOS) || os(visionOS)
import UIKit
#endif
import UserNotifications


#if os(iOS) || os(visionOS)
/// Time that the system gives the app to finish its work.
@MainActor
private final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init() {
        identifier = _Application.shared.beginBackgroundTask(withName: "Task Reminders") {
            self.end()
        }
    }

    func end() {
        _Application.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
#endif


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

    func beginBackgroundTime() -> @MainActor () -> Void {
        #if os(iOS) || os(visionOS)
        return BackgroundTime().end
        #else
        return {}
        #endif
    }
}
#endif
