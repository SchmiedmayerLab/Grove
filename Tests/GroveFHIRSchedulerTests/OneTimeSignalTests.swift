//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveFHIRScheduler
import Testing


@Suite(.timeLimit(.minutes(1)))
@MainActor
struct OneTimeSignalTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func everybodyContinues() async {
        let signal = OneTimeSignal()
        let waiting = (0..<3).map { _ in Task { await signal.wait() } }
        await Task.yield()
        signal.send()
        for task in waiting {
            await task.value
        }
        // It has already happened.
        await signal.wait()
        signal.send()
    }

    /// Only the task that was cancelled stops waiting, whether this happens before or while it waits.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func cancelledTaskStopsWaiting(isCancelledFirst: Bool) async throws {
        let signal = OneTimeSignal()
        var hasContinued = false
        let other = Task {
            await signal.wait()
            hasContinued = true
        }
        let cancelled = Task { await signal.wait() }
        if !isCancelledFirst {
            try await Task.sleep(for: .milliseconds(20))
        }
        cancelled.cancel()
        await cancelled.value
        #expect(!hasContinued)
        signal.send()
        await other.value
        #expect(hasContinued)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func waitingHasALimit() async {
        let signal = OneTimeSignal()
        let start = ContinuousClock.now
        await signal.wait(atMost: .milliseconds(30))
        #expect(ContinuousClock.now - start >= .milliseconds(30))
        signal.send()
        // It doesn't take the whole time if it has already happened.
        await signal.wait(atMost: .seconds(300))
    }

    /// The time can be over before the caller has really begun to wait.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func waitingEndsAlsoWithoutAnyTime() async {
        let signal = OneTimeSignal()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<1000 {
                        await signal.wait(atMost: .zero)
                    }
                }
            }
        }
    }
}
