//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
#if os(iOS) || os(visionOS)
import BackgroundTasks
#endif
import Foundation
import OSLog


/// A refresh that the system has started. Only the system can create a `BGTask`, so tests replace it.
@available(iOS 18, macOS 15, watchOS 11, *)
protocol StartedRefresh: AnyObject {
    /// What the system calls shortly before it stops the app. It doesn't say on which thread.
    var expirationHandler: (() -> Void)? { get set }

    func setTaskCompleted(success: Bool)
}


/// Runs a refresh, and tells the system exactly once how it ended.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
final class RefreshRun {
    private let started: any StartedRefresh
    private var isCompleted = false

    init(of started: any StartedRefresh) {
        self.started = started
    }

    func start(_ refresh: @escaping @MainActor () async -> Bool) {
        let refreshing = Task {
            complete(success: await refresh())
        }
        // The system stops the app if it doesn't get an answer in time.
        started.expirationHandler = {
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
        started.expirationHandler = nil
        started.setTaskCompleted(success: success)
    }
}


#if os(iOS) || os(visionOS)
/// Asks the system to wake up the app from time to time.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
enum BackgroundRefresh {
    /// The other scheduler has its own identifier, because the system only allows one handler for each.
    static let identifier = "\(Bundle.main.bundleIdentifier ?? "app").tasks.refresh"

    private static let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "BackgroundRefresh")
    /// Whether the system knows what to run. Without that, it ends the app when it runs a request.
    private static var isRegistered = false

    /// Whether the app's `Info.plist` allows the refresh.
    private static var isEnabled: Bool {
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        return identifiers.contains(identifier) && modes.contains("fetch")
    }

    /// Registers what the system should run. The system only accepts this once, and only before the app has finished launching.
    ///
    /// - Parameter refresh: Refreshes everything, and returns whether that worked.
    static func register(_ refresh: @escaping @MainActor () async -> Bool) {
        guard isEnabled else {
            logger.notice(
                """
                Tasks aren't refreshed in the background. To turn this on, add '\(identifier, privacy: .public)' to \
                BGTaskSchedulerPermittedIdentifiers and 'fetch' to UIBackgroundModes.
                """
            )
            return
        }
        guard !isRegistered else {
            return
        }
        isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                // The request is used up now. The next one has to be there even if this refresh doesn't come to its end.
                schedule(after: .now.addingTimeInterval(24 * 60 * 60))
                RefreshRun(of: task).start(refresh)
            }
        }
    }

    /// Asks the system to run the refresh after a certain date. This replaces an earlier request.
    static func schedule(after date: Date) {
        guard isRegistered else {
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = date
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch BGTaskScheduler.Error.tooManyPendingTaskRequests {
            logger.error(
                """
                Tasks aren't refreshed in the background, because the app has already asked for another refresh, and the system only allows one. \
                Call FHIRScheduler.refresh() when that one runs.
                """
            )
        } catch {
            // The simulator doesn't support this, and the user can turn it off.
            logger.notice("The background refresh couldn't be scheduled: \(error)")
        }
    }
}


extension BGTask: StartedRefresh {}
#endif
#endif
