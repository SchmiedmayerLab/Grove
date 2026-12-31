//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import ModelsR4


/// The dates on which a version applies.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ActivePeriod: Hashable, Sendable {
    let firstDay: LocalDate
    /// The last day, or `nil` if there is no end.
    let lastDay: LocalDate?

    init(firstDay: LocalDate, lastDay: LocalDate?) {
        self.firstDay = firstDay
        self.lastDay = lastDay
    }

    /// Reads the period, or returns `nil` if it isn't complete or ends before it starts.
    init?(_ period: Period) {
        guard let start = period.start?.value, let firstDay = LocalDate(start) else {
            return nil
        }
        guard let end = period.end else {
            self.init(firstDay: firstDay, lastDay: nil)
            return
        }
        guard let end = end.value, let lastDay = LocalDate(end), lastDay >= firstDay else {
            return nil
        }
        self.init(firstDay: firstDay, lastDay: lastDay)
    }

    func contains(_ date: LocalDate) -> Bool {
        date >= firstDay && lastDay.map { date <= $0 } ?? true
    }

    /// The part of the period that lies in a range.
    func clamped(to range: ClosedRange<LocalDate>) -> ClosedRange<LocalDate>? {
        let lower = max(firstDay, range.lowerBound)
        let upper = min(lastDay ?? range.upperBound, range.upperBound)
        return lower <= upper ? lower...upper : nil
    }
}
