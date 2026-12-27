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


/// A completion of an occurrence, as it is stored.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskCompletion: Identifiable, Hashable, Sendable {
    /// The id of the ``resource``.
    public let id: String
    /// When the user completed the occurrence.
    public let completedAt: Date
    /// The references to the results that the app passed in, such as questionnaire answers.
    public let results: [Reference]
    /// The FHIR `Task` in which the completion is stored.
    public let resource: ModelsR4.Task
}


// MARK: Writing

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskCompletion {
    /// Creates a new completion.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence that the user completed.
    ///   - subject: The exact text for the user's reference.
    ///   - date: When the user completed the occurrence.
    ///   - timeZone: The time zone in which the user is.
    ///   - result: A reference to the result.
    init(of occurrence: TaskOccurrence, by subject: String, at date: Date, in timeZone: TimeZone, result: Reference?) throws {
        self.id = UUID().uuidString.lowercased()
        self.completedAt = date
        self.results = result.map { [$0] } ?? []
        self.resource = ModelsR4.Task(
            completing: occurrence.id,
            id: id,
            versionID: occurrence.shownVersionID,
            subject: subject,
            at: try ExchangeInstant.fhirDateTime(date, offsetIn: timeZone),
            result: result
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.Task {
    /// Creates the resource for a completion.
    ///
    /// - Parameters:
    ///   - id: The id of the `Task`.
    ///   - occurrence: The occurrence that the user completed.
    ///   - versionID: The id of the version that the user saw.
    ///   - subject: The exact text for the user's reference.
    ///   - completedAt: When the user completed the occurrence, with the UTC offset of their device.
    ///   - result: A reference to the result.
    init(completing occurrence: TaskOccurrence.ID, id: String, versionID: String, subject: String, at completedAt: DateTime, result: Reference?) {
        var parts = [Extension(url: SchedulerFormat.Part.date, value: .date(FHIRPrimitive(FHIRDate(occurrence.date))))]
        if let time = occurrence.time {
            parts.append(Extension(url: SchedulerFormat.Part.time, value: .time(FHIRPrimitive(FHIRTime(time)))))
        }
        self.init(
            authoredOn: FHIRPrimitive(completedAt),
            executionPeriod: Period(end: FHIRPrimitive(completedAt)),
            extension: [Extension(extension: parts, url: SchedulerFormat.Extension.occurrence)],
            focus: Reference(
                identifier: occurrence.task.fhirIdentifier,
                reference: FHIRPrimitive(FHIRString("ServiceRequest/\(versionID)"))
            ),
            for: Reference(reference: FHIRPrimitive(FHIRString(subject))),
            id: FHIRPrimitive(FHIRString(id)),
            intent: "order",
            lastModified: FHIRPrimitive(completedAt),
            output: result.map { [TaskOutput(type: CodeableConcept(text: "Result"), value: .reference($0))] },
            status: FHIRPrimitive(.completed)
        )
    }
}
