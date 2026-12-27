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
final class BackendSubscribers: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<SchedulerBackendUpdate>.Continuation]>([:])

    /// Opens a stream that begins with the current snapshot.
    func makeStream(current: @escaping @Sendable () async -> SchedulerSnapshot?) -> AsyncStream<SchedulerBackendUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: SchedulerBackendUpdate.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.continuations.withLock { _ = $0.removeValue(forKey: id) }
        }
        continuations.withLock { $0[id] = continuation }
        Task {
            if let snapshot = await current() {
                continuation.yield(.snapshot(snapshot))
            }
        }
        return stream
    }

    func send(_ update: SchedulerBackendUpdate) {
        for continuation in continuations.withLock({ Array($0.values) }) {
            continuation.yield(update)
        }
    }
}
