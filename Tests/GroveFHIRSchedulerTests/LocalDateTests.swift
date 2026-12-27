//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import Testing


@Suite
struct LocalDateTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func agreesWithFoundation() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // The first years are left out, because Foundation uses the Julian calendar for them.
        let first: LocalDate = "1600-01-01"
        let last = LocalDate.distantFuture
        for dayNumber in stride(from: first.dayNumber, through: last.dayNumber, by: 13) {
            let date = try #require(LocalDate(dayNumber: dayNumber))
            let components = calendar.dateComponents([.year, .month, .day, .weekday], from: Date(timeIntervalSince1970: TimeInterval(dayNumber * 86_400)))
            try #require(date.year == components.year && date.month == components.month && date.day == components.day)
            try #require((date.daysSinceMonday + 1) % 7 + 1 == components.weekday)
            try #require(LocalDate(year: date.year, month: date.month, day: date.day) == date)
            try #require(date.weekday == [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday][(components.weekday ?? 1) - 1])
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func text() {
        #expect(LocalDate("2027-01-04").description == "2027-01-04")
        #expect(LocalDate("0001-01-01").description == "0001-01-01")
        #expect(LocalDate("2028-02-29").day == 29)
        for invalid in ["2027-02-29", "2027-13-01", "2027-1-4", "27-01-04", "2027-01-04T00:00:00Z", "0000-01-01", "+027-01-04", "2027-01", ""] {
            #expect(LocalDate(invalid) == nil, "\(invalid)")
        }
        #expect(LocalTime("09:00").description == "09:00:00")
        #expect(LocalTime("9:00").description == "09:00:00")
        #expect(LocalTime("23:59:59").second == 59)
        for invalid in ["9:00", "24:00", "09:60", "09:00:60", "09:00:00.5", "09", ""] {
            #expect(LocalTime(invalid) == nil, "\(invalid)")
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func addingDays() {
        #expect(LocalDate("2027-02-28").adding(days: 1) == "2027-03-01")
        #expect(LocalDate("2027-01-01").adding(days: -1) == "2026-12-31")
        #expect(LocalDate.distantFuture.adding(days: 1) == .distantFuture)
        #expect(LocalDate("0001-01-01").adding(days: .min) == "0001-01-01")
        #expect(LocalDate("2027-01-01").adding(days: .max) == .distantFuture)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func dateInTimeZone() throws {
        let date = try Date("2027-01-04T23:30:00Z", strategy: .iso8601)
        #expect(LocalDate(date, in: .gmt) == "2027-01-04")
        #expect(LocalDate(date, in: try #require(TimeZone(identifier: "Europe/Berlin"))) == "2027-01-05")
        #expect(LocalDate(date, in: try #require(TimeZone(identifier: "America/Los_Angeles"))) == "2027-01-04")
        #expect(LocalDate(Date(timeIntervalSince1970: -0.5), in: .gmt) == "1969-12-31")
    }

    /// See "From local time to a point in time" in `docs/fhir-scheduler/occurrences.md`.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        ("Europe/Berlin", "2027-01-04", "09:00", "2027-01-04T08:00:00Z"),
        ("Europe/Berlin", "2027-07-05", "09:00", "2027-07-05T07:00:00Z"),
        // The clocks go forward from 2:00 to 3:00, so 2:30 becomes 3:30.
        ("Europe/Berlin", "2027-03-28", "02:30", "2027-03-28T01:30:00Z"),
        ("Europe/Berlin", "2027-03-28", "01:59:59", "2027-03-28T00:59:59Z"),
        ("Europe/Berlin", "2027-03-28", "03:00", "2027-03-28T01:00:00Z"),
        // The clocks go back from 3:00 to 2:00, so 2:30 exists twice.
        ("Europe/Berlin", "2027-10-31", "02:30", "2027-10-31T00:30:00Z"),
        ("Europe/Berlin", "2027-10-31", "03:00", "2027-10-31T02:00:00Z"),
        ("America/New_York", "2027-03-14", "02:15", "2027-03-14T07:15:00Z"),
        ("America/New_York", "2027-11-07", "01:15", "2027-11-07T05:15:00Z"),
        // The clocks go forward by 30 minutes.
        ("Australia/Lord_Howe", "2027-10-03", "02:10", "2027-10-02T15:40:00Z"),
        // The clocks go forward at midnight, so the day begins at 1:00.
        ("Africa/Cairo", "2027-04-30", "00:00", "2027-04-29T22:00:00Z"),
        // Samoa left out this day completely.
        ("Pacific/Apia", "2011-12-30", "09:00", "2011-12-30T19:00:00Z"),
        ("Pacific/Kiritimati", "2027-01-04", "00:00", "2027-01-03T10:00:00Z")
    ])
    func localTimeToPointInTime(timeZone: String, date: String, time: String, expected: String) throws {
        let timeZone = try #require(TimeZone(identifier: timeZone))
        let date = try #require(LocalDate(date))
        let time = try #require(LocalTime(time))
        #expect(timeZone.date(of: date, at: time) == (try Date(expected, strategy: .iso8601)))
    }

    /// Every existing local time is found again, in every time zone.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func roundTripInAllTimeZones() throws {
        let start = try Date("2027-01-01T00:07:00Z", strategy: .iso8601)
        for timeZone in TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:)) {
            for hours in stride(from: 0, to: 366 * 24, by: 7) {
                let date = start.addingTimeInterval(TimeInterval(hours * 3600))
                let localSeconds = Int(date.timeIntervalSince1970) + timeZone.secondsFromGMT(for: date)
                let time = try #require(LocalTime(hour: localSeconds / 3600 % 24, minute: localSeconds / 60 % 60, second: localSeconds % 60))
                let found = timeZone.date(of: LocalDate(date, in: timeZone), at: time)
                // A local time that exists twice is the first one.
                let isRepeated = found < date && timeZone.secondsFromGMT(for: found) > timeZone.secondsFromGMT(for: date)
                try #require(found == date || isRepeated, "\(timeZone.identifier) \(date)")
            }
        }
    }
}
