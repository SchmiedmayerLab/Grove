//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Grove
import GroveFHIRScheduler
import GroveScheduler
import GroveSchedulerMigration
import UserNotifications


class TestAppDelegate: GroveAppDelegate {
    override var configuration: Configuration {
        let directory = URL.applicationSupportDirectory.appending(path: "Tasks", directoryHint: .isDirectory)
        let oldDirectory = URL.applicationSupportDirectory.appending(path: "Old Tasks", directoryHint: .isDirectory)
        if CommandLine.arguments.contains("--reset") {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: oldDirectory)
        }
        return Configuration {
            FHIRScheduler(identifierSystem: "https://example.org/test-app/tasks", backend: OnDeviceSchedulerBackend(persistence: .onDisk(directory: directory)))
            Scheduler(persistence: .onDisk(directory: oldDirectory))
            SchedulerMigration()
            OpenedReminder()
        }
    }
}


/// Remembers the reminder that the user has tapped.
@Observable
@MainActor
final class OpenedReminder: Module, EnvironmentAccessible, NotificationHandler {
    private(set) var occurrence: TaskOccurrence.ID?

    nonisolated init() {}

    func handleNotificationAction(_ response: UNNotificationResponse) async {
        occurrence = TaskOccurrence.ID(reminder: response.notification.request.content)
    }
}
