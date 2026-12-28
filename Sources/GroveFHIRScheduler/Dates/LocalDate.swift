//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
import GroveFHIRContract


/// A calendar date, such as 4 January 2027, without a time and without a time zone.
///
/// The scheduler works with local dates, so that a task that is due on a date stays due on that date wherever the user is.
/// All calculations use the Gregorian calendar and are done by this type itself, so that every platform gets the same result.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct LocalDate: Hashable, Sendable {
    /// The first and the last date that a FHIR date can express.
    private static let supportedDays: ClosedRange<Int64> = -719_162...2_932_896

    /// The last date that a FHIR date can express.
    static let distantFuture: LocalDate = "9999-12-31"

    /// The number of days since 1 January 1970.
    let dayNumber: Int64

    /// The year.
    public var year: Int {
        Int(components.year)
    }

    /// The month, from 1 to 12.
    public var month: Int {
        Int(components.month)
    }

    /// The day of the month, from 1 to 31.
    public var day: Int {
        Int(components.day)
    }

    /// The day of the week.
    public var weekday: Locale.Weekday {
        Locale.Weekday.mondayFirst[daysSinceMonday]
    }

    /// The number of days since the last Monday, from 0 for a Monday to 6 for a Sunday.
    var daysSinceMonday: Int {
        // 1 January 1970 was a Thursday.
        Int(ExchangeInstant.floorDivide(dayNumber + 3, by: 7).remainder)
    }

    /// The Monday on or before this date, as a number of days since 1 January 1970.
    var mondayNumber: Int64 {
        dayNumber - Int64(daysSinceMonday)
    }

    /// The number of months since January of the year 0.
    var monthNumber: Int64 {
        let components = components
        return components.year * 12 + components.month - 1
    }

    private var components: ExchangeInstant.CivilDate {
        ExchangeInstant.civilDate(fromDays: dayNumber)
    }

    /// Creates a date.
    ///
    /// - Parameters:
    ///   - year: The year, from 1 to 9999.
    ///   - month: The month, from 1 to 12.
    ///   - day: The day of the month.
    /// - Returns: `nil` if there is no such date.
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...Self.numberOfDays(inMonth: month, of: year)).contains(day) else {
            return nil
        }
        self.dayNumber = ExchangeInstant.days(fromYear: Int64(year), month: Int64(month), day: Int64(day))
    }

    /// Creates the date that it is at a point in time.
    ///
    /// - Parameters:
    ///   - date: The point in time.
    ///   - timeZone: The time zone in which to look at the calendar.
    public init(_ date: Date, in timeZone: TimeZone = .current) {
        let localSeconds = date.timeIntervalSince1970 + TimeInterval(timeZone.secondsFromGMT(for: date))
        let days = (localSeconds / 86_400).rounded(.down)
        let supported = Self.supportedDays
        self.dayNumber = Int64(min(max(days, Double(supported.lowerBound)), Double(supported.upperBound)))
    }

    /// Creates a date from the number of days since 1 January 1970, or `nil` if it is outside of the years 1 to 9999.
    init?(dayNumber: Int64) {
        guard Self.supportedDays.contains(dayNumber) else {
            return nil
        }
        self.dayNumber = dayNumber
    }

    /// Creates a date in a month that is given as in ``monthNumber``.
    ///
    /// If the month has no such day, this is the last day of the month.
    init?(monthNumber: Int64, day: Int) {
        let (years, months) = ExchangeInstant.floorDivide(monthNumber, by: 12)
        let year = Int(clamping: years)
        let month = Int(months) + 1
        guard (1...9999).contains(year) else {
            return nil
        }
        self.init(year: year, month: month, day: min(day, Self.numberOfDays(inMonth: month, of: year)))
    }

    private static func numberOfDays(inMonth month: Int, of year: Int) -> Int {
        switch month {
        case 2:
            let isLeapYear = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
            return isLeapYear ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    /// The date that is a number of days after this one, or before it if the number is negative.
    ///
    /// The result stays within the years 1 to 9999.
    public func adding(days: Int) -> LocalDate {
        let supported = Self.supportedDays
        let (sum, overflow) = dayNumber.addingReportingOverflow(Int64(days))
        let clamped = overflow ? (days < 0 ? supported.lowerBound : supported.upperBound) : min(max(sum, supported.lowerBound), supported.upperBound)
        return LocalDate(dayNumber: clamped) ?? self
    }

    /// The date that is a number of months after this one, or before it if the number is negative.
    ///
    /// If that month is shorter, this is its last day. The result is `nil` if it is outside of the years 1 to 9999.
    package func adding(months: Int64) -> LocalDate? {
        let (sum, overflow) = monthNumber.addingReportingOverflow(months)
        return overflow ? nil : LocalDate(monthNumber: sum, day: day)
    }

    /// The date that is a number of days after this one like ``adding(days:)``, but `nil` if it is outside of the years 1 to 9999.
    package func adding(days: Int64) -> LocalDate? {
        let (sum, overflow) = dayNumber.addingReportingOverflow(days)
        return overflow ? nil : LocalDate(dayNumber: sum)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalDate: Comparable {
    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        lhs.dayNumber < rhs.dayNumber
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalDate: LosslessStringConvertible, ExpressibleByStringLiteral {
    /// The date in the form `2027-01-04`.
    public var description: String {
        let components = components
        return [
            ExchangeInstant.padded(components.year, width: 4),
            ExchangeInstant.padded(components.month, width: 2),
            ExchangeInstant.padded(components.day, width: 2)
        ].joined(separator: "-")
    }

    /// Creates a date from text in the form `2027-01-04`.
    public init?(_ description: String) {
        let parts = description.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(digits: parts[0], count: 4),
              let month = Int(digits: parts[1], count: 2),
              let day = Int(digits: parts[2], count: 2) else {
            return nil
        }
        self.init(year: year, month: month, day: day)
    }

    /// Creates a date from a literal in the form `"2027-01-04"`.
    ///
    /// Any other literal stops the app. To read text that isn't part of the code, pass a variable to ``init(_:)``, which returns `nil` for invalid text.
    public init(stringLiteral value: String) {
        guard let date = LocalDate(value) else {
            preconditionFailure("'\(value)' is not a date in the form 2027-01-04.")
        }
        self = date
    }
}


/// A date is encoded as text in the form `2027-01-04`.
@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalDate: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let date = LocalDate(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "'\(text)' is not a date in the form 2027-01-04.")
        }
        self = date
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Locale.Weekday {
    /// The days of the week in the order in which the scheduler counts them.
    static let mondayFirst: [Locale.Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]

    /// The number of days since Monday, from 0 to 6.
    var daysSinceMonday: Int {
        switch self {
        case .monday: 0
        case .tuesday: 1
        case .wednesday: 2
        case .thursday: 3
        case .friday: 4
        case .saturday: 5
        case .sunday: 6
        @unknown default: 0
        }
    }
}


extension Int {
    /// Creates a number from exactly `count` ASCII digits.
    init?(digits: some StringProtocol, count: Int) {
        guard digits.utf8.count == count, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
            return nil
        }
        self.init(String(digits))
    }
}
