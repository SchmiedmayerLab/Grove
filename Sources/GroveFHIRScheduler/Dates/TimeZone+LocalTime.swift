//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension TimeZone {
    /// The point in time at which clocks in this time zone show a date and a time.
    ///
    /// - A time that doesn't exist because the clocks go forward is moved forward by the length of the gap.
    /// - A time that exists twice because the clocks go back is the first of the two.
    package func date(of day: LocalDate, at time: LocalTime) -> Date {
        // The moment at which clocks in UTC show this date and time.
        let localSeconds = TimeInterval(day.dayNumber * 86_400 + Int64(time.secondOfDay))
        // The UTC offsets on both sides of a possible clock change. A day is more than any offset and any clock change.
        let offsets = [-86_400, 86_400].map { TimeInterval(secondsFromGMT(for: Date(timeIntervalSince1970: localSeconds + $0))) }
        let candidates = offsets
            .map { Date(timeIntervalSince1970: localSeconds - $0) }
            .filter { TimeInterval(secondsFromGMT(for: $0)) == localSeconds - $0.timeIntervalSince1970 }
        // With the offset from before the change, a time in the gap lands behind it, by as much as the gap is long.
        return candidates.min() ?? Date(timeIntervalSince1970: localSeconds - offsets[0])
    }

    /// The point in time at which a date begins, which isn't always midnight.
    package func start(of day: LocalDate) -> Date {
        date(of: day, at: .midnight)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalTime {
    package static let midnight: LocalTime = "00:00"
}
