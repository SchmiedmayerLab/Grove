//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// A revision of a task set, in one of the set's runs.
    ///
    /// A version names the revision that wrote it, and the one that ended it.
    public struct TaskSetRevision: Hashable, Sendable {
        /// The URI of the task set.
        public let set: String
        /// How often the set has been started, counted from 1.
        public let run: Int
        /// The revision, or `nil` if the whole run was ended.
        public let revision: Int?

        /// Creates a revision of a task set.
        ///
        /// - Parameters:
        ///   - set: The URI of the task set.
        ///   - run: How often the set has been started, counted from 1.
        ///   - revision: The revision, or `nil` for the end of the whole run.
        package init(set: String, run: Int, revision: Int?) {
            self.set = set
            self.run = run
            self.revision = revision
        }

        /// Whether this is newer than another revision. The end of a run is newer than every revision of the run.
        func isNewer(than other: TaskSetRevision) -> Bool {
            // `Int.max` is a valid revision on platforms with 32 bits, so the end of a run needs a larger number.
            (run, revision.map(Int64.init) ?? .max) > (other.run, other.revision.map(Int64.init) ?? .max)
        }

        /// Whether both are the same revision of the same run.
        func isSameRevision(as other: TaskSetRevision) -> Bool {
            run == other.run && revision == other.revision
        }
    }
}
