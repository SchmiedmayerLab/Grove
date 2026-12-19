//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// An exact offset-bearing FHIR timestamp from the original JSON. UTC seconds can extend beyond the local calendar's range.
struct WrittenFHIRInstant: Comparable {
    enum ParseResult {
        case exact(WrittenFHIRInstant)
        case invalidDate
        case unavailable
    }

    let utcSecond: Int64
    let offsetMinutes: Int
    private let fraction: ArraySlice<UInt8>

    /// Recognizes the complete ASCII dateTime/instant grammar that supports exact chronology.
    /// Partial dates, leap seconds and unrecognized lexemes require other validation.
    static func parse(_ text: String?) -> ParseResult {
        guard let text else {
            return .unavailable
        }
        let bytes = Array(text.utf8)
        guard bytes.count >= 20, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58 else {
            return .unavailable
        }
        guard let year = number(bytes, 0, 4), let month = number(bytes, 5, 2), let day = number(bytes, 8, 2),
              (1...12).contains(month), (1...31).contains(day),
              let hour = number(bytes, 11, 2), hour <= 23, let minute = number(bytes, 14, 2), minute <= 59,
              let second = number(bytes, 17, 2), second <= 59 else {
            return .unavailable
        }
        guard let (fraction, offset) = suffix(bytes) else {
            return .unavailable
        }
        let days = ExchangeInstant.days(fromYear: year, month: month, day: day)
        let civil = ExchangeInstant.civilDate(fromDays: days)
        guard year > 0, civil.year == year, civil.month == month, civil.day == day else {
            return .invalidDate
        }
        let utc = days * 86_400 + (hour * 60 + minute - offset) * 60 + second
        return .exact(Self(utcSecond: utc, offsetMinutes: Int(offset), fraction: fraction))
    }

    private static func number(_ bytes: [UInt8], _ start: Int, _ length: Int) -> Int64? {
        var value: Int64 = 0
        for digit in bytes[start..<(start + length)] {
            guard (48...57).contains(digit) else {
                return nil
            }
            value = value * 10 + Int64(digit - 48)
        }
        return value
    }

    private static func suffix(_ bytes: [UInt8]) -> (fraction: ArraySlice<UInt8>, offset: Int64)? {
        var offsetStart = 19
        var fractionStart = offsetStart
        if bytes[offsetStart] == 46 {
            offsetStart += 1
            fractionStart = offsetStart
            while offsetStart < bytes.count, (48...57).contains(bytes[offsetStart]) {
                offsetStart += 1
            }
            guard offsetStart > fractionStart else {
                return nil
            }
        }
        let offset: Int64
        if offsetStart == bytes.count - 1, bytes[offsetStart] == 90 {
            offset = 0
        } else {
            guard bytes.count - offsetStart == 6, [43, 45].contains(bytes[offsetStart]), bytes[offsetStart + 3] == 58,
                  let hours = number(bytes, offsetStart + 1, 2), let minutes = number(bytes, offsetStart + 4, 2),
                  hours <= 14, minutes <= 59, hours != 14 || minutes == 0 else {
                return nil
            }
            let sign: Int64 = bytes[offsetStart] == 45 ? -1 : 1
            offset = sign * (hours * 60 + minutes)
        }
        var fractionEnd = offsetStart
        while fractionEnd > fractionStart, bytes[fractionEnd - 1] == 48 {
            fractionEnd -= 1
        }
        return (bytes[fractionStart..<fractionEnd], offset)
    }

    /// Chronological equality is independent of the written offset and trailing fractional zeros.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.utcSecond == rhs.utcSecond && lhs.fraction == rhs.fraction
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.utcSecond != rhs.utcSecond {
            return lhs.utcSecond < rhs.utcSecond
        }
        return lhs.fraction.lexicographicallyPrecedes(rhs.fraction)
    }
}
