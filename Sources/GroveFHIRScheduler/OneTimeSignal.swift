//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFoundation
import Synchronization


/// Something that happens once, and that others can wait for.
@available(iOS 18, macOS 15, watchOS 11, *)
final class OneTimeSignal: Sendable {
    private struct State {
        var hasHappened = false
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())

    /// Lets everybody who waits continue. Nobody has to wait from now on.
    func send() {
        let continuations = state.withLock { state in
            state.hasHappened = true
            defer {
                state.waiting = [:]
            }
            return Array(state.waiting.values)
        }
        for continuation in continuations {
            continuation.resume()
        }
    }

    /// Waits until it has happened. This ends early if the caller is cancelled, or if it takes too long.
    ///
    /// - Parameter limit: How long to wait, or `nil` for no limit.
    nonisolated(nonsending) func wait(atMost limit: Duration? = nil) async {
        let id = UUID()
        var timeout: Task<Void, Never>?
        defer {
            timeout?.cancel()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isOver = state.withLock { state in
                    // If the caller is cancelled right after this, `stopWaiting` has to wait for the lock, and finds the continuation.
                    guard !state.hasHappened, !Task.isCancelled else {
                        return true
                    }
                    state.waiting[id] = continuation
                    return false
                }
                guard !isOver else {
                    continuation.resume()
                    return
                }
                // If the time began earlier, it could be over before there is anything to continue.
                timeout = limit.map { limit in
                    Task {
                        await withTimeout(of: limit) {
                            stopWaiting(id)
                        }
                    }
                }
            }
        } onCancel: {
            stopWaiting(id)
        }
    }

    private func stopWaiting(_ id: UUID) {
        state.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
    }
}
