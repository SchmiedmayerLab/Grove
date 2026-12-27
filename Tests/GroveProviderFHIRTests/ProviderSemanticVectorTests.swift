//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveProviderFHIR
import ModelsR4
import Testing


/// One record for every shared Mobile measurement the provider converters emit, from the source values of the guide's
/// semantic vector for it.
///
/// `Scripts/validate-fhir-conformance.sh providers` hands the records to the guide's producer validator, which compares
/// each with its vector and fails when a measurement in the provider output has none here.
@Suite
struct ProviderSemanticVectorTests {
    /// A semantic vector: its identifier, the value its Observation states, and the record converted for it.
    private struct Vector {
        let id: String
        let value: String?
        let result: ProviderConversionResult
    }

    private static let night = (start: "2026-08-19T22:40:00-07:00", end: "2026-08-20T06:55:00-07:00")

    private static func context() throws -> ProviderConversionContext {
        try WithingsFHIRTests.context(timeZone: #require(TimeZone(identifier: "America/Los_Angeles")))
    }

    private static func decimal(_ text: String) throws -> Decimal {
        try #require(Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")))
    }

    private static func date(_ text: String) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")).parse(text)
    }

    private static func google(_ id: String, _ value: String?, _ source: GoogleHealthDataPoint.Value) throws -> Vector {
        Vector(id: id, value: value, result: try ProviderFHIRConverter.convert(GoogleHealthDataPoint(id: id, value: source), context: context()))
    }

    private static func withings(_ id: String, _ value: String?, at date: String, _ measures: [WithingsMeasureGroup.Measure]) throws -> Vector {
        let group = WithingsMeasureGroup(id: id, date: try Self.date(date), measures: measures)
        let results = try ProviderFHIRConverter.convert(group, context: context())
        try #require(results.count == 1)
        return Vector(id: id, value: value, result: results[0])
    }

    private static func withingsSleep(_ id: String, _ value: String, _ change: (inout WithingsSummary.Sleep) throws -> Void) throws -> Vector {
        var sleep = WithingsSummary.Sleep()
        try change(&sleep)
        let interval = DateInterval(start: try date(night.start), end: try date(night.end))
        let results = try ProviderFHIRConverter.convert(WithingsSummary.sleep(id: id, interval: interval, values: sleep), context: context())
        try #require(results.count == 1)
        return Vector(id: id, value: value, result: results[0])
    }

    private static func googleVectors() throws -> [Vector] {
        func at(_ text: String) throws -> ProviderTimestamp {
            try ProviderTimestamp(text)
        }
        func during(_ start: String, _ end: String) throws -> ProviderInterval {
            try ProviderInterval(start: at(start), end: at(end))
        }
        let day = try during("2026-08-20T00:00:00-07:00", "2026-08-21T00:00:00-07:00")
        let hour = try during("2026-08-20T08:00:00-07:00", "2026-08-20T09:00:00-07:00")
        let civilDay = try ProviderCivilDay(year: 2026, month: 8, day: 20, timeZone: context().sourceTimeZone)
        let running = try #require(ProviderWorkoutActivity(rawValue: "running"))
        var sleep = GoogleHealthDataPoint.SleepSummary()
        sleep.minutesAsleep = 450
        return [
            try google("active-energy", "312.5", .activeEnergy(kilocalories: decimal("312.5"), interval: day)),
            try google("basal-energy", "68.4", .basalEnergy(kilocalories: decimal("68.4"), interval: hour)),
            try google("blood-glucose-unspecified-specimen", "104", .bloodGlucose(milligramsPerDeciliter: 104, timestamp: at("2026-08-20T07:45:00.120-07:00"))),
            try google("body-fat-percentage", "23.5", .bodyFat(percentage: decimal("23.5"), timestamp: at("2026-08-21T07:12:04.000-07:00"))),
            try google("body-height", "171.2", .height(millimeters: 1_712, timestamp: at("2026-08-20T08:15:00-07:00"))),
            try google("body-temperature", "37.1", .coreBodyTemperature(celsius: decimal("37.1"), timestamp: at("2026-08-20T08:20:00-07:00"))),
            try google("body-weight", "68.4", .weight(grams: 68_400, timestamp: at("2026-08-20T08:25:00-07:00"))),
            try google("distance", "4820.5", .distance(millimeters: 4_820_500, interval: day)),
            try google("flights-climbed", "6", .floors(count: 6, interval: hour)),
            try google("heart-rate-variability-rmssd", "38", .heartRateVariability(
                timestamp: at("2026-08-20T06:58:12.500-07:00"), rmssdMilliseconds: 38, sdnnMilliseconds: nil
            )),
            try google("heart-rate-variability-sdnn", "54", .heartRateVariability(
                timestamp: at("2026-08-20T03:12:44.000-07:00"), rmssdMilliseconds: nil, sdnnMilliseconds: 54
            )),
            try google("oxygen-saturation-daily-average", "96.5", .dailyOxygenSaturation(averagePercentage: decimal("96.5"), day: civilDay)),
            try google("sleep-duration", "7.5", .sleep(interval: during("2026-08-19T23:00:00-07:00", "2026-08-20T06:30:00-07:00"), summary: sleep)),
            try google("step-count", "1042", .steps(count: 1_042, interval: day)),
            try google("vo2-max", "41.2", .vo2Max(value: decimal("41.2"), timestamp: at("2026-08-20T09:15:00-07:00"))),
            try google("workout", nil, .exercise(interval: during("2026-08-20T17:00:00-07:00", "2026-08-20T17:45:00-07:00"), activity: running))
        ]
    }

    private static func withingsVectors() throws -> [Vector] {
        [
            try withings("blood-pressure", nil, at: "2026-08-20T08:10:00-07:00", [
                .init(type: 10, value: 118, unit: 0), .init(type: 9, value: 76, unit: 0)
            ]),
            try withings("body-water-mass", "38.2", at: "2026-08-21T07:12:04.000-07:00", [.init(type: 77, value: 382, unit: -1)]),
            try withings("bone-mass", "3.1", at: "2026-08-21T07:12:04.000-07:00", [.init(type: 88, value: 31, unit: -1)]),
            try withings("heart-rate", "72", at: "2026-08-20T08:30:00.251-07:00", [.init(type: 11, value: 72, unit: 0)]),
            try withings("lean-body-mass", "55.3", at: "2026-08-21T07:12:04.000-07:00", [.init(type: 5, value: 553, unit: -1)]),
            try withings("oxygen-saturation", "98", at: "2026-08-20T08:35:00-07:00", [.init(type: 54, value: 98, unit: 0)]),
            try withings("skin-temperature", "34.9", at: "2026-08-21T03:41:12.000-07:00", [.init(type: 73, value: 349, unit: -1)]),
            try withingsSleep("deep-sleep-duration", "92") { $0.deepSleepDuration = 92 * 60 },
            try withingsSleep("light-sleep-duration", "214") { $0.lightSleepDuration = 214 * 60 },
            try withingsSleep("rem-sleep-duration", "104") { $0.remSleepDuration = 104 * 60 },
            try withingsSleep("sleep-awake-duration", "31") { $0.wakeupDuration = 31 * 60 },
            try withingsSleep("sleep-heart-rate", "52") { $0.averageHeartRate = 52 },
            try withingsSleep("respiratory-rate-average", "14.8") { $0.averageRespiratoryRate = try decimal("14.8") }
        ]
    }

    @Test("Every shared measurement reproduces the guide's semantic vector")
    func semanticVectors() throws {
        let vectors = try Self.googleVectors() + Self.withingsVectors()
        #expect(Set(vectors.map(\.id)).count == vectors.count)
        for vector in vectors {
            let record = try #require(vector.result.record, "\(vector.id)")
            let bundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: record.json)
            let observations = bundle.entry?.compactMap { $0.resource?.get() as? Observation } ?? []
            #expect(observations.count == 1, "\(vector.id)")
            let profile = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-\(vector.id)"
            #expect(observations.first?.meta?.profile?.contains { $0.value?.url.absoluteString == profile } == true, "\(vector.id)")
            if let value = vector.value {
                guard case .quantity(let quantity)? = observations.first?.value else {
                    Issue.record("\(vector.id) must state a Quantity")
                    continue
                }
                #expect(quantity.value?.value?.decimal == (try Self.decimal(value)), "\(vector.id)")
            }
            try ProviderFixtures.write(vector.result, vector: vector.id)
        }
    }
}
