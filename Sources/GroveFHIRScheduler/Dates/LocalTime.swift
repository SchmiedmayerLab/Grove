//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
import GroveFHIRContract


/// A time of day, such as 9:00, without a date and without a time zone.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct LocalTime: Hashable, Sendable {
    /// The number of seconds since midnight, as a clock shows it.
    let secondOfDay: Int

    /// The hour, from 0 to 23.
    public var hour: Int {
        secondOfDay / 3600
    }

    /// The minute, from 0 to 59.
    public var minute: Int {
        secondOfDay / 60 % 60
    }

    /// The second, from 0 to 59.
    public var second: Int {
        secondOfDay % 60
    }

    /// Creates a time.
    ///
    /// - Parameters:
    ///   - hour: The hour, from 0 to 23.
    ///   - minute: The minute, from 0 to 59.
    ///   - second: The second, from 0 to 59.
    /// - Returns: `nil` if there is no such time.
    public init?(hour: Int, minute: Int = 0, second: Int = 0) {
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else {
            return nil
        }
        self.secondOfDay = hour * 3600 + minute * 60 + second
    }

    /// Creates the time that clocks show at a point in time.
    ///
    /// - Parameters:
    ///   - date: The point in time.
    ///   - timeZone: The time zone in which to look at a clock.
    package init(_ date: Date, in timeZone: TimeZone) {
        let localSeconds = Int64(date.timeIntervalSince1970.rounded(.down)) + Int64(timeZone.secondsFromGMT(for: date))
        self.secondOfDay = Int(ExchangeInstant.floorDivide(localSeconds, by: 86_400).remainder)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalTime: Comparable {
    public static func < (lhs: LocalTime, rhs: LocalTime) -> Bool {
        lhs.secondOfDay < rhs.secondOfDay
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalTime: LosslessStringConvertible, ExpressibleByStringLiteral {
    /// The time in the form `09:00:00`.
    public var description: String {
        [hour, minute, second].map { ExchangeInstant.padded(Int64($0), width: 2) }.joined(separator: ":")
    }

    /// Creates a time from text in the form `09:00:00` or `09:00`.
    public init?(_ description: String) {
        let parts = description.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let hour = Int(digits: parts[0], count: 2),
              let minute = Int(digits: parts[1], count: 2),
              let second = parts.count == 3 ? Int(digits: parts[2], count: 2) : 0 else {
            return nil
        }
        self.init(hour: hour, minute: minute, second: second)
    }

    /// Creates a time from a literal in the form `"9:00"`, `"09:00"` or `"09:00:00"`.
    ///
    /// Any other literal stops the app. To read text that isn't part of the code, pass a variable to ``init(_:)``, which returns `nil` for invalid text.
    public init(stringLiteral value: String) {
        guard let time = LocalTime(value) ?? LocalTime("0" + value) else {
            preconditionFailure("'\(value)' is not a time in the form 09:00.")
        }
        self = time
    }
}
