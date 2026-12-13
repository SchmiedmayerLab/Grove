//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


extension Calendar {
    /// The calendar date answers are recorded in: Gregorian, like FHIR's `date`, `time` and `dateTime`,
    /// whichever calendar the participant reads dates in.
    package static func dateAnswers(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Kind.DateTimeConfig.Style {
    /// The components an answer of this style records.
    package var components: Set<Calendar.Component> {
        switch self {
        case .dateOnly:
            [.year, .month, .day]
        case .timeOnly:
            [.hour, .minute, .second]
        case .dateAndTime:
            [.year, .month, .day, .hour, .minute, .second]
        }
    }

    /// The answer of this style for `date`, as a participant in `timeZone` reads it.
    ///
    /// The answer is Gregorian whichever calendar the participant reads dates in: 3 December 2569 in the
    /// Buddhist calendar is recorded as 2026-12-03. A date and time also records its UTC offset at `date`,
    /// so it names one instant and its export states the offset the participant answered in.
    package func answer(for date: Date, in timeZone: TimeZone) -> DateComponents {
        var answer = Calendar.dateAnswers(in: timeZone).dateComponents(components, from: date)
        if self == .dateAndTime {
            answer.timeZone = TimeZone(secondsFromGMT: timeZone.secondsFromGMT(for: date)) ?? timeZone
        }
        return answer
    }
}


extension DateComponents {
    /// A FHIR dateTime carries a clock only with a full date and at least one clock component.
    package var hasDateTimeClock: Bool {
        year != nil && month != nil && day != nil
            && (hour != nil || minute != nil || second != nil || nanosecond != nil)
    }

    /// These components with a date in another calendar restated in the Gregorian calendar of date answers.
    ///
    /// Only components that name their `calendar`, as `Calendar.dateComponents(in:from:)` does, can say that they
    /// are in another calendar; all others are taken as Gregorian and come back unchanged.
    package func restatedForDateAnswer() -> DateComponents {
        guard let calendar, calendar.identifier != .gregorian, year != nil else {
            return self
        }
        var whole = self
        whole.nanosecond = nil
        guard let instant = calendar.date(from: whole) else {
            return self
        }
        let present = Set<Calendar.Component>([.year, .month, .day, .hour, .minute, .second]).filter { value(for: $0) != nil }
        var restated = Calendar.dateAnswers(in: timeZone ?? calendar.timeZone).dateComponents(present, from: instant)
        restated.timeZone = timeZone
        restated.nanosecond = nanosecond
        return restated
    }
}
