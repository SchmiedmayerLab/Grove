//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation

/// Full source timestamps ordered by UTC whole seconds and decimal fraction digits.
/// Partial dates and leap seconds require official validation.
struct ExactProvenanceTime: Comparable {
    private let seconds: Int64
    private let fraction: String
    let validDate: Bool

    init?(_ text: String) {
        let pattern = #"\A[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T"#
            + #"([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]+)?(Z|[+-](0[0-9]|1[0-3]):[0-5][0-9]|[+-]14:00)\z"#
        guard text.range(of: pattern, options: .regularExpression) != nil else {
            return nil
        }
        let parts = text.prefix(19).split(whereSeparator: { "-T:".contains($0) }).compactMap { Int64($0) }
        guard parts.count == 6 else {
            return nil
        }
        let days = ExchangeInstant.days(fromYear: parts[0], month: parts[1], day: parts[2])
        let civil = ExchangeInstant.civilDate(fromDays: days)
        validDate = parts[0] > 0 && civil.year == parts[0] && civil.month == parts[1] && civil.day == parts[2]
        let tail = text.dropFirst(19)
        let digits = tail.hasPrefix(".") ? tail.dropFirst().prefix(while: { $0 >= "0" && $0 <= "9" }) : ""
        fraction = String(digits.dropLast(digits.reversed().prefix(while: { $0 == "0" }).count))
        let zone = tail.dropFirst(digits.isEmpty ? 0 : digits.count + 1)
        var offset: Int64 = 0
        if zone != "Z" {
            let fields = zone.dropFirst().split(separator: ":").compactMap { Int64($0) }
            guard fields.count == 2 else {
                return nil
            }
            offset = (fields[0] * 60 + fields[1]) * (zone.hasPrefix("-") ? -1 : 1)
        }
        seconds = days * 86_400 + parts[3] * 3600 + parts[4] * 60 + parts[5] - offset * 60
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.seconds != rhs.seconds {
            return lhs.seconds < rhs.seconds
        }
        return lhs.fraction < rhs.fraction
    }
}
