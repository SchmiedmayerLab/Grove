//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import GroveFHIRScheduler
import GroveScheduler


/// Converts the points in time at which the old scheduler starts the events of a task into local dates and times.
@available(iOS 18, macOS 15, watchOS 11, *)
struct EventTimes {
    /// The time zone in which the task was created. A task that is due once doesn't contain it.
    let timeZone: TimeZone
    private let isAllDay: Bool

    init(_ schedule: Schedule) {
        timeZone = schedule.recurrence?.calendar.timeZone ?? .current
        isAllDay = schedule.duration.isAllDay
    }

    func date(of start: Date) -> LocalDate {
        // An event that takes the whole day starts at midnight in the time zone in which the device was. This finds the nearest midnight in the task's one.
        LocalDate(isAllDay ? start.addingTimeInterval(12 * 60 * 60) : start, in: timeZone)
    }

    func time(of start: Date) -> LocalTime? {
        isAllDay ? nil : LocalTime(start, in: timeZone)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Outcome {
    /// The id of the completion that this outcome becomes.
    var completionID: String {
        id.uuidString.lowercased()
    }
}
#endif
