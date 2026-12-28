//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveFHIRScheduler


/// Why a list has no tasks.
@available(iOS 18, macOS 15, watchOS 11, *)
enum EmptyReason: Hashable {
    /// The data on the device is still being read.
    case loading
    /// The data can't be read, and the scheduler tries again.
    case unreadable
    /// There is nothing on the device yet, and the server hasn't answered.
    case notLoaded
    case nothingToDo
    /// Nobody is signed in, or the app hasn't said yet who it is.
    case signedOut

    @MainActor
    init(of scheduler: FHIRScheduler) {
        if scheduler.user == nil {
            self = .signedOut
        } else if scheduler.isConnected {
            self = scheduler.hasTasks || scheduler.isCaughtUp ? .nothingToDo : .notLoaded
        } else {
            let hasProblem = scheduler.issues.contains { issue in
                if case .disconnected = issue { true } else { false }
            }
            self = hasProblem ? .unreadable : .loading
        }
    }
}
