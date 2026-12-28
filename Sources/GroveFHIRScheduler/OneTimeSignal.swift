//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFoundation


/// Something that happens once, and that others can wait for.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
final class OneTimeSignal {
    private var hasHappened = false
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    nonisolated init() {}

    /// Lets everybody who waits continue. Nobody has to wait from now on.
    func send() {
        hasHappened = true
        let continuations = waiting.values
        waiting = [:]
        for continuation in continuations {
            continuation.resume()
        }
    }

    /// Waits until it has happened. This ends early if the caller is cancelled, or if it takes too long.
    ///
    /// - Parameter limit: How long to wait, or `nil` for no limit.
    func wait(atMost limit: Duration? = nil) async {
        let id = UUID()
        let timeout = limit.map { limit in
            Task {
                await withTimeout(of: limit) {
                    await stopWaiting(id)
                }
            }
        }
        defer {
            timeout?.cancel()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if hasHappened || Task.isCancelled {
                    continuation.resume()
                } else {
                    waiting[id] = continuation
                }
            }
        } onCancel: {
            Task {
                await stopWaiting(id)
            }
        }
    }

    private func stopWaiting(_ id: UUID) {
        waiting.removeValue(forKey: id)?.resume()
    }
}
