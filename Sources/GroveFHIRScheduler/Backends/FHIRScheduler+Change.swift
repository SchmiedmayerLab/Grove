//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// A change to the stored resources. There is no general way to update or delete a resource.
    public enum Change: Hashable, Sendable {
        /// Stores a new version. It has no effect if a `ServiceRequest` with the same id exists.
        case create(ServiceRequest)
        /// Ends an active version: its status becomes `revoked`, and `boundsPeriod.end` becomes the last day.
        ///
        /// The extension `grove-scheduler-ended-by` with the revision and the id of this change is added at the end of `extension`. Without it, the version looks
        /// as if a server had ended it, and the scheduler never brings the task back. No other change has the same id, so that a server can tell a device that
        /// was too slow from a change that it receives twice. All other fields stay as they are.
        case end(serviceRequest: String, lastDay: LocalDate, revision: TaskSetRevision, change: String)
        /// Ends an active version that didn't apply on any day: its status becomes `entered-in-error`.
        ///
        /// The extension `grove-scheduler-ended-by` is added as for ``end(serviceRequest:lastDay:revision:change:)``.
        case void(serviceRequest: String, revision: TaskSetRevision, change: String)
        /// Stores a completion. It has no effect if a `Task` with the same id exists.
        case complete(ModelsR4.Task)
        /// Stores that the user has skipped an occurrence. It has no effect if a `Task` with the same id exists.
        case skip(ModelsR4.Task)
        /// Takes back a completion, or that an occurrence was skipped: its status becomes `entered-in-error`, and `lastModified` becomes the given time.
        case undo(task: String, at: DateTime)

        /// The type and the id of the resource that changes, such as `Task/1234`.
        package var reference: String {
            resourceType + "/" + resourceID
        }

        /// The type of the resource that changes.
        var resourceType: String {
            switch self {
            case .create, .end, .void: "ServiceRequest"
            case .complete, .skip, .undo: "Task"
            }
        }

        /// The id of the resource that changes, which is empty if it has none.
        var resourceID: String {
            switch self {
            case .create(let serviceRequest): serviceRequest.id?.value?.string ?? ""
            case .end(let id, _, _, _), .void(let id, _, _), .undo(let id, _): id
            case .complete(let task), .skip(let task): task.id?.value?.string ?? ""
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler.Change {
    /// The task set for which a version was changed, or `nil` for a change to what the user has done.
    var taskSet: String? {
        switch self {
        case .create(let serviceRequest): (try? FHIRScheduler.TaskSetRevision.registration(of: serviceRequest))?.set
        case .end(_, _, let revision, _), .void(_, let revision, _): revision.set
        case .complete, .skip, .undo: nil
        }
    }

    /// Describes the change without its id and the time at which it was made.
    var fingerprint: String {
        switch self {
        case .create: "create \(reference)"
        case let .end(_, lastDay, revision, _): "end \(reference) \(lastDay) \(revision)"
        case let .void(_, revision, _): "void \(reference) \(revision)"
        case .complete: "complete \(reference)"
        case .skip: "skip \(reference)"
        case .undo: "undo \(reference)"
        }
    }

    /// Whether the server has confirmed what a snapshot says about the resource. Until then, it can come from another change that is refused as well.
    func isDecided(in snapshot: FHIRScheduler.Snapshot) -> Bool {
        !snapshot.unconfirmed.contains(reference)
    }

    /// Whether a snapshot already contains what this change to a `Task` wanted to store.
    func isStored(in snapshot: FHIRScheduler.Snapshot) -> Bool {
        switch self {
        case .complete(let task), .skip(let task):
            // Another device can have undone it already.
            snapshot.tasks.contains { $0.id == task.id }
        case .undo(let id, _):
            snapshot.tasks.contains { $0.id?.value?.string == id && $0.status.value == .enteredInError }
        case .create, .end, .void:
            false
        }
    }
}
