//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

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
@available(iOS 18, macOS 15, watchOS 11, *)
public protocol SchedulerBackend: Sendable {
    /// The exact text for `ServiceRequest.subject.reference` and `Task.for.reference` of the user, such as `Patient/1234`.
    ///
    /// It has to be the same on all devices of the user, because the ids of stored resources depend on it.
    var subject: String { get }

    /// Connects to the stored data.
    ///
    /// The backend sends a snapshot at the beginning, and another one after every change. It also sends one when a lost connection to the
    /// server comes back, even if nothing has changed. The connection closes when the iteration ends.
    func updates() -> AsyncStream<SchedulerBackendUpdate>

    /// Stores changes that belong together.
    ///
    /// It returns when the changes can no longer get lost on this device, without waiting for a server. If they turn out to have no effect,
    /// because another device was faster or the server refuses them, the backend sends a ``SchedulerBackendProblem``.
    ///
    /// - Parameter changes: The changes. Either all of them are stored, or none.
    /// - Returns: A snapshot that contains the changes, unless they had no effect.
    /// - Throws: An error if the changes couldn't be stored on this device. None of them is stored then.
    @discardableResult
    func save(_ changes: [SchedulerChange]) async throws -> SchedulerSnapshot

    /// Asks the server for everything that it has now.
    ///
    /// - Returns: A snapshot that contains it.
    /// - Throws: An error if the server can't be reached. Data from a local cache isn't enough.
    func catchUp() async throws -> SchedulerSnapshot
}
