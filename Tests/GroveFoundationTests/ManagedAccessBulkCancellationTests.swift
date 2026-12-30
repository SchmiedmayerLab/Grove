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
struct ManagedAccessBulkCancellationTests {
    private enum TestError: Error {
        case cancelled
    }

    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private final class QueueExecutor: TaskExecutor {
        let queue = DispatchQueue(label: "ManagedAccessBulkCancellationTests")

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async {
                job.runSynchronously(on: self.asUnownedTaskExecutor())
            }
        }
    }

    /// The managed access is confined to one serial queue. Both its async callers
    /// and the test's synchronous operations use that queue.
    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private final class Fixture<Value: Sendable, E: Error>: @unchecked Sendable {
        let executor = QueueExecutor()
        let access = ManagedAsynchronousAccess<Value, E>()

        func onQueue<Result: Sendable>(_ operation: (ManagedAsynchronousAccess<Value, E>) throws -> Result) rethrows -> Result {
            try executor.queue.sync { try operation(access) }
        }
    }

    private static var supportsTaskExecutor: Bool {
        if #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) {
            return true
        }
        return false
    }

    @Test(.enabled(if: ManagedAccessBulkCancellationTests.supportsTaskExecutor), arguments: [false, true])
    func cancelAllCancelsQueuedThrowingAccesses(useCustomError: Bool) async throws {
        guard #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) else {
            return
        }
        let fixture = Fixture<String, any Error>()
        defer { fixture.onQueue { $0.cancelAll() } }

        let active = start(fixture)
        try #require(fixture.onQueue { $0.ongoingAccess })

        let queued = (0..<2).map { _ in
            start(fixture) {
                Issue.record("A cancelled queued access entered its action")
                $0.resume(returning: "Unexpected")
            }
        }
        fixture.onQueue { access in
            access.cancelAll(error: useCustomError ? TestError.cancelled : nil)
            access.cancelAll()
            #expect(!access.ongoingAccess)
        }

        if useCustomError {
            await #expect(throws: TestError.cancelled) {
                try await active.value
            }
        } else {
            await #expect(throws: CancellationError.self) {
                try await active.value
            }
        }
        #expect(active.isCancelled)

        for task in queued {
            await #expect(throws: CancellationError.self) {
                try await task.value
            }
            #expect(!task.isCancelled)
        }
        try await verifyReuse(fixture)
    }

    @Test(.enabled(if: ManagedAccessBulkCancellationTests.supportsTaskExecutor))
    func cancelAllCancelsQueuedNonThrowingContinuations() async throws {
        guard #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) else {
            return
        }
        let fixture = Fixture<Void, Never>()
        defer { fixture.onQueue { $0.cancelAll() } }

        let active = start(fixture)
        try #require(fixture.onQueue { $0.ongoingAccess })

        let queued = (0..<2).map { _ in
            start(fixture) {
                Issue.record("A cancelled queued access entered its action")
                $0.resume()
            }
        }
        fixture.onQueue { access in
            access.cancelAll()
            access.cancelAll()
            #expect(!access.ongoingAccess)
        }

        await #expect(throws: CancellationError.self) {
            try await active.value
        }
        #expect(active.isCancelled)
        for task in queued {
            await #expect(throws: CancellationError.self) {
                try await task.value
            }
            #expect(!task.isCancelled)
        }
        try await verifyReuse(fixture)
    }

    @Test(.enabled(if: ManagedAccessBulkCancellationTests.supportsTaskExecutor))
    func cancelAllPreservesAccessAlreadyGrantedByResume() async throws {
        guard #available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *) else {
            return
        }
        let fixture = Fixture<String, any Error>()
        defer { fixture.onQueue { $0.cancelAll() } }

        let active = start(fixture)
        try #require(fixture.onQueue { $0.ongoingAccess })

        let granted = start(fixture) {
            #expect(!$0.resume(returning: "Second"))
        }
        let queued = start(fixture) {
            Issue.record("A cancelled queued access entered its action")
            $0.resume(returning: "Unexpected")
        }

        fixture.onQueue { access in
            // The next access is granted, but cannot run until the queue is released.
            #expect(access.resume(returning: "First"))
            #expect(!access.ongoingAccess)
            access.cancelAll()
        }
        #expect(try await active.value == "First")
        #expect(try await granted.value == "Second")
        #expect(!active.isCancelled && !granted.isCancelled)
        await #expect(throws: CancellationError.self) {
            try await queued.value
        }
        #expect(!queued.isCancelled && !fixture.onQueue { $0.ongoingAccess })
        try await verifyReuse(fixture)
    }

    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private func verifyReuse(_ fixture: Fixture<String, any Error>) async throws {
        let first = start(fixture)
        try #require(fixture.onQueue { $0.ongoingAccess })
        let second = start(fixture) {
            #expect(!$0.resume(returning: "Second"))
        }

        // The second waiter must have queued behind the reused active access.
        #expect(fixture.onQueue { $0.resume(returning: "First") })
        #expect(try await first.value == "First")
        #expect(try await second.value == "Second")
        #expect(!fixture.onQueue { $0.ongoingAccess })
    }

    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private func verifyReuse(_ fixture: Fixture<Void, Never>) async throws {
        let first = start(fixture)
        try #require(fixture.onQueue { $0.ongoingAccess })
        let second = start(fixture) {
            #expect(!$0.resume())
        }

        #expect(fixture.onQueue { $0.resume() })
        try await first.value
        try await second.value
        #expect(!fixture.onQueue { $0.ongoingAccess })
    }

    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private func start(
        _ fixture: Fixture<String, any Error>,
        action: @escaping @Sendable (ManagedAsynchronousAccess<String, any Error>) -> Void = { _ in }
    ) -> Task<String, any Error> {
        Task.detached(executorPreference: fixture.executor) {
            dispatchPrecondition(condition: .onQueue(fixture.executor.queue))
            return try await fixture.access.perform(isolation: nil) {
                dispatchPrecondition(condition: .onQueue(fixture.executor.queue))
                action(fixture.access)
            }
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, tvOS 18, visionOS 2, *)
    private func start(
        _ fixture: Fixture<Void, Never>,
        action: @escaping @Sendable (ManagedAsynchronousAccess<Void, Never>) -> Void = { _ in }
    ) -> Task<Void, any Error> {
        Task.detached(executorPreference: fixture.executor) {
            dispatchPrecondition(condition: .onQueue(fixture.executor.queue))
            return try await fixture.access.perform(isolation: nil) {
                dispatchPrecondition(condition: .onQueue(fixture.executor.queue))
                action(fixture.access)
            }
        }
    }
}
