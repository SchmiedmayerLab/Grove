//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(BackgroundTasks) && !os(macOS)
import BackgroundTasks
import Foundation
import OSLog


/// Asks the system to wake up the app from time to time.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
struct BackgroundRefresh {
    /// One refresh that the system has started.
    @MainActor
    private final class Run {
        private let task: BGTask
        private var isCompleted = false

        init(of task: BGTask) {
            self.task = task
        }

        func start(_ refresh: @escaping @MainActor () async -> Bool) {
            let refreshing = Task {
                complete(success: await refresh())
            }
            // The system stops the app if it doesn't answer in time. It doesn't say on which thread it calls this.
            task.expirationHandler = {
                Task { @MainActor in
                    refreshing.cancel()
                    self.complete(success: false)
                }
            }
        }

        private func complete(success: Bool) {
            guard !isCompleted else {
                return
            }
            isCompleted = true
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        }
    }

    /// The other scheduler has its own identifier, because the system only allows one handler for each.
    static let identifier = "\(Bundle.main.bundleIdentifier ?? "app").tasks.refresh"

    /// Whether the app's `Info.plist` allows the refresh.
    private static var isEnabled: Bool {
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        return identifiers.contains(identifier) && modes.contains("fetch")
    }

    private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "BackgroundRefresh")

    /// Registers what the system should run. This has to happen before the app has finished launching.
    ///
    /// - Parameter refresh: Refreshes everything, and returns whether that worked.
    func register(_ refresh: @escaping @MainActor () async -> Bool) {
        guard Self.isEnabled else {
            logger.notice(
                """
                Tasks aren't refreshed in the background. To turn this on, add '\(Self.identifier, privacy: .public)' to \
                BGTaskSchedulerPermittedIdentifiers and 'fetch' to UIBackgroundModes.
                """
            )
            return
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            MainActor.assumeIsolated {
                Run(of: task).start(refresh)
            }
        }
    }

    /// Asks the system to run the refresh after a certain date. This replaces an earlier request.
    func schedule(after date: Date) {
        guard Self.isEnabled else {
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        request.earliestBeginDate = date
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The simulator doesn't support this, and the user can turn it off.
            logger.notice("The background refresh couldn't be scheduled: \(error)")
        }
    }
}
#endif
