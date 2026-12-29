//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
package import Foundation
import GroveFHIRContract
package import ModelsR4


/// A version of a task in another scheduler, as it is noted in a completion that was imported.
@available(iOS 18, macOS 15, watchOS 11, *)
struct EarlierVersion: Hashable, Sendable {
    /// The id of the task in the other scheduler.
    private let task: String
    /// When the version began, in milliseconds, or `nil` if FHIR can't express it, such as `Date.distantPast`.
    private let effectiveFrom: PointInTime?
    /// The start of the event that was completed. It is only needed if it isn't known when the version began.
    private let start: PointInTime?

    /// - Parameters:
    ///   - task: The id of the task in the other scheduler.
    ///   - effectiveFrom: When the version began.
    ///   - start: The start of the event that was completed.
    init(of task: String, from effectiveFrom: Date, start: Date) {
        self.init(task: task, effectiveFrom: try? ExchangeInstant.fhirDateTime(effectiveFrom), start: try? ExchangeInstant.fhirDateTime(start))
    }

    /// Reads the version to which a stored `Task` belongs, or returns `nil` if it wasn't imported.
    init?(of resource: ModelsR4.Task) {
        guard let origin = resource.extensions(named: SchedulerFormat.Extension.migratedFrom).first,
              case .string(let task) = origin.extensions(named: SchedulerFormat.Part.task).first?.value, let task = task.value?.string else {
            return nil
        }
        let dates = [SchedulerFormat.Part.effectiveFrom, SchedulerFormat.Part.start].map { part -> DateTime? in
            guard case .dateTime(let date) = origin.extensions(named: part).first?.value else {
                return nil
            }
            return date.value
        }
        self.init(task: task, effectiveFrom: dates[0], start: dates[1])
    }

    private init(task: String, effectiveFrom: DateTime?, start: DateTime?) {
        self.task = task
        self.effectiveFrom = effectiveFrom?.pointInTime
        self.start = self.effectiveFrom == nil ? start?.pointInTime : nil
    }
}


/// What another scheduler has recorded about an event that the user has done or skipped, and that moves to this one.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct EarlierCompletion: Hashable, Sendable {
    /// Where a completion comes from. This is only stored as information for later.
    package struct Origin: Hashable, Sendable {
        /// The id of the task in the other scheduler.
        let task: String
        /// When the version of the task began that the completion belongs to.
        let effectiveFrom: Date
        /// The start of the event that was completed.
        let start: Date
        /// When all versions of the task with this event began, if the other scheduler has deleted the completion. It was found by what happened afterwards.
        let restoredFrom: [Date]

        /// The versions with this event, if the completion was restored.
        var restoredVersions: Set<EarlierVersion> {
            Set(restoredFrom.map { EarlierVersion(of: task, from: $0, start: start) })
        }

        package init(task: String, effectiveFrom: Date, start: Date, restoredFrom: [Date] = []) {
            self.task = task
            self.effectiveFrom = effectiveFrom
            self.start = start
            self.restoredFrom = restoredFrom
        }
    }

    /// The id of the completion in the other scheduler, which becomes the id of the `Task`. This is how an import knows what is already there.
    let id: String
    /// The id of the task in this scheduler.
    let task: String
    /// The local date on which the task was due.
    let date: LocalDate
    /// The local time at which the task was due, or `nil` if it took the whole day.
    let time: LocalTime?
    /// When the user completed the task.
    let completedAt: Date
    /// The time zone in which the task was due.
    let timeZone: TimeZone
    let origin: Origin
    /// Why the user skipped the event, or `nil` if they did it.
    let skipReason: CodeableConcept?
    /// When the event was created, if the task was due once. If it follows something, that is when the user did it.
    let createdAt: Date?

    package init(
        id: String,
        task: String,
        date: LocalDate,
        time: LocalTime?,
        completedAt: Date,
        timeZone: TimeZone,
        origin: Origin,
        skipReason: CodeableConcept? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.task = task
        self.date = date
        self.time = time
        self.completedAt = completedAt
        self.timeZone = timeZone
        self.origin = origin
        self.skipReason = skipReason
        self.createdAt = createdAt
    }
}
