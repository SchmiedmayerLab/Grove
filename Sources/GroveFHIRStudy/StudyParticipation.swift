//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import GroveFHIRScheduler


/// When a user takes part in a study, and when they did before.
///
/// The app stores this value once per user, for example with the other data of their account, because all of their devices need the same one:
///
/// ```swift
/// // The user joins the study.
/// var participation = StudyParticipation(joinedOn: LocalDate(.now))
/// // The user leaves it.
/// participation.leave(on: LocalDate(.now))
/// // The user joins it again.
/// participation.rejoin(on: LocalDate(.now), .startOver)
/// ```
///
/// Two devices can change it at the same time. Store it in a way that a period is never overwritten once it exists, and that the earliest end counts, for
/// example with a transaction on the server. Only use a value that the server has confirmed.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct StudyParticipation: Hashable, Sendable {
    /// A time in which the user took part without a break.
    public struct Period: Hashable, Codable, Sendable {
        /// The number of the enrollment that the period belongs to, counted from 1.
        ///
        /// The study's tasks are different ones in each enrollment, and count from its first day.
        public let enrollment: Int
        /// The day on which the user joined, or joined again.
        public let start: LocalDate
        /// The day on which the user left, or `nil` if they are taking part. The study's tasks don't apply on this day any more.
        ///
        /// It can be in the future, for example if everyone takes part for 90 days.
        public fileprivate(set) var end: LocalDate?

        /// Creates a period.
        ///
        /// - Parameters:
        ///   - enrollment: The number of the enrollment that the period belongs to, counted from 1.
        ///   - start: The day on which the user joined, or joined again.
        ///   - end: The day on which the user left, or will leave.
        public init(enrollment: Int, start: LocalDate, end: LocalDate? = nil) {
            self.enrollment = enrollment
            self.start = start
            self.end = end
        }
    }

    /// What happens to the tasks of a study when the user joins it again.
    public enum RejoinBehavior: Hashable, Sendable {
        /// The user gets new tasks, which count from the day on which they join. What they did before stays as history.
        case startOver
        /// The tasks of the last enrollment come back, and keep their rhythm. Tasks that were due once and whose day is over don't come back.
        ///
        /// If the user has data from `StudyManager` that hasn't moved yet, tasks that are due once and are still open there do come back.
        case resume
    }

    /// The reason why periods don't fit together.
    public struct InvalidPeriods: Error, Hashable, Sendable, CustomStringConvertible {
        public let description: String
    }

    /// The periods in which the user takes part, the first one first. There is at least one.
    public private(set) var periods: [Period]

    private var last: Period {
        get {
            periods[periods.count - 1]
        }
        set {
            periods[periods.count - 1] = newValue
        }
    }

    /// Creates the participation of a user who joins a study for the first time.
    ///
    /// - Parameters:
    ///   - date: The day on which the user has finished joining. If they need several days for this, it is the last one, because tasks that were due before
    ///       would be missed.
    ///   - end: The day on which the study ends for this user, if it is known. The study's tasks don't apply on this day any more.
    public init(joinedOn date: LocalDate, until end: LocalDate? = nil) {
        self.periods = [Period(enrollment: 1, start: date, end: end.map { max($0, date) })]
    }

    /// Creates a participation from its periods, for example from what a server has recorded.
    ///
    /// - Parameter periods: The periods, the first one first.
    /// - Throws: An error if there are no periods, if they overlap, or if their enrollments aren't numbered from 1 without gaps.
    public init(periods: [Period]) throws(InvalidPeriods) {
        guard let first = periods.first else {
            throw InvalidPeriods(description: "There are no periods.")
        }
        guard first.enrollment == 1 else {
            throw InvalidPeriods(description: "The first enrollment has the number \(first.enrollment) instead of 1.")
        }
        for period in periods {
            if let end = period.end, end < period.start {
                throw InvalidPeriods(description: "The period that starts on \(period.start) ends before that, on \(end).")
            }
        }
        for (period, next) in zip(periods, periods.dropFirst()) {
            guard let end = period.end, end <= next.start else {
                throw InvalidPeriods(description: "The period that starts on \(period.start) hasn't ended when the next one starts on \(next.start).")
            }
            guard next.enrollment == period.enrollment || next.enrollment == period.enrollment + 1 else {
                throw InvalidPeriods(description: "The enrollment \(period.enrollment) is followed by \(next.enrollment).")
            }
        }
        self.periods = periods
    }

    /// Ends the participation, because the user leaves the study.
    ///
    /// This has no effect if the user has left before that day already.
    ///
    /// - Parameter date: The day on which the user leaves. The study's tasks don't apply on this day any more. If it is in the future, repeating tasks that are
    ///     stored already only end when that day has come, or with the next revision of the study.
    public mutating func leave(on date: LocalDate) {
        guard last.end.map({ date < $0 }) ?? true else {
            return
        }
        last.end = max(date, last.start)
    }

    /// Starts to take part again.
    ///
    /// If the user is still taking part, ``RejoinBehavior/resume`` has no effect, and ``RejoinBehavior/startOver`` starts a new enrollment. An app can use this
    /// if the user has installed it again, and it wants them to start from the beginning.
    ///
    /// An end that is only one day ahead counts as reached, because it can already be tomorrow in the time zone in which the user has left. The new period then
    /// starts on that day.
    ///
    /// - Parameters:
    ///   - date: The day on which the user joins.
    ///   - behavior: What happens to the tasks of the study.
    public mutating func rejoin(on date: LocalDate, _ behavior: RejoinBehavior) {
        switch behavior {
        case .startOver:
            leave(on: date)
        case .resume:
            guard let end = last.end, end <= date.adding(days: 1) else {
                return
            }
        }
        periods.append(Period(
            enrollment: behavior == .startOver ? last.enrollment + 1 : last.enrollment,
            start: max(date, last.end ?? date)
        ))
    }
}


/// The periods are encoded in a form that is the same on all platforms, such as `{"periods": [{"enrollment": 1, "start": "2027-01-04"}]}`.
@available(iOS 18, macOS 15, watchOS 11, *)
extension StudyParticipation: Codable {
    private enum CodingKeys: String, CodingKey {
        case periods
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let periods = try container.decode([Period].self, forKey: .periods)
        do {
            try self.init(periods: periods)
        } catch {
            throw DecodingError.dataCorruptedError(forKey: .periods, in: container, debugDescription: error.description)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(periods, forKey: .periods)
    }
}
