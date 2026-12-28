//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// Stores the scheduler's resources for one user, and tells the scheduler when they change.
    ///
    /// Every backend has to give the guarantees B1 to B9 that are listed in `docs/fhir-scheduler/backends.md`. In short:
    ///
    /// - When ``save(_:)`` returns, the changes can't get lost on this device any more, and the returned snapshot contains them.
    /// - The changes of one call are stored together or not at all.
    /// - A resource that exists is never overwritten, and the status of a resource changes only once.
    /// - Fields that the backend or the scheduler doesn't know are kept.
    ///
    /// A backend belongs to one user and to one ``FHIRScheduler``. Several devices share their state through the server that their backends use.
    ///
    /// Apps can't implement a backend of their own yet, because only Grove can create a ``FHIRScheduler/Snapshot``.
    nonisolated public protocol Backend: Sendable {
        /// The exact text for `ServiceRequest.subject.reference` and `Task.for.reference` of the user, such as `Patient/1234`.
        ///
        /// It has to be the same on all devices of the user, because the ids of stored resources depend on it.
        var subject: String { get }

        /// Everything that the backend reports. Reading this property connects to the stored data, and gives every caller a stream of their own.
        ///
        /// The backend sends a snapshot at the beginning, and another one after every change. It also sends one when a lost connection to the
        /// server comes back, even if nothing has changed. The connection closes when the iteration ends.
        var updates: AsyncStream<BackendUpdate> { get }

        /// Stores changes that belong together.
        ///
        /// It returns when the changes can no longer get lost on this device, without waiting for a server. If they turn out to have no effect,
        /// because another device was faster or the server refuses them, the backend sends ``FHIRScheduler/BackendUpdate/refused(_:reason:)``.
        ///
        /// - Parameter changes: The changes. Either all of them are stored, or none.
        /// - Returns: A snapshot that contains the changes, unless they had no effect.
        /// - Throws: An error if the changes couldn't be stored on this device. None of them is stored then.
        @discardableResult
        func save(_ changes: [Change]) async throws -> Snapshot

        /// Asks the server for everything that it has now.
        ///
        /// - Returns: A snapshot that contains it.
        /// - Throws: An error if the server can't be reached. Data from a local cache isn't enough.
        func catchUp() async throws -> Snapshot
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// Something that a backend tells the scheduler.
    public enum BackendUpdate: Sendable {
        /// The current resources.
        case snapshot(Snapshot)
        /// A call to ``FHIRScheduler/Backend/save(_:)`` had no effect, because another device was faster or the server refused it.
        ///
        /// The backend sends it before the snapshot that shows what is really stored.
        case refused([Change], reason: String)
        /// The connection was lost, and the backend can't restore it by itself.
        case disconnected(reason: String)
    }
}
