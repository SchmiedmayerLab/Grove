//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Something that went wrong in a backend after a call had returned.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum SchedulerBackendProblem: Sendable {
    /// A call to ``SchedulerBackend/save(_:)`` had no effect, because another device was faster or the server refused it.
    ///
    /// The backend sends it before the snapshot that shows what is really stored.
    case refused([SchedulerChange], reason: String)
    /// The connection was lost, and the backend can't restore it by itself.
    case disconnected(reason: String)
}


/// Something that a backend tells the scheduler.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum SchedulerBackendUpdate: Sendable {
    /// The current resources.
    case snapshot(SchedulerSnapshot)
    /// Something went wrong.
    case problem(SchedulerBackendProblem)
}
