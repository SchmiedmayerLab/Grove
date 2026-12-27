//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Something that the scheduler reports to the app. It is also logged.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum SchedulerIssue: Hashable, Sendable {
    /// A stored resource isn't supported, for example because a newer version of the app wrote it. It is left as it is.
    case unsupported(UnsupportedResource)
    /// A task has changed, but the revision of its task set hasn't. The change is ignored, because other devices couldn't tell which one is newer.
    case revisionNotIncreased(task: TaskIdentifier, revision: Int)
    /// A task belongs to another task set. It can't move, and needs a new identifier in the new set.
    case otherTaskSet(task: TaskIdentifier, set: String)
    /// Changes weren't stored, because the server refused them.
    case refused([SchedulerChange], reason: String)
    /// The connection was lost, and the backend can't restore it by itself.
    case disconnected(reason: String)
}
