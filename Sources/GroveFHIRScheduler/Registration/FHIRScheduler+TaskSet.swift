//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// The name of a list of tasks that one part of an app manages, such as the app's own tasks or those of a study.
    ///
    /// An app always sets all tasks of a set together, with ``FHIRScheduler/setTasks(_:of:revision:run:)``. The new list replaces the old one: a task that isn't
    /// in it ends. Tasks of other sets stay as they are. Every set has its own revision, and can be ended and started again on its own.
    ///
    /// Most apps only need ``main``. Give each part that changes independently a set of its own, and write its name in one place only:
    ///
    /// ```swift
    /// extension FHIRScheduler.TaskSet {
    ///     static let reminders = Self("https://example.org/my-app/task-sets/reminders")
    /// }
    /// ```
    public struct TaskSet: Hashable, Sendable, CustomStringConvertible {
        /// The app's own tasks.
        ///
        /// It is stored under the scheduler's ``FHIRScheduler/identifierSystem``, followed by `/task-sets/main`.
        public static let main = TaskSet(uri: nil)

        /// The URI, or `nil` for the main set, whose URI depends on the scheduler.
        private let uri: String?

        public var description: String {
            uri ?? "main"
        }

        /// Creates the name of a task set.
        ///
        /// - Parameter uri: The URI under which the set is stored, without spaces and special characters. It has to be the same on all platforms, and must never
        ///     change, because a task can't move to another set.
        public init(_ uri: String) {
            self.init(uri: uri)
        }

        /// Reads the name of a set that is stored.
        init(_ uri: String, in identifierSystem: String) {
            self = uri == TaskSet.main.uri(in: identifierSystem) ? .main : TaskSet(uri)
        }

        private init(uri: String?) {
            self.uri = uri
        }

        /// The URI under which the set is stored.
        ///
        /// - Parameter identifierSystem: The system of the app's task identifiers.
        package func uri(in identifierSystem: String) -> String {
            uri ?? "\(identifierSystem)/task-sets/main"
        }
    }
}
