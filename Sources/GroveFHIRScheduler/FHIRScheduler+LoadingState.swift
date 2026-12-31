//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// How much the scheduler knows about the tasks of the user.
    public enum LoadingState: Hashable, Sendable {
        /// Nobody is signed in, or the app hasn't said yet who it is.
        case signedOut
        /// The data is being read. Without data on the device, this lasts until the server has answered, or until the device notices that it is offline.
        case loading
        /// There are no tasks on the device, and they can't be read, for example because the server doesn't allow it. The scheduler tries again, and the reason
        /// is in ``FHIRScheduler/issues``.
        case failed
        /// There are no tasks on the device, and the server hasn't answered yet, for example because the device is offline.
        ///
        /// This doesn't mean that the user has no tasks.
        case notLoaded
        /// The tasks and completions are those that the device already had, because nothing has come from the server yet. Something new can be missing.
        case notUpdated
        /// Everything that the server had when the scheduler connected is there.
        ///
        /// If there are no tasks now, the user has none, except for those that the app still has to register.
        /// ``FHIRScheduler/setTasks(_:of:revision:run:)`` returns ``FHIRScheduler/TaskSetStatus/waiting`` if they have to wait for the server.
        case loaded
    }

    /// How much the scheduler knows about the tasks of the user.
    ///
    /// ``occurrences(on:)`` is empty if there is nothing to do, but also if the tasks couldn't be loaded. An app that shows its own list uses this property to
    /// tell its users which of the two it is.
    public var loadingState: LoadingState {
        if user == nil {
            .signedOut
        } else if isCaughtUp {
            .loaded
        } else if hasTasks {
            .notUpdated
        } else if issues.contains(where: { if case .disconnected = $0 { true } else { false } }) {
            .failed
        } else {
            isConnected ? .notLoaded : .loading
        }
    }
}
