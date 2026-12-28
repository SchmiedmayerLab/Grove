//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
import GroveFHIRContract
public import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskOccurrence {
    /// A completion of an occurrence, as it is stored.
    public struct Completion: Identifiable, Hashable, Sendable {
        /// The id of the ``resource``.
        public let id: String
        /// When the user completed the occurrence.
        public let completedAt: Date
        /// The references to the results that the app passed in, such as questionnaire answers.
        public let results: [Reference]

        private let shared: SharedResource<ModelsR4.Task>

        /// The FHIR `Task` in which the completion is stored.
        public var resource: ModelsR4.Task {
            shared.resource
        }

        init(id: String, completedAt: Date, results: [Reference], resource: ModelsR4.Task) {
            self.id = id
            self.completedAt = completedAt
            self.results = results
            self.shared = SharedResource(resource)
        }
    }
}


// MARK: Writing

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskOccurrence.Completion {
    /// Creates a new completion.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence that the user completed.
    ///   - subject: The exact text for the user's reference.
    ///   - date: When the user completed the occurrence.
    ///   - timeZone: The time zone in which the user is.
    ///   - result: A reference to the result.
    init(of occurrence: TaskOccurrence, by subject: String, at date: Date, in timeZone: TimeZone, result: Reference?) throws {
        let resource = try ModelsR4.Task(status: .completed, of: occurrence, by: subject, at: date, in: timeZone, result: result)
        let id = resource.id?.value?.string ?? ""
        let completedAt = resource.authoredOn?.value?.pointInTime?.date ?? date
        self.init(id: id, completedAt: completedAt, results: result.map { [$0] } ?? [], resource: resource)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler.Change {
    /// The change that stores a new `Task`, which says that the user has done or skipped an occurrence.
    init(storing task: ModelsR4.Task) {
        self = task.status.value == .cancelled ? .skip(task) : .complete(task)
    }

    /// The change that stores that the user skips an occurrence now.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence.
    ///   - subject: The exact text for the user's reference.
    ///   - date: The current point in time.
    ///   - timeZone: The time zone in which the user is.
    ///   - reason: Why the user skips it.
    static func skip(
        _ occurrence: TaskOccurrence,
        by subject: String,
        at date: Date,
        in timeZone: TimeZone,
        reason: CodeableConcept?
    ) throws -> Self {
        .skip(try ModelsR4.Task(status: .cancelled, of: occurrence, by: subject, at: date, in: timeZone, reason: reason))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.Task {
    /// Creates the resource for an occurrence that the user has done or skipped now.
    ///
    /// - Parameters:
    ///   - status: `completed` or `cancelled`.
    ///   - occurrence: The occurrence.
    ///   - subject: The exact text for the user's reference.
    ///   - date: When the user did or skipped the occurrence.
    ///   - timeZone: The time zone in which the user is.
    ///   - reason: Why the user skipped the occurrence.
    ///   - result: A reference to the result.
    init(
        status: TaskStatus,
        of occurrence: TaskOccurrence,
        by subject: String,
        at date: Date,
        in timeZone: TimeZone,
        reason: CodeableConcept? = nil,
        result: Reference? = nil
    ) throws {
        self.init(
            status: status,
            of: occurrence.id,
            id: UUID().uuidString.lowercased(),
            versionID: occurrence.shownVersionID,
            subject: subject,
            at: try ExchangeInstant.fhirDateTime(date, offsetIn: timeZone),
            reason: reason,
            result: result
        )
    }

    /// Creates the resource for an occurrence that the user has done or skipped.
    ///
    /// - Parameters:
    ///   - status: `completed` or `cancelled`.
    ///   - occurrence: The occurrence.
    ///   - id: The id of the `Task`.
    ///   - versionID: The id of the version that the user saw.
    ///   - subject: The exact text for the user's reference.
    ///   - happenedAt: When the user did or skipped the occurrence, with the UTC offset of their device.
    ///   - writtenAt: When the resource is written, if that is later.
    ///   - reason: Why the user skipped the occurrence.
    ///   - result: A reference to the result.
    init(
        status: TaskStatus,
        of occurrence: TaskOccurrence.ID,
        id: String,
        versionID: String,
        subject: String,
        at happenedAt: DateTime,
        writtenAt: DateTime? = nil,
        reason: CodeableConcept? = nil,
        result: Reference? = nil
    ) {
        var parts = [Extension(url: SchedulerFormat.Part.date, value: .date(FHIRPrimitive(FHIRDate(occurrence.date))))]
        if let time = occurrence.time {
            parts.append(Extension(url: SchedulerFormat.Part.time, value: .time(FHIRPrimitive(FHIRTime(time)))))
        }
        self.init(
            authoredOn: FHIRPrimitive(writtenAt ?? happenedAt),
            executionPeriod: Period(end: FHIRPrimitive(happenedAt)),
            extension: [Extension(extension: parts, url: SchedulerFormat.Extension.occurrence)],
            focus: Reference(
                identifier: occurrence.task.fhirIdentifier,
                reference: FHIRPrimitive(FHIRString("ServiceRequest/\(versionID)"))
            ),
            for: Reference(reference: FHIRPrimitive(FHIRString(subject))),
            id: FHIRPrimitive(FHIRString(id)),
            intent: "order",
            lastModified: FHIRPrimitive(writtenAt ?? happenedAt),
            output: result.map { [TaskOutput(type: CodeableConcept(text: "Result"), value: .reference($0))] },
            status: FHIRPrimitive(status),
            statusReason: reason
        )
    }
}
