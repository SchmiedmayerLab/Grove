//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct WrittenFHIRInstantTests {
    private let prefix = String(repeating: "0", count: 110)

    private func instant(_ text: String) throws -> WrittenFHIRInstant {
        let value: WrittenFHIRInstant?
        if case .exact(let instant) = WrittenFHIRInstant.parse(text) {
            value = instant
        } else {
            value = nil
        }
        return try #require(value, "An exact written instant was expected: \(text)")
    }

    @Test
    func fractionalOrderingAndOffsetEquality() throws {
        let first = try instant("2026-01-01T08:00:00.\(prefix)1Z")
        let second = try instant("2026-01-01T09:00:00.\(prefix)2+01:00")
        let equivalent = try instant("2026-01-01T00:00:00.\(prefix)1000-08:00")
        #expect(first < second)
        #expect(second > first)
        #expect(first == equivalent)
        #expect(first.offsetMinutes == 0)
        #expect(equivalent.offsetMinutes == -480)
    }

    @Test
    func yearBoundariesAndNegativeEpochFloor() throws {
        let lower = try instant("0001-01-01T00:00:00.\(prefix)2+14:00")
        let earlier = try instant("0001-01-01T00:00:00.\(prefix)1+14:00")
        let upper = try instant("9999-12-31T23:59:59.\(prefix)2-14:00")
        let upperEarlier = try instant("9999-12-31T23:59:59.\(prefix)1-14:00")
        #expect(earlier < lower)
        #expect(upperEarlier < upper)
        #expect(lower.utcSecond < ExchangeInstant.statableMilliseconds.lowerBound / 1000)
        #expect(upper.utcSecond > ExchangeInstant.statableMilliseconds.upperBound / 1000)
        #expect(try instant("1969-12-31T23:59:59.\(String(repeating: "9", count: 110))Z").utcSecond == -1)
    }

    @Test(arguments: [
        "2026-01-01T24:00:00Z", "2026-01-01T24:00:00.1+01:00", "2026-01-01T25:00:00Z",
        "2026-01-01T00:00:00+14:01", "2026-01-01T00:00:00-15:00", "2026-01-01T00:00:00+00:60",
        "2016-12-31T23:59:60Z", "2016-12-31T23:59:60.000Z", "2026-01-01T00:00:00",
        "2026-01-01T00:00:00Z\n", "2026-01-01T00:00:00.Z", "2026-01-01T\u{0301}00:00:00Z"
    ])
    func unsupportedCompleteBoundsFailClosed(text: String) {
        guard case .unavailable = WrittenFHIRInstant.parse(text) else {
            Issue.record("Invalid or unsupported full timestamp parsed as exact")
            return
        }
        let period = WrittenFHIRPeriod(.object(["start": .string("2016-12-31T23:59:59Z"), "end": .string(text)]))
        #expect(period.diagnostics(strict: false, location: "Period").map(\.code) == ["profile.period-precision"])
        #expect(period.diagnostics(strict: true, location: "Period").map(\.code) == ["profile.period-precision"])
    }

    @Test(arguments: ["0000-01-01T00:00:00Z", "2026-02-29T00:00:00Z", "2026-04-31T00:00:00Z"])
    func invalidGregorianDate(text: String) {
        guard case .invalidDate = WrittenFHIRInstant.parse(text) else {
            Issue.record("Expected an invalid Gregorian date")
            return
        }
    }

    @Test
    func primitiveCompanionAndPartialBoundsDoNotAssertOrder() {
        let companion: LosslessJSONValue = .object([
            "_start": .object(["id": .string("unknown")]), "end": .string("2026-01-01T00:00:00Z")
        ])
        let partial: LosslessJSONValue = .object(["start": .string("2026-01"), "end": .string("2026-01-01T00:00:00Z")])
        for value in [companion, partial] {
            let period = WrittenFHIRPeriod(value)
            #expect(period.diagnostics(strict: false, location: "Period").isEmpty)
            #expect(period.diagnostics(strict: true, location: "Period").isEmpty)
        }
    }

    @Test
    func timezonePrimitiveCompanionWithoutValueDefers() {
        let json = WearableProfileValidatorTests.withings.replacingOccurrences(
            of: #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#,
            with: """
                "effectivePeriod": {
                    "_start": {"extension":[{"url":"http://hl7.org/fhir/StructureDefinition/timezone","valueCode":"Etc/UTC"}]},
                    "end": "2026-08-19T17:30:00Z"
                }
                """
        )
        let result = WearableProfileValidator.validate(observationJSON: Data(json.utf8))
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == "profile.timezone-offset" })
        #expect(!result.diagnostics.contains { $0.code == "per-1" || $0.code == "profile.period-precision" })
    }

    @Test
    func scalarPathsUseAllWrittenFractionDigits() {
        let first = "2026-08-19T10:30:00.\(prefix)1-07:00"
        let second = "2026-08-19T17:30:00.\(prefix)2Z"
        let equal = "2026-08-19T17:30:00.\(prefix)100Z"
        func heartRate(_ start: String, _ end: String) -> ProfileValidationResult {
            let json = WearableProfileValidatorTests.withings.replacingOccurrences(
                of: #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#,
                with: "\"effectivePeriod\":{\"start\":\"\(start)\",\"end\":\"\(end)\"}"
            )
            return WearableProfileValidator.validate(observationJSON: Data(json.utf8))
        }
        func steps(_ start: String, _ end: String) -> ProfileValidationResult {
            let json = ScalarObservationProfileValidationTests.Sample.steps.observation(adapter: .withings)
                .replacingOccurrences(of: "2026-08-19T10:30:00.251-07:00", with: start)
                .replacingOccurrences(of: "2026-08-19T10:30:01.251-07:00", with: end)
            return WearableProfileValidator.validate(observationJSON: Data(json.utf8))
        }
        // Short fractions exercise the typed model path as well as the written chronology.
        let shortFirst = "2026-08-19T10:30:00.0001-07:00"
        let shortSecond = "2026-08-19T17:30:00.0002Z"
        let shortEqual = "2026-08-19T17:30:00.000100Z"
        for result in [heartRate(shortFirst, shortSecond), heartRate(shortFirst, shortEqual), steps(shortFirst, shortSecond)] {
            #expect(result.outcome == .valid, "\(result.diagnostics)")
        }
        // The pinned FMCore scanner cannot decode a 111-digit fraction. Written chronology
        // remains decidable, but the unavailable typed model requires official validation.
        for result in [heartRate(first, second), heartRate(first, equal), steps(first, second)] {
            #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
            #expect(result.diagnostics.contains { $0.code == "profile.model-decode" })
            #expect(!result.diagnostics.contains {
                $0.code == "per-1" || $0.code == "profile.period-precision" || $0.code == "grove-step-count-period-1"
            })
        }
        #expect(heartRate(second, first).diagnostics.contains { $0.code == "per-1" })
        #expect(steps(second, first).diagnostics.contains { $0.code == "per-1" })
        #expect(steps(first, equal).diagnostics.contains { $0.code == "grove-step-count-period-1" })
        #expect(heartRate(first, "2026-08-19T24:00:00Z").diagnostics.contains { $0.code == "profile.period-precision" })
        #expect(heartRate(first, "2026-08-19T17:30:00+14:01").diagnostics.contains { $0.code == "profile.period-precision" })
    }
}
