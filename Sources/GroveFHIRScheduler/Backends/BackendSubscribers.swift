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
    private let continuations = Mutex<[UUID: AsyncStream<FHIRScheduler.BackendUpdate>.Continuation]>([:])

    /// Whether no stream is open.
    package var isEmpty: Bool {
        continuations.withLock { $0.isEmpty }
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
            self?.continuations.withLock { _ = $0.removeValue(forKey: id) }
            onClose()
        }
        continuations.withLock { $0[id] = continuation }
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
        var isSent = false
        for continuation in continuations.withLock({ Array($0.values) }) {
            if case .enqueued = continuation.yield(update) {
                isSent = true
            }
        }
        return isSent
    }
}
