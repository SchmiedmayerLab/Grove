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
    ///   - user: The reference to the user who is signed in.
    func adapt(_ definition: TaskDefinition, today: LocalDate, for user: String) throws -> TaskDefinition

    /// All completions of the tasks that move, also those that were imported before.
    func completions(of user: String) throws -> [EarlierCompletion]

    /// All versions that this device has of the tasks that follow others.
    ///
    /// The other scheduler can delete a completion after it was imported. The versions still show that it was imported from this device.
    func versionsOfFollowUps() throws -> Set<EarlierVersion>

    /// Is called when all completions are stored. The user can complete something in the other scheduler until then, but not afterwards.
    ///
    /// It is called again if the stored tasks have changed since, for example because the server has refused one of them.
    ///
    /// - Parameter tasks: The ids of all tasks that have a version in this scheduler. The completions of others can't be imported yet.
    func didImportCompletions(of tasks: Set<String>) throws
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension EarlierScheduler {
    package func versionsOfFollowUps() throws -> Set<EarlierVersion> {
        []
    }
}
