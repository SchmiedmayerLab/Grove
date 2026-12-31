//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Another scheduler that a device has used before, and whose tasks move to this one.
///
/// It is only asked once the server was reached and it is known which user is signed in. If it throws, the scheduler changes nothing and tries again later.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
package protocol EarlierScheduler: Sendable {
    /// Adds the start date and the first day that a task had in the other scheduler.
    ///
    /// - Parameters:
    ///   - definition: A task that isn't stored yet.
    ///   - today: The current date on this device.
    func adapt(_ definition: TaskDefinition, today: LocalDate) throws -> TaskDefinition

    /// All completions of the tasks that move, also those that were imported before.
    ///
    /// - Parameter user: The reference to the user who is signed in, to whom the completions belong from now on.
    func completions(for user: String) throws -> [EarlierCompletion]

    /// Is called when all completions are stored. The user can complete something in the other scheduler until then, but not afterwards.
    ///
    /// It is called again if the stored tasks have changed since, for example because the server has refused one of them.
    ///
    /// - Parameters:
    ///   - completions: The ids of all stored completions.
    ///   - tasks: The ids of all tasks that have a version in this scheduler. The completions of others can't be imported yet.
    ///   - isConfirmed: Whether everything is stored, and the server has confirmed it, so that nothing can get lost any more.
    func didImport(_ completions: Set<String>, of tasks: Set<String>, isConfirmed: Bool) throws
}
