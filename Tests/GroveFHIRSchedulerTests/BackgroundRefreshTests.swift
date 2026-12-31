//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
@testable import GroveFHIRScheduler
import Testing


/// Tests how the scheduler answers the system when it has started a refresh in the background.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct BackgroundRefreshTests {
    /// The part that iOS plays.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private final class SystemRefresh: StartedRefresh {
        var expirationHandler: (() -> Void)?
        /// What the scheduler has told the system. More than one answer would stop the app.
        var answers: [Bool] = []

        func setTaskCompleted(success: Bool) {
            answers.append(success)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func resultReachesTheSystem(success: Bool) async throws {
        let started = SystemRefresh()
        RefreshRun(of: started).start { success }
        #expect(started.expirationHandler != nil)
        while started.answers.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(started.answers == [success])
        #expect(started.expirationHandler == nil)
    }

    /// The system says that the time is over on any thread, and possibly just when the refresh ends.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func systemRunsOutOfTime(refreshEndsAtTheSameMoment: Bool) async throws {
        let started = SystemRefresh()
        var refresh: CheckedContinuation<Void, Never>?
        var wasCancelled = false
        var hasEnded = false
        RefreshRun(of: started).start {
            await withCheckedContinuation { refresh = $0 }
            wasCancelled = Task.isCancelled
            hasEnded = true
            return true
        }
        while refresh == nil {
            try await Task.sleep(for: .milliseconds(1))
        }
        nonisolated(unsafe) let handler = try #require(started.expirationHandler)
        if refreshEndsAtTheSameMoment {
            refresh?.resume()
        }
        await Task.detached { handler() }.value
        if !refreshEndsAtTheSameMoment {
            while started.answers.isEmpty {
                try await Task.sleep(for: .milliseconds(1))
            }
            #expect(started.answers == [false])
            #expect(started.expirationHandler == nil)
            refresh?.resume()
        }
        while !hasEnded {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(refreshEndsAtTheSameMoment || wasCancelled)
        #expect(started.answers.count == 1)
        #expect(started.expirationHandler == nil)
    }
}
#endif
