//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
@testable import GroveFHIRScheduler
import Testing
import UserNotifications


/// Keeps the notifications instead of delivering them.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
final class TestReminderCenter: ReminderCenter {
    enum SlowResult: CaseIterable {
        case isPending
        case isDelivered
        case fails
    }

    let limit = 64
    var permission = ReminderPermission.granted
    var asked = 0
    var requests: [String: UNNotificationRequest] = [:]
    var visible: [String: UNNotificationContent] = [:]
    /// The identifiers of all notifications that were added.
    var added: [String] = []
    /// What happens to the next notification that is added, after the test has continued it.
    var slowResult: SlowResult?
    var adding: CheckedContinuation<Void, Never>?
    /// Whether the next removal takes until the test continues it.
    var isRemovalSlow = false
    var removing: CheckedContinuation<Void, Never>?
    /// How often the system is asked for time in the background at the moment.
    var numberOfBackgroundTimes = 0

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
        if let slowResult {
            self.slowResult = nil
            await withCheckedContinuation { adding = $0 }
            switch slowResult {
            case .isPending:
                break
            case .isDelivered:
                visible[request.identifier] = request.content
                return
            case .fails:
                throw CancellationError()
            }
        }
        requests[request.identifier] = request
        added.append(request.identifier)
    }

    func removePending(_ ids: Set<String>) async {
        if isRemovalSlow, !ids.isEmpty {
            isRemovalSlow = false
            await withCheckedContinuation { removing = $0 }
        }
        requests = requests.filter { !ids.contains($0.key) }
    }

    func removeDelivered(_ ids: Set<String>) async {
        visible = visible.filter { !ids.contains($0.key) }
    }

    func beginBackgroundTime() -> @MainActor () -> Void {
        numberOfBackgroundTimes += 1
        return { self.numberOfBackgroundTimes -= 1 }
    }

    /// Delivers the next notification.
    func deliverNext() throws -> TaskOccurrence.ID {
        let request = try #require(requests.values.min { $0.identifier < $1.identifier })
        requests[request.identifier] = nil
        visible[request.identifier] = request.content
        return try #require(TaskOccurrence.ID(reminder: request.content))
    }
}
#endif
