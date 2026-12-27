//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveFHIRScheduler
import Synchronization


/// A backend that a test can slow down, take offline or let fail.
@available(iOS 18, macOS 15, watchOS 11, *)
actor ControllableBackend: SchedulerBackend {
    struct Failure: Error {}

    nonisolated let subject: String
    /// The number of streams that someone still reads.
    nonisolated let numberOfOpenStreams = Mutex(0)

    private let subscribers = BackendSubscribers()
    private var store = ResourceStore()
    private var number: Int
    private var isOnline = true
    private var failsToSave: @Sendable ([SchedulerChange]) -> Bool = { _ in false }
    private var refuses: @Sendable ([SchedulerChange]) -> Bool = { _ in false }
    private var isHeld = false
    private var isHeldOnlyForSaves = false
    private var held: [CheckedContinuation<Void, Never>] = []
    /// The number of calls that wait until the test releases them.
    private(set) var numberOfHeldCalls = 0
    private(set) var numberOfCatchUps = 0
    /// The changes of all calls to ``save(_:)`` that didn't throw.
    private(set) var saved: [[SchedulerChange]] = []

    /// - Parameter number: The number of the first snapshot.
    init(_ subject: String = "Patient/x", number: Int = 0) {
        self.subject = subject
        self.number = number
    }

    nonisolated func updates() -> AsyncStream<SchedulerBackendUpdate> {
        let updates = subscribers.makeStream {
            await self.isOnline ? self.snapshot() : nil
        }
        let (stream, continuation) = AsyncStream.makeStream(of: SchedulerBackendUpdate.self)
        let task = Task {
            for await update in updates {
                continuation.yield(update)
            }
        }
        numberOfOpenStreams.withLock { $0 += 1 }
        continuation.onTermination = { _ in
            task.cancel()
            self.numberOfOpenStreams.withLock { $0 -= 1 }
        }
        return stream
    }

    func save(_ changes: [SchedulerChange]) async throws -> SchedulerSnapshot {
        await waitIfHeld()
        guard !failsToSave(changes) else {
            throw Failure()
        }
        saved.append(changes)
        do {
            guard !refuses(changes) else {
                throw Failure()
            }
            try store.apply(changes)
        } catch {
            refuse(changes)
        }
        return publish()
    }

    func catchUp() async throws -> SchedulerSnapshot {
        numberOfCatchUps += 1
        if !isHeldOnlyForSaves {
            await waitIfHeld()
        }
        try Task.checkCancellation()
        guard isOnline else {
            throw Failure()
        }
        // Some backends send a snapshot whenever they catch up.
        return publish()
    }

    /// Holds back all calls from now on, until ``release()``.
    func hold(onlySaves: Bool = false) {
        isHeld = true
        isHeldOnlyForSaves = onlySaves
    }

    func release() {
        isHeld = false
        for continuation in held {
            continuation.resume()
        }
        held = []
    }

    func setOnline(_ isOnline: Bool) {
        self.isOnline = isOnline
    }

    func setFailsToSave(_ failsToSave: @escaping @Sendable ([SchedulerChange]) -> Bool) {
        self.failsToSave = failsToSave
    }

    func setRefuses(_ refuses: @escaping @Sendable ([SchedulerChange]) -> Bool) {
        self.refuses = refuses
    }

    func load(_ json: LosslessJSONValue) {
        store.load(json)
        publish()
    }

    func refuse(_ changes: [SchedulerChange]) {
        subscribers.send(.problem(.refused(changes, reason: "Refused")))
    }

    func loseConnection() {
        subscribers.send(.problem(.disconnected(reason: "Lost")))
    }

    @discardableResult
    func publish() -> SchedulerSnapshot {
        number += 1
        let snapshot = snapshot()
        subscribers.send(.snapshot(snapshot))
        return snapshot
    }

    private func snapshot() -> SchedulerSnapshot {
        store.snapshot(number: number)
    }

    private func waitIfHeld() async {
        guard isHeld else {
            return
        }
        numberOfHeldCalls += 1
        await withCheckedContinuation { held.append($0) }
        numberOfHeldCalls -= 1
    }
}
