//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// Something that the scheduler reports to the app. It is also logged.
    public enum Issue: Hashable, Sendable {
        /// A stored resource isn't supported, for example because a newer version of the app wrote it. It is left as it is.
        case unsupported(UnsupportedResource)
        /// A task has changed, but the revision of its task set hasn't. The change is ignored, because other devices couldn't tell which one is newer.
        case revisionNotIncreased(task: TaskIdentifier, revision: Int)
        /// A task belongs to another task set. It can't move, and needs a new identifier in the new set.
        case otherTaskSet(task: TaskIdentifier, set: TaskSet)
        /// Something in a task set can't become a task, for example because its time is 24:00. The other tasks of the set are registered.
        ///
        /// This is a mistake in what the tasks come from. For a study, the id is the one of the schedule.
        case taskLeftOut(id: String, set: TaskSet, reason: String)
        /// Changes weren't stored, because the server refused them.
        case refused([Change], reason: String)
        /// The connection was lost, and the backend can't restore it by itself.
        case disconnected(reason: String)

        /// A stored resource that the scheduler doesn't support. It is left as it is.
        public struct UnsupportedResource: Hashable, Sendable {
            /// The type and the id of the resource, such as `ServiceRequest/1234`.
            public let reference: String
            /// The task that the resource belongs to, if that can be read.
            public let task: TaskIdentifier?
            /// Why the resource isn't supported.
            public let reason: String
        }
    }
}
