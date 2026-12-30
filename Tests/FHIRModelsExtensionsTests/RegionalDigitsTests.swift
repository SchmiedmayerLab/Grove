//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import FHIRModelsExtensions
import Foundation
import ModelsR4
import Testing


/// FHIRModels writes the seconds of a time in the digits of the device's region, unless the time was read from text.
///
/// A running process can't change its region, so these tests check in every region that a time carries that text.
@Suite
struct RegionalDigitsTests {
    /// 2027-01-15T08:00:05.25Z.
    private static let date = Date(timeIntervalSince1970: 1_800_000_005.25)
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")! // swiftlint:disable:this force_unwrapping

    @Test(arguments: [
        ("0", "00"),
        ("5", "05"),
        ("5.5", "05.5"),
        ("9.999999999999999", "09.999999999999999"),
        ("9.9999999999999999", "10"),
        ("12.000000001", "12.000000001"),
        ("0.0000000000000025", "00.000000000000002"),
        ("60", "60")
    ])
    func secondsAreSpelledAsFHIRModelsSpellsThem(_ value: String, _ seconds: String) throws {
        let second = try #require(Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")))
        let time = FHIRTime(hour: 8, minute: 0, second: second).withASCIISeconds()
        #expect(time.originalSecondsString == seconds)
        #expect(time.description == "08:00:\(seconds)")
    }

    @Test
    func effectiveDateTimeCarriesItsSecondsAsText() throws {
        var observation = Observation(code: CodeableConcept(), status: FHIRPrimitive(.final))
        try observation.setEffective(startDate: Self.date, endDate: Self.date, timeZone: Self.tokyo)
        guard case .dateTime(let effective)? = observation.effective else {
            Issue.record("Expected a dateTime, got \(String(describing: observation.effective))")
            return
        }
        #expect(effective.value?.time?.originalSecondsString == "05.25")
        #expect(effective.value?.description == "2027-01-15T17:00:05.25+09:00")
    }

    @Test
    func effectivePeriodCarriesItsSecondsAsText() throws {
        var observation = Observation(code: CodeableConcept(), status: FHIRPrimitive(.final))
        try observation.setEffective(startDate: Self.date, endDate: Self.date.addingTimeInterval(1.75), timeZone: Self.tokyo)
        guard case .period(let effective)? = observation.effective else {
            Issue.record("Expected a Period, got \(String(describing: observation.effective))")
            return
        }
        #expect(effective.start?.value?.time?.originalSecondsString == "05.25")
        #expect(effective.end?.value?.time?.originalSecondsString == "07")
        #expect(effective.start?.value?.description == "2027-01-15T17:00:05.25+09:00")
        #expect(effective.end?.value?.description == "2027-01-15T17:00:07+09:00")
    }

    @Test
    func issuedCarriesItsSecondsAsText() throws {
        var observation = Observation(code: CodeableConcept(), status: FHIRPrimitive(.final))
        try observation.setIssued(on: Self.date)
        let issued = try #require(observation.issued?.value)
        #expect(issued.time.originalSecondsString == "05.25")
        #expect(try Instant(issued.description).asNSDate() == Self.date)
    }
}
