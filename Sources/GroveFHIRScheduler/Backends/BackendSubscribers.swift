//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Synchronization


/// The open streams of a backend.
@available(iOS 18, macOS 15, watchOS 11, *)
package final class BackendSubscribers: Sendable {
    /// The streams that are open at one moment.
    package struct Streams: Sendable {
        /// Increases when a stream is opened while no other one is open.
        package fileprivate(set) var connection = 0
        fileprivate var continuations: [UUID: AsyncStream<FHIRScheduler.BackendUpdate>.Continuation] = [:]

        /// Sends an update to these streams, and not to one that was opened later.
        ///
        /// - Returns: Whether at least one of them was still open.
        @discardableResult
        package func send(_ update: FHIRScheduler.BackendUpdate) -> Bool {
            var isSent = false
            for continuation in continuations.values {
                if case .enqueued = continuation.yield(update) {
                    isSent = true
                }
            }
            return isSent
        }
    }

    /// Nothing may be sent while this is locked: a task that is cancelled closes its stream while Swift has locked the task, and sending something to it
    /// needs both locks in the other order.
    private let streams = Mutex(Streams())

    /// The streams that are open now.
    package var current: Streams {
        streams.withLock { $0 }
    }

    /// Whether no stream is open.
    package var isEmpty: Bool {
        streams.withLock { $0.continuations.isEmpty }
    }

    package init() {}

    /// Opens a stream that begins with the current snapshot.
    ///
    /// - Parameters:
    ///   - current: Returns the current snapshot, or `nil` if there is none yet.
    ///   - onClose: Is called when the stream was closed.
    package func makeStream(
        current: @escaping @Sendable () async -> FHIRScheduler.Snapshot?,
        onClose: @escaping @Sendable () -> Void = {}
    ) -> AsyncStream<FHIRScheduler.BackendUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.streams.withLock { _ = $0.continuations.removeValue(forKey: id) }
            onClose()
        }
        streams.withLock { streams in
            streams.connection += streams.continuations.isEmpty ? 1 : 0
            streams.continuations[id] = continuation
        }
        Task {
            if let snapshot = await current() {
                continuation.yield(.snapshot(snapshot))
            }
        }
        return stream
    }

    /// Sends an update to all open streams.
    ///
    /// - Returns: Whether at least one of them was still open.
    @discardableResult
    package func send(_ update: FHIRScheduler.BackendUpdate) -> Bool {
        current.send(update)
    }
}
