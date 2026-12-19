//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Schmiedmayer Lab and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Dispatch
import GroveFoundation
import Testing


@Suite
struct AsyncSemaphoreCancellationTests {
    /// Resumed tasks cannot run while the test holds the executor's serial queue.
    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private final class QueueExecutor: TaskExecutor {
        let queue = DispatchQueue(label: "AsyncSemaphoreCancellationTests")

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async {
                job.runSynchronously(on: self.asUnownedTaskExecutor())
            }
        }

        func wait(on semaphore: AsyncSemaphore) -> Task<Void, any Error> {
            Task.detached(executorPreference: self) {
                try await semaphore.waitCheckingCancellation()
            }
        }
    }

    private static var supportsTaskExecutor: Bool {
        if #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) {
            return true
        }
        return false
    }

    @Test(.enabled(if: AsyncSemaphoreCancellationTests.supportsTaskExecutor))
    func cancelledBeforeWaitingKeepsThePermit() async throws {
        guard #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) else {
            return
        }
        let semaphore = AsyncSemaphore(value: 1)
        let executor = QueueExecutor()
        let waiter = executor.queue.sync {
            let waiter = executor.wait(on: semaphore)
            waiter.cancel()
            return waiter
        }
        await #expect(throws: CancellationError.self) {
            try await waiter.value
        }
        try await verifyBalance(semaphore, executor: executor, available: 1)
    }

    @Test(.enabled(if: AsyncSemaphoreCancellationTests.supportsTaskExecutor))
    func cancellationBeforeGrantRestoresTheWaiterCount() async throws {
        guard #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) else {
            return
        }
        let semaphore = AsyncSemaphore(value: 0)
        let executor = QueueExecutor()
        let waiter = executor.wait(on: semaphore)
        let didResume = executor.queue.sync {
            waiter.cancel()
            return semaphore.signal()
        }
        #expect(!didResume)
        await #expect(throws: CancellationError.self) {
            try await waiter.value
        }
        try await verifyBalance(semaphore, executor: executor, available: 1)
    }

    @Test(.enabled(if: AsyncSemaphoreCancellationTests.supportsTaskExecutor))
    func cancellationAfterGrantDoesNotReturnThePermit() async throws {
        guard #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) else {
            return
        }
        let semaphore = AsyncSemaphore(value: 0)
        let executor = QueueExecutor()
        let waiter = executor.wait(on: semaphore)
        let didResume = executor.queue.sync {
            let didResume = semaphore.signal()
            // The permit has been granted, but the signalled waiter cannot run yet.
            waiter.cancel()
            return didResume
        }
        #expect(didResume)
        try await waiter.value
        #expect(waiter.isCancelled)
        try await verifyBalance(semaphore, executor: executor, available: 0)
    }

    @Test(.enabled(if: AsyncSemaphoreCancellationTests.supportsTaskExecutor))
    func cancellationAfterCancelAllDoesNotReturnThePermitTwice() async throws {
        guard #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) else {
            return
        }
        let semaphore = AsyncSemaphore(value: 0)
        let executor = QueueExecutor()
        let first = executor.wait(on: semaphore)
        let second = executor.wait(on: semaphore)
        executor.queue.sync {
            semaphore.cancelAll()
            first.cancel()
            second.cancel()
        }
        await #expect(throws: CancellationError.self) {
            try await first.value
        }
        await #expect(throws: CancellationError.self) {
            try await second.value
        }
        try await verifyBalance(semaphore, executor: executor, available: 0)
    }

    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private func verifyBalance(_ semaphore: AsyncSemaphore, executor: QueueExecutor, available: Int) async throws {
        let waiters = (0...available).map { _ in executor.wait(on: semaphore) }
        executor.queue.sync {
            // Exactly one waiter must have been suspended.
            #expect(semaphore.signal())
            #expect(!semaphore.signal())
            semaphore.signalAll()
        }
        for waiter in waiters {
            try await waiter.value
        }

        let reuse = executor.wait(on: semaphore)
        // The extra signal above must provide a permit for the next wait.
        #expect(!executor.queue.sync { semaphore.signal() })
        try await reuse.value
    }
}
