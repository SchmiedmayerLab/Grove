//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveScheduler
import Testing


/// Tests when a launch or a return to the foreground rebuilds the pending notifications, for an app without a registered background refresh task.
///
/// Unit tests have no notification center, so these tests check the decision itself rather than a rebuild.
@Suite
struct SchedulerNotificationsFallbackTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test
    func refreshesOnceTheRefreshDateHasPassed() {
        #expect(SchedulerNotifications.isRefreshDueWithoutBackgroundTask(
            backgroundTaskRegistered: false,
            earliestRefreshDate: now.addingTimeInterval(-60),
            now: now
        ))
    }

    @Test
    func refreshesOnTheRefreshDate() {
        #expect(SchedulerNotifications.isRefreshDueWithoutBackgroundTask(
            backgroundTaskRegistered: false,
            earliestRefreshDate: now,
            now: now
        ))
    }

    @Test
    func doesNotRefreshBeforeTheRefreshDate() {
        #expect(!SchedulerNotifications.isRefreshDueWithoutBackgroundTask(
            backgroundTaskRegistered: false,
            earliestRefreshDate: now.addingTimeInterval(60),
            now: now
        ))
    }

    @Test
    func doesNotRefreshWithoutARefreshDate() {
        #expect(!SchedulerNotifications.isRefreshDueWithoutBackgroundTask(
            backgroundTaskRegistered: false,
            earliestRefreshDate: nil,
            now: now
        ))
    }

    /// The registered background task does the refresh, so a launch leaves it alone.
    @Test
    func leavesThePassedRefreshDateToTheBackgroundTask() {
        #expect(!SchedulerNotifications.isRefreshDueWithoutBackgroundTask(
            backgroundTaskRegistered: true,
            earliestRefreshDate: now.addingTimeInterval(-60),
            now: now
        ))
    }
}
