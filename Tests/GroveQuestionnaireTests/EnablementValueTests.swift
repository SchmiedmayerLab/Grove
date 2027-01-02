//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
import Testing


struct EnablementValueTests {
    private static let utc = TimeZone(secondsFromGMT: 0)

    /// The components of an answer name the same value as the text its export writes.
    @Test(arguments: [
        (DateComponents(year: 2026), .date, "2026"),
        (DateComponents(year: 2024, month: 2, day: 29), .date, "2024-02-29"),
        (DateComponents(year: 2026, month: 12), .dateTime, "2026-12"),
        (DateComponents(timeZone: utc, year: 2026, month: 12, day: 3, hour: 9, minute: 5, second: 7), .dateTime, "2026-12-03T09:05:07Z"),
        (
            DateComponents(
                timeZone: TimeZone(secondsFromGMT: -28_800), year: 2026, month: 12, day: 3, hour: 23, minute: 5, second: 7, nanosecond: 250_000_000
            ), .dateTime, "2026-12-03T23:05:07.25-08:00"
        ),
        (DateComponents(timeZone: utc, year: 2016, month: 12, day: 31, hour: 23, minute: 59, second: 60), .dateTime, "2016-12-31T23:59:60Z"),
        (DateComponents(hour: 7, minute: 30, second: 0, nanosecond: 500_000_000), .time, "07:30:00.5"),
        // Beyond the seconds a 32-bit `Int` holds, on either side of 1970.
        (DateComponents(timeZone: utc, year: 2040, month: 1, day: 1, hour: 0, minute: 0, second: 0), .dateTime, "2040-01-01T00:00:00Z"),
        (DateComponents(timeZone: utc, year: 1900, month: 1, day: 1, hour: 0, minute: 0, second: 0), .dateTime, "1900-01-01T00:00:00Z")
    ] as [(DateComponents, EnablementTemporal.Kind, String)]) // swiftlint:disable:this large_tuple
    func componentsNameTheValueOfTheirText(components: DateComponents, kind: EnablementTemporal.Kind, text: String) throws {
        let expected = switch kind {
        case .date: EnablementTemporal.date(text)
        case .dateTime: EnablementTemporal.dateTime(text)
        case .time: EnablementTemporal.time(text)
        }
        #expect(EnablementTemporal(components, fraction: components.fractionDigits, kind: kind) == (try #require(expected)))
    }

    /// Components outside a day or beyond the years FHIR writes are no value, instead of a number that overflows.
    @Test(arguments: [
        (DateComponents(hour: Int.max / 2, minute: 0, second: 0), .time),
        (DateComponents(hour: 7, minute: 60, second: 0), .time),
        (DateComponents(hour: 7, minute: 0, second: 61), .time),
        (DateComponents(timeZone: utc, year: Int.max / 2, month: 1, day: 1, hour: 0, minute: 0, second: 0), .dateTime),
        (DateComponents(timeZone: utc, year: 2026, month: 1, day: 1, hour: -1, minute: 0, second: 0), .dateTime)
    ] as [(DateComponents, EnablementTemporal.Kind)])
    func componentsOutsideTheirRangeAreNoValue(components: DateComponents, kind: EnablementTemporal.Kind) {
        #expect(EnablementTemporal(components, fraction: "", kind: kind) == nil)
    }

    /// A leap second has no fraction in FHIR.
    @Test
    func aLeapSecondWithAFractionIsNoValue() {
        #expect(EnablementTemporal(DateComponents(hour: 23, minute: 59, second: 60), fraction: "5", kind: .time) == nil)
        #expect(EnablementTemporal(DateComponents(hour: 23, minute: 59, second: 60), fraction: "", kind: .time) != nil)
    }

    @Test
    func aDayTheCalendarDoesNotHaveIsNoValue() {
        #expect(EnablementTemporal(DateComponents(year: 2026, month: 2, day: 29), fraction: "", kind: .date) == nil)
    }

    @Test
    func outcomesCombineInThreeValuedLogic() {
        #expect(EnablementOutcome.any([.notMet, .unknown, .met]) == .met)
        #expect(EnablementOutcome.any([.notMet, .unknown]) == .unknown)
        #expect(EnablementOutcome.any([]) == .notMet)
        #expect(EnablementOutcome.all([.met, .unknown, .notMet]) == .notMet)
        #expect(EnablementOutcome.all([.met, .unknown]) == .unknown)
        #expect(EnablementOutcome.all([]) == .met)
    }
}
