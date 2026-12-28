//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
package import ModelsR4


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
        /// Whether the other scheduler has deleted the completion, so that it was found by what happened afterwards.
        let isRestored: Bool

        package init(task: String, effectiveFrom: Date, start: Date, isRestored: Bool = false) {
            self.task = task
            self.effectiveFrom = effectiveFrom
            self.start = start
            self.isRestored = isRestored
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
    /// When the user did what this event follows, or `nil` if it doesn't follow anything.
    let triggeredAt: Date?

    package init(
        id: String,
        task: String,
        date: LocalDate,
        time: LocalTime?,
        completedAt: Date,
        timeZone: TimeZone,
        origin: Origin,
        skipReason: CodeableConcept? = nil,
        triggeredAt: Date? = nil
    ) {
        self.id = id
        self.task = task
        self.date = date
        self.time = time
        self.completedAt = completedAt
        self.timeZone = timeZone
        self.origin = origin
        self.skipReason = skipReason
        self.triggeredAt = triggeredAt
    }
}
