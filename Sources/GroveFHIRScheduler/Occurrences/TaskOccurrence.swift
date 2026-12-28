//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import ModelsR4


/// One date, or one date and time, on which a task is due.
///
/// Occurrences aren't stored. The scheduler calculates them from the stored versions and completions of a task.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskOccurrence: Identifiable, Hashable, Sendable {
    /// Identifies an occurrence on all devices, in every version of its task.
    public struct ID: Hashable, Sendable {
        /// The task.
        public let task: TaskIdentifier
        /// The local date.
        public let date: LocalDate
        /// The local time, or `nil` if the occurrence takes the whole day.
        public let time: LocalTime?

        /// Creates the identity of an occurrence.
        package init(task: TaskIdentifier, date: LocalDate, time: LocalTime?) {
            self.task = task
            self.date = date
            self.time = time
        }
    }

    /// What happened to an occurrence.
    public enum State: Hashable, Sendable {
        /// The user hasn't completed the occurrence.
        case open
        /// The user completed the occurrence.
        case done
        /// The user skipped the occurrence, or a study excused them from it. They can still complete it.
        case skipped
        /// The occurrence was closed without being done.
        case failed
    }

    /// A `Task` that says that an occurrence was skipped.
    struct Skip: Hashable, Sendable {
        let id: String
        let authoredOn: PointInTime
    }

    /// Identifies the occurrence.
    public let id: ID
    /// What happened to the occurrence.
    public let state: State
    /// The title. For a done occurrence, it is the one that the user saw, or what the app's string catalog says for it now.
    public let title: TaskDefinition.Text
    /// The instructions. For a done occurrence, they are the ones that the user saw, or what the app's string catalog says for them now.
    public let instructions: TaskDefinition.Text?
    /// The version of the task that the occurrence belongs to. For a done occurrence, it is the one that the user saw.
    ///
    /// If that version isn't stored on this device yet or isn't supported, another one of the same task stands in for it, or this is `nil` if there is
    /// none. The `focus` of a completion's ``TaskOccurrence/Completion/resource`` always names the version that the user saw.
    public let version: TaskVersion?
    /// All completions of the occurrence, the earliest one first. There can be several if several devices completed it.
    public let completions: [Completion]
    /// The stored resources that say that the occurrence was skipped, also if the user completed it afterwards.
    let skips: [Skip]
    /// Why the occurrence was skipped or has failed, if someone wrote it down.
    public let statusReason: CodeableConcept?

    /// When the user may complete the occurrence.
    public let completionPolicy: TaskDefinition.CompletionPolicy

    /// How long the occurrence lasts, or `nil` if it lasts until the end of its day.
    package let duration: Swift.Duration?
    /// Whether the occurrence would be open without its completions.
    ///
    /// If the task doesn't have the occurrence any more, it would disappear instead. If a server has closed it, it would be skipped or failed.
    package let isOpenIfUndone: Bool
    /// The id of the version whose title is shown, which a new completion has to point to.
    let shownVersionID: String
    /// The reference to the user. Two users can have the same task at the same time, so the id alone doesn't tell them apart.
    let subject: String

    /// The local date.
    public var date: LocalDate {
        id.date
    }

    /// The local time, or `nil` if the occurrence takes the whole day.
    public var time: LocalTime? {
        id.time
    }

    /// The point in time at which the occurrence starts.
    ///
    /// - Parameter timeZone: The time zone in which the user is.
    public func start(in timeZone: TimeZone = .current) -> Date {
        timeZone.date(of: date, at: time ?? .midnight)
    }

    /// The point in time at which the occurrence ends.
    ///
    /// - Parameter timeZone: The time zone in which the user is.
    public func end(in timeZone: TimeZone = .current) -> Date {
        let start = start(in: timeZone)
        return if let duration {
            start.addingTimeInterval(duration / Swift.Duration.seconds(1))
        } else {
            // In a few time zones, the last hour of a day can be left out. A time in it is moved to the next day.
            max(start, timeZone.start(of: date.adding(days: 1)))
        }
    }

    /// Whether the occurrence is over, but still open.
    ///
    /// - Parameters:
    ///   - now: The current point in time.
    ///   - timeZone: The time zone in which the user is.
    public func isMissed(at now: Date = .now, in timeZone: TimeZone = .current) -> Bool {
        state == .open && end(in: timeZone) <= now
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskOccurrence.ID: Comparable {
    /// Orders by date and time. An occurrence that takes the whole day comes first on its date.
    public static func < (lhs: Self, rhs: Self) -> Bool {
        let lhsTime = lhs.time?.secondOfDay ?? -1
        let rhsTime = rhs.time?.secondOfDay ?? -1
        return if (lhs.date, lhsTime) == (rhs.date, rhsTime) {
            lhs.task < rhs.task
        } else {
            (lhs.date, lhsTime) < (rhs.date, rhsTime)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskOccurrence {
    /// Creates the current state of an occurrence that a user has seen before.
    ///
    /// Whether it is completed and whether it can be completed now depends on the current state. What the user saw stays.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence as the user saw it.
    ///   - current: The current state, or `nil` if the task doesn't have the occurrence any more.
    init(seen occurrence: TaskOccurrence, current: TaskOccurrence?) {
        self.init(
            id: occurrence.id,
            state: current?.state ?? .open,
            title: occurrence.title,
            instructions: occurrence.instructions,
            version: occurrence.version,
            completions: current?.completions ?? [],
            skips: current?.skips ?? [],
            statusReason: current?.statusReason,
            completionPolicy: (current ?? occurrence).completionPolicy,
            duration: (current ?? occurrence).duration,
            isOpenIfUndone: current?.isOpenIfUndone ?? false,
            shownVersionID: occurrence.shownVersionID,
            subject: occurrence.subject
        )
    }
}
