//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import ModelsR4


/// What a stored `Task` says about an occurrence.
@available(iOS 18, macOS 15, watchOS 11, *)
struct OccurrenceRecord: Sendable {
    enum Status: Sendable {
        case completed(TaskOccurrence.Completion)
        case cancelled(reason: CodeableConcept?)
        case failed(reason: CodeableConcept?)
        /// The `Task` counts as if it didn't exist.
        case enteredInError
    }

    let id: String
    let occurrence: TaskOccurrence.ID
    let authoredOn: PointInTime
    /// When the user did or skipped the occurrence. If that isn't known, it is when the `Task` was written.
    let happenedAt: PointInTime
    /// The local date of ``happenedAt``, where the user was.
    let day: LocalDate
    /// The id of the version that the `Task` points to.
    let versionID: String
    /// The version in another scheduler that the `Task` comes from, or `nil` if it wasn't imported.
    let earlierVersion: EarlierVersion?
    let status: Status

    var completion: TaskOccurrence.Completion? {
        if case .completed(let completion) = status { completion } else { nil }
    }
}


// MARK: Reading

@available(iOS 18, macOS 15, watchOS 11, *)
extension OccurrenceRecord {
    /// Reads a `Task` that belongs to the scheduler, and checks everything that "Data format" requires.
    init(_ task: ModelsR4.Task) throws(UnsupportedFormat) {
        guard let id = task.id?.value?.string, id.isFHIRID else {
            throw UnsupportedFormat("The id is missing or not valid.")
        }
        guard task.modifierExtension == nil, task.implicitRules == nil, task.output?.contains(where: { $0.modifierExtension != nil }) != true else {
            throw UnsupportedFormat("The resource has a modifier extension or implicit rules, which can change its meaning.")
        }
        guard task.intent.value?.string == "order" else {
            throw UnsupportedFormat("The intent isn't 'order'.")
        }
        guard let identifier = task.focus?.identifier.flatMap(TaskIdentifier.init(_:)), let versionID = task.focus?.serviceRequestID else {
            throw UnsupportedFormat("The focus doesn't name a task and one of its versions.")
        }
        try identifier.checkCharacters()
        guard task.for?.reference?.value != nil else {
            throw UnsupportedFormat("There is no user.")
        }
        guard let authoredOn = task.authoredOn?.value?.pointInTime, let lastModified = task.lastModified?.value?.pointInTime else {
            throw UnsupportedFormat("The authoring date or the date of the last change is missing, has no time or UTC offset, or is a leap second.")
        }
        guard authoredOn <= lastModified else {
            throw UnsupportedFormat("The resource was changed before it was written.")
        }
        let happened = try Self.whenItHappened(task)
        self.id = id
        self.authoredOn = authoredOn
        self.happenedAt = happened.at
        self.day = happened.on
        self.versionID = versionID
        self.earlierVersion = EarlierVersion(of: task)
        self.occurrence = try TaskOccurrence.ID(task: identifier, occurrenceOf: task)
        self.status = try Self.status(of: task, id: id)
    }

    /// Whether a `Task` belongs to the scheduler.
    static func isRecord(_ task: ModelsR4.Task) -> Bool {
        !task.extensions(named: SchedulerFormat.Extension.occurrence).isEmpty
    }

    private static func whenItHappened(_ task: ModelsR4.Task) throws(UnsupportedFormat) -> (at: PointInTime, on: LocalDate) {
        // A server doesn't always know when the user skipped an occurrence.
        guard let dateTime = (task.executionPeriod?.end ?? task.authoredOn)?.value,
              let pointInTime = dateTime.pointInTime, let day = LocalDate(dateTime.date) else {
            throw UnsupportedFormat("The time at which the occurrence was done or skipped has no time or no UTC offset, or is a leap second.")
        }
        return (pointInTime, day)
    }

    private static func status(of task: ModelsR4.Task, id: String) throws(UnsupportedFormat) -> Status {
        switch task.status.value {
        case .completed:
            guard let completedAt = task.executionPeriod?.end?.value?.pointInTime else {
                throw UnsupportedFormat("The time of the completion is missing, has no UTC offset, or is a leap second.")
            }
            let results: [Reference] = task.output?.compactMap { output in
                if case .reference(let reference) = output.value { reference } else { nil }
            } ?? []
            return .completed(TaskOccurrence.Completion(id: id, completedAt: completedAt.date, results: results, resource: task))
        case .cancelled:
            return .cancelled(reason: task.statusReason)
        case .failed:
            return .failed(reason: task.statusReason)
        case .enteredInError:
            return .enteredInError
        default:
            throw UnsupportedFormat("The status '\(task.status.value?.rawValue ?? "")' isn't supported.")
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskOccurrence.ID {
    fileprivate init(task: TaskIdentifier, occurrenceOf resource: ModelsR4.Task) throws(UnsupportedFormat) {
        guard let occurrence = try resource.onlyExtension(SchedulerFormat.Extension.occurrence),
              case .date(let date) = try occurrence.onlyExtension(SchedulerFormat.Part.date)?.value,
              let date = LocalDate(try date.plainValue("The date of the occurrence")) else {
            throw UnsupportedFormat("The occurrence has no complete date.")
        }
        guard let time = try occurrence.onlyExtension(SchedulerFormat.Part.time) else {
            self.init(task: task, date: date, time: nil)
            return
        }
        guard case .time(let time) = time.value, let time = LocalTime(try time.plainValue("The time of the occurrence")) else {
            throw UnsupportedFormat("The time of the occurrence isn't in the form 09:00:00.")
        }
        self.init(task: task, date: date, time: time)
    }
}
