//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


/// A FHIR `date`, `dateTime` or `time` value with the precision its text states.
package struct EnablementTemporal: Equatable, Sendable {
    /// The FHIR type of a date or time.
    package enum Kind: Sendable {
        case date
        case dateTime
        case time
    }

    /// Year, month and day, as far as the value states them. Empty for a time.
    package let date: [Int]
    /// Seconds since 1970-01-01T00:00:00Z for a date-time with a time, or seconds since midnight for a time. 64 bits, since
    /// `Int` has 32 on some watches.
    package let seconds: Int64?
    /// Digits after the decimal point as written, trailing zeros included: they state the precision.
    package let fraction: String
    /// Whether the value is second 60 of its minute, which precedes the next minute's first second.
    package var isLeapSecond = false

    /// `YYYY`, `YYYY-MM` or `YYYY-MM-DD`.
    package static func date(_ text: String) -> Self? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count),
              parts[0].count == 4,
              parts.dropFirst().allSatisfy({ $0.count == 2 }),
              let values = digits(parts),
              isValidDate(values) else {
            return nil
        }
        return Self(date: values, seconds: nil, fraction: "")
    }

    /// A partial date, or a full date with a time of day and a time zone.
    package static func dateTime(_ text: String) -> Self? {
        guard let separator = text.firstIndex(of: "T") else {
            return date(text)
        }
        guard let day = date(String(text[..<separator])), day.date.count == 3 else {
            return nil
        }
        let rest = text[text.index(after: separator)...]
        guard let zoneStart = rest.firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }),
              let clock = time(String(rest[..<zoneStart])),
              let clockSeconds = clock.seconds,
              let offset = offset(String(rest[zoneStart...])) else {
            return nil
        }
        let days = daysSinceEpoch(year: day.date[0], month: day.date[1], day: day.date[2])
        return Self(
            date: day.date,
            seconds: Int64(days) * 86_400 + clockSeconds - Int64(offset),
            fraction: clock.fraction,
            isLeapSecond: clock.isLeapSecond
        )
    }

    /// The order of two dateTimes for an inclusive bound: two with a time by the instant they name, and others by the date
    /// components both state, so `2026-12-03` meets a minimum of `2026-12-03T09:00:00Z`, and `2026-12` against `2026`
    /// has no order.
    package static func compareDateTimeBounds(_ left: String, _ right: String) -> ComparisonResult? {
        guard let leftValue = dateTime(left), let rightValue = dateTime(right) else {
            return nil
        }
        guard leftValue.seconds != nil, rightValue.seconds != nil else {
            return leftValue.compare(to: rightValue)
        }
        return leftValue.compareAsBound(to: rightValue)
    }

    /// `hh:mm:ss` with optional fractional seconds.
    package static func time(_ text: String) -> Self? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].count == 2, parts[1].count == 2,
              let clock = digits([parts[0], parts[1]]), clock[0] < 24, clock[1] < 60,
              let seconds = fractionalSeconds(parts[2]) else {
            return nil
        }
        return Self(
            date: [],
            seconds: Int64(clock[0] * 3_600 + clock[1] * 60 + seconds.whole),
            fraction: seconds.fraction,
            isLeapSecond: seconds.whole == 60
        )
    }

    private static func digits(_ parts: [String]) -> [Int]? { // swiftlint:disable:this discouraged_optional_collection
        let values = parts.compactMap { part in part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil }
        return values.count == parts.count ? values : nil
    }

    private static func fractionalSeconds(_ text: String) -> (whole: Int, fraction: String)? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), parts[0].count == 2,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let whole = Int(parts[0]), whole <= 60, whole != 60 || parts.count == 1 else {
            return nil
        }
        return (whole, parts.dropFirst().first ?? "")
    }

    fileprivate static func offset(_ text: String) -> Int? {
        if text == "Z" {
            return 0
        }
        let sign = text.first == "-" ? -1 : 1
        let parts = text.dropFirst().split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard text.first == "+" || text.first == "-", parts.count == 2, parts.allSatisfy({ $0.count == 2 }),
              let values = digits(parts), values[1] < 60, values[0] * 60 + values[1] <= 14 * 60 else {
            return nil
        }
        return sign * (values[0] * 3_600 + values[1] * 60)
    }

    private static func isValidDate(_ values: [Int]) -> Bool {
        guard values[0] >= 1 else {
            return false
        }
        guard values.count > 1 else {
            return true
        }
        guard (1...12).contains(values[1]) else {
            return false
        }
        guard values.count > 2 else {
            return true
        }
        let leap = values[0].isMultiple(of: 4) && (!values[0].isMultiple(of: 100) || values[0].isMultiple(of: 400))
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...lengths[values[1] - 1]).contains(values[2])
    }

    /// Days from 1970-01-01 in the proleptic Gregorian calendar.
    private static func daysSinceEpoch(year: Int, month: Int, day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The order of two times within the same second, given as the digits after the decimal point.
    ///
    /// A time covers the range its digits leave open: `.5` is any time from .5 up to .6, and a time without digits the
    /// whole second. Ranges that overlap without being the same have no order, so `12:00:00` is neither before
    /// `12:00:00.5` nor equal to `12:00:00.0`.
    ///
    /// The digits are read until the shorter fraction ends, so the work is that of the shorter one.
    private static func order(ofFraction left: String, _ right: String) -> ComparisonResult? {
        var (left, right) = (left.utf8.makeIterator(), right.utf8.makeIterator())
        while true {
            switch (left.next(), right.next()) {
            case (nil, nil):
                return .orderedSame
            case (nil, _), (_, nil):
                return nil
            case let (leftDigit?, rightDigit?) where leftDigit != rightDigit:
                return leftDigit < rightDigit ? .orderedAscending : .orderedDescending
            default:
                continue
            }
        }
    }

    /// The order for an inclusive bound, which takes a fraction of a second left out as zero, so that `11:30:00` lies
    /// within a maximum of `11:30:00.0`.
    package func compareAsBound(to other: Self) -> ComparisonResult? {
        guard seconds != nil, seconds == other.seconds, isLeapSecond == other.isLeapSecond else {
            return compare(to: other)
        }
        let length = max(fraction.count, other.fraction.count)
        return EnablementValue.order(
            fraction.padding(toLength: length, withPad: "0", startingAt: 0),
            other.fraction.padding(toLength: length, withPad: "0", startingAt: 0)
        )
    }

    /// The order of two values; values that agree down to the coarser precision of the two have no order.
    ///
    /// A date without a time compares with the day the other value states, so any time on that day equals it.
    package func compare(to other: Self) -> ComparisonResult? {
        if let seconds, let otherSeconds = other.seconds {
            guard seconds == otherSeconds else {
                return EnablementValue.order(seconds, otherSeconds)
            }
            guard isLeapSecond == other.isLeapSecond else {
                return isLeapSecond ? .orderedAscending : .orderedDescending
            }
            return Self.order(ofFraction: fraction, other.fraction)
        }
        for (left, right) in zip(date, other.date) where left != right {
            return EnablementValue.order(left, right)
        }
        return date.count == other.date.count ? .orderedSame : nil
    }
}


extension EnablementTemporal {
    /// The value `components` state, with the fraction of their second as `fraction` writes it; `nil` for a day the
    /// calendar does not have, a year FHIR cannot write, or a time of day outside a day.
    ///
    /// Components without a time zone are in the current one, as the exported answer is.
    package init?(_ components: DateComponents, fraction: String, kind: Kind) {
        let date = kind == .time ? [] : Array([components.year, components.month, components.day].prefix { $0 != nil }.compactMap(\.self))
        // A day without a month names no date.
        guard kind == .time || (!date.isEmpty && date[0] <= 9_999 && Self.isValidDate(date) && (components.month != nil || components.day == nil)),
              (0..<24).contains(components.hour ?? 0),
              (0..<60).contains(components.minute ?? 0),
              (0...60).contains(components.second ?? 0),
              components.admitsSecondFraction(fraction, as: kind) else {
            return nil
        }
        let isLeapSecond = components.second == 60
        guard kind == .time || (kind == .dateTime && components.hour != nil) else {
            self.init(date: date, seconds: nil, fraction: "")
            return
        }
        var seconds = Int64((components.hour ?? 0) * 3_600 + (components.minute ?? 0) * 60 + (components.second ?? 0))
        if kind == .dateTime {
            var minute = components
            (minute.second, minute.nanosecond) = (0, nil)
            guard let start = Calendar.dateAnswers(in: .current).date(from: minute) else {
                return nil
            }
            seconds = Int64(start.timeIntervalSince1970) + Int64(components.second ?? 0)
        }
        self.init(date: date, seconds: seconds, fraction: fraction, isLeapSecond: isLeapSecond)
    }
}


extension DateComponents {
    /// The digits after the decimal point of the second the nanosecond states, as the export writes them: none for a
    /// whole second. A nanosecond outside a second states no digits, so it gives `-`, which no value accepts.
    var fractionDigits: String {
        guard let nanosecond, nanosecond != 0 else {
            return ""
        }
        guard (1..<1_000_000_000).contains(nanosecond) else {
            return "-"
        }
        let digits = String(nanosecond)
        let padded = String(repeating: "0", count: max(0, 9 - digits.count)) + digits
        return String(padded.reversed().drop { $0 == "0" }.reversed())
    }

    /// Whether a value of `kind` with these components can have `fraction` as the digits after its second's decimal
    /// point: none, or ASCII digits of a second other than a leap second in a value with a time of day, that is a time
    /// with an hour, or a date and time with a full date and an hour. An absent second is the first of its minute.
    func admitsSecondFraction(_ fraction: String, as kind: EnablementTemporal.Kind) -> Bool {
        fraction.isEmpty
            || (hasTimeOfDay(as: kind) && second != 60 && fraction.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
    }

    /// The digits after the decimal point of the second of a value of `kind`: `secondFraction` as written, or else those of
    /// the nanosecond where the value has a time of day. Elsewhere the nanosecond is left out, as no second is written.
    package func fractionDigits(writtenAs secondFraction: String, as kind: EnablementTemporal.Kind) -> String {
        !secondFraction.isEmpty ? secondFraction : hasTimeOfDay(as: kind) ? fractionDigits : ""
    }

    private func hasTimeOfDay(as kind: EnablementTemporal.Kind) -> Bool {
        hour != nil && (kind == .time || (kind == .dateTime && year != nil && month != nil && day != nil))
    }

    /// These components with the nanosecond the digits `secondFraction` state, finer digits left out; unchanged when it
    /// is empty.
    func withNanosecond(of secondFraction: String) -> DateComponents {
        guard !secondFraction.isEmpty else {
            return self
        }
        var components = self
        let digits = secondFraction.prefix(9)
        components.nanosecond = Int(digits + String(repeating: "0", count: 9 - digits.count)).flatMap { $0 == 0 ? nil : $0 }
        return components
    }
}


extension Questionnaire.Condition.Temporal {
    /// The FHIR `date`, `time` or `dateTime` that `text` writes, read by the rules that read answers in FHIR JSON: ASCII
    /// digits of fixed width, a day the calendar has, an offset with a time of day, and no fraction on a leap second. The
    /// digits after the second's decimal point are kept as written, and the offset becomes the time zone. `nil` for text
    /// these rules refuse.
    package init?(fhir text: String, type: Questionnaire.Condition.TemporalType) {
        let isValid = switch type {
        case .date: EnablementTemporal.date(text) != nil
        case .time: EnablementTemporal.time(text) != nil
        case .dateTime: EnablementTemporal.dateTime(text) != nil
        }
        guard isValid else {
            return nil
        }
        var components = DateComponents()
        var clock = Substring(text)
        if type != .time {
            let date = text.prefix { $0 != "T" }
            let fields = date.split(separator: "-").map { Int($0) }
            (components.year, components.month, components.day) = (fields[0], fields.dropFirst().first ?? nil, fields.dropFirst(2).first ?? nil)
            clock = text.dropFirst(date.count + 1)
        }
        var fraction = ""
        if type == .time || !clock.isEmpty {
            let zone = clock.firstIndex { $0 == "Z" || $0 == "+" || $0 == "-" } ?? clock.endIndex
            let fields = clock[..<zone].split(separator: ":")
            let seconds = fields[2].split(separator: ".")
            (components.hour, components.minute, components.second) = (Int(fields[0]), Int(fields[1]), Int(seconds[0]))
            fraction = seconds.dropFirst().first.map(String.init) ?? ""
            if zone < clock.endIndex {
                components.timeZone = EnablementTemporal.offset(String(clock[zone...])).flatMap(TimeZone.init(secondsFromGMT:))
            }
        }
        self.init(type: type, components: components, secondFraction: fraction)
    }
}
