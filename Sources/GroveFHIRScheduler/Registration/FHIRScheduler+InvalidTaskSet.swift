//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// The reason why a task set can't be registered or ended.
    public enum InvalidTaskSet: Error, Hashable, Sendable, CustomStringConvertible {
        /// The URI, the run or the revision of the task set isn't valid.
        case set(TaskSet, reason: String)
        /// One of the tasks isn't valid.
        case task(id: String, reason: String)

        /// What isn't valid, without the name of the set or the id of the task.
        package var reason: String {
            switch self {
            case .set(_, let reason), .task(_, let reason): reason
            }
        }

        public var description: String {
            switch self {
            case let .set(set, reason): "The task set '\(set)' isn't valid: \(reason)"
            case let .task(id, reason): "The task '\(id)' isn't valid: \(reason)"
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler.TaskSetRevision {
    /// Checks the revision and the tasks that are registered as it.
    ///
    /// - Parameter identifierSystem: The system of the app's task identifiers.
    package func validate(_ tasks: [TaskDefinition], in identifierSystem: String) throws(FHIRScheduler.InvalidTaskSet) {
        let name = FHIRScheduler.TaskSet(set, in: identifierSystem)
        // FHIR limits both numbers to 31 bits.
        guard set.isCanonicalURI else {
            throw .set(name, reason: "It has to be a URI without spaces and special characters.")
        }
        guard (1...Int(Int32.max)).contains(run) else {
            throw .set(name, reason: "The run \(run) isn't a number from 1 to 2,147,483,647.")
        }
        if let revision, !(0...Int(Int32.max)).contains(revision) {
            throw .set(name, reason: "The revision \(revision) isn't a number from 0 to 2,147,483,647.")
        }
        var ids: Set<String> = []
        for task in tasks {
            try task.validate()
            guard ids.insert(task.id).inserted else {
                throw .task(id: task.id, reason: "Another task in the set has the same id.")
            }
        }
    }
}
