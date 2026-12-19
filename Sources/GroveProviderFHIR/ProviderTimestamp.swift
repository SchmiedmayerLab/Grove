//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import ModelsR4


/// An exact source timestamp that keeps its RFC 3339 spelling and up to nanosecond precision.
///
/// Converted outputs state the original spelling, so they keep the source's UTC offset and fractional digits. Ordering
/// and equality compare the absolute instants without a floating-point conversion, so two spellings of one instant,
/// such as with different UTC offsets, are equal.
public struct ProviderTimestamp: Sendable, Hashable, Comparable {
    /// Why a timestamp is invalid.
    public enum ValidationError: Error, Sendable, Equatable {
        /// The value is not an RFC 3339 date-time with a seconds field, an optional fraction of up to nine digits and a
        /// UTC offset, or it names a date that doesn't exist.
        case invalidTimestamp
    }

    /// The timestamp exactly as the source spells it.
    public let originalValue: String
    let secondsSinceEpoch: Int64
    let nanoseconds: Int64

    /// Parses a source timestamp.
    public init(_ originalValue: String) throws(ValidationError) {
        let pattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-9]{2})$"#
        guard (20...35).contains(originalValue.utf8.count),
              originalValue.utf8.allSatisfy({ $0 < 128 }),
              originalValue.range(of: pattern, options: .regularExpression) == originalValue.startIndex..<originalValue.endIndex,
              !originalValue.hasSuffix("-00:00"),
              let instant = try? Instant(originalValue),
              (1...9999).contains(instant.date.year), instant.time.second < 60 else {
            throw .invalidTimestamp
        }
        let year = Int64(instant.date.year)
        let month = Int64(instant.date.month)
        let day = Int64(instant.date.day)
        let days = ExchangeInstant.days(fromYear: year, month: month, day: day)
        let civil = ExchangeInstant.civilDate(fromDays: days)
        guard civil.year == year, civil.month == month, civil.day == day else {
            throw .invalidTimestamp
        }
        let bytes = Array(originalValue.utf8)
        let seconds = Int64(bytes[17] - 48) * 10 + Int64(bytes[18] - 48)
        let fraction = bytes.dropFirst(19).drop(while: { $0 == 46 }).prefix(while: { (48...57).contains($0) })
        let nanoseconds = fraction.reduce(Int64.zero) { $0 * 10 + Int64($1 - 48) }
            * (0..<(9 - fraction.count)).reduce(Int64(1)) { value, _ in value * 10 }
        self.originalValue = originalValue
        self.secondsSinceEpoch = days * 86_400 + Int64(instant.time.hour) * 3_600
            + Int64(instant.time.minute) * 60 + seconds - Int64(instant.timeZone.secondsFromGMT())
        self.nanoseconds = nanoseconds
    }

    /// A Date supplied by a provider, represented at its source time zone with its full stored precision.
    ///
    /// Find the shortest whole or fractional second that round-trips the Date's binary64 reference seconds.
    /// Parse each complete signed decimal candidate once to avoid rounding the fraction and sum separately.
    /// FHIRModels supports at most nine fractional digits and whole-minute offsets.
    static func dateTime(_ date: Date, offsetIn timeZone: TimeZone) throws -> DateTime {
        let seconds = date.timeIntervalSinceReferenceDate
        guard let integral = Int64(exactly: seconds.rounded(.towardZero)) else {
            throw ValidationError.invalidTimestamp
        }
        let offset = timeZone.secondsFromGMT(for: date)
        guard offset.isMultiple(of: 60), let fixedOffset = TimeZone(secondsFromGMT: offset) else {
            throw ValidationError.invalidTimestamp
        }
        let fraction = abs(seconds - Double(integral))
        let signedIntegral = (seconds < 0 ? "-" : "") + String(integral.magnitude)
        var scale: Int64 = 1
        for width in 0...9 {
            let units = Int64((fraction * Double(scale)).rounded(.toNearestOrEven))
            if units < scale {
                let candidate = width == 0 ? signedIntegral : signedIntegral + "." + ExchangeInstant.padded(units, width: width)
                if Double(candidate) == seconds {
                    let wholeSecond = Date(timeIntervalSinceReferenceDate: seconds.rounded(.down))
                    let whole = try ExchangeInstant.fhirDateTime(wholeSecond, offsetIn: fixedOffset)
                    guard units != 0 else {
                        return whole
                    }
                    let digits = ExchangeInstant.padded(seconds < 0 ? scale - units : units, width: width)
                    let text = whole.description
                    return try DateTime(String(text.prefix(19)) + "." + digits + String(text.dropFirst(19)))
                }
            }
            scale *= 10
        }
        throw ValidationError.invalidTimestamp
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.secondsSinceEpoch == rhs.secondsSinceEpoch && lhs.nanoseconds == rhs.nanoseconds
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.secondsSinceEpoch, lhs.nanoseconds) < (rhs.secondsSinceEpoch, rhs.nanoseconds)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(secondsSinceEpoch)
        hasher.combine(nanoseconds)
    }
}
