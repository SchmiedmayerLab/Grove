//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import GroveFHIRContract
@testable import GroveProviderFHIR
import ModelsR4
import Testing


@Suite
struct WithingsFHIRTests {
    static let date = Date(timeIntervalSince1970: 1_800_000_000)

    static func context(account: String = "account-one", timeZone: TimeZone? = nil) throws -> ProviderConversionContext {
        let scope = try OpaqueIdentityScope(
            root: "https://grovealliance.org/fhir/testing/identifiers/providers",
            keyID: "provider-test",
            epoch: KeyEpoch(1),
            key: SymmetricKey(data: Data(repeating: 0x43, count: 32))
        )
        let producer = try ExchangeProducer(
            identityScope: scope,
            subject: .logical(BusinessIdentifier(system: "https://grovealliance.org/fhir/testing/identifiers/providers/participant", value: "one")),
            application: ApplicationDevice(name: "Provider worker", bundleIdentifier: "org.example.provider-worker", version: "1"),
            host: HostDevice(operatingSystemVersion: "1", productType: "server", name: "Worker", manufacturer: "Example")
        )
        return try ProviderConversionContext(
            producer: producer,
            scope: .account(BusinessIdentifier(system: "https://grovealliance.org/fhir/testing/identifiers/providers/account", value: account)),
            instant: date.addingTimeInterval(60),
            sourceTimeZone: #require(timeZone ?? TimeZone(secondsFromGMT: 0))
        )
    }

    @Test("Exact provider scaling preserves decimal values and refuses overflow")
    func exactScaling() throws {
        #expect(try WithingsMeasureGroup.Measure(type: 1, value: 72_501, unit: -3).scaled() == Decimal(string: "72.501"))
        #expect(try WithingsMeasureGroup.Measure(type: 4, value: 175, unit: -2).scaled(additionalExponent: 2) == 175)
        #expect(throws: ProviderConversionError.decimalOverflow) {
            try WithingsMeasureGroup.Measure(type: 1, value: 1, unit: Int.max).scaled()
        }
        #expect(throws: ProviderConversionError.decimalOverflow) {
            try WithingsMeasureGroup.Measure(type: 1, value: 1, unit: -1_000).scaled()
        }
    }

    @Test("Pressure and heart rate in one group have separate stable source records")
    func pressureAndHeartRate() throws {
        let group = WithingsMeasureGroup(
            id: "group-one",
            date: Self.date,
            measures: [
                .init(type: 10, value: 120, unit: 0),
                .init(type: 9, value: 80, unit: 0),
                .init(type: 11, value: 72, unit: 0)
            ]
        )
        let context = try Self.context()
        let results = try ProviderFHIRConverter.convert(group, context: context)
        #expect(results.map(\.sourceToken) == ["getmeas:9+10", "getmeas:11"])
        let records = results.compactMap(\.record)
        try #require(records.count == 2)
        #expect(records[0].sourceRecord != records[1].sourceRecord)
        let acquisitionIdentity = try context.sourceIdentity(provider: .withings, sourceType: "getmeas:9+10", nativeRecordID: group.id)
        #expect(acquisitionIdentity.identifier.identifier == records[0].sourceRecord)
        #expect(throws: ProviderConversionError.invalidSourceType) {
            try context.sourceIdentity(provider: .withings, sourceType: "unrecognized-source", nativeRecordID: group.id)
        }
        #expect(try ProviderFHIRConverter.convert(group, context: context).compactMap(\.record?.json) == records.map(\.json))
        let other = try ProviderFHIRConverter.convert(group, context: Self.context(account: "account-two"))
        #expect(other.compactMap(\.record?.sourceRecord) != records.map(\.sourceRecord))
        let bundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: records[0].json)
        let pressure = try #require(bundle.entry?.compactMap { $0.resource?.get() as? Observation }.first)
        #expect(pressure.component?.count == 2)
        #expect(pressure.issued == nil)
    }

    @Test("A named source zone travels with every effective time, and a fixed offset names none")
    func sourceZoneName() throws {
        func zoneNames(_ zone: TimeZone) throws -> [String?] {
            let context = try Self.context(timeZone: zone)
            let group = WithingsMeasureGroup(id: "one", date: Self.date, measures: [.init(type: 1, value: 70, unit: 0)])
            let running = try #require(ProviderWorkoutActivity(rawValue: "running"))
            let workout = WithingsSummary.workout(id: "two", interval: DateInterval(start: Self.date, duration: 60), activity: running)
            let results = try ProviderFHIRConverter.convert(group, context: context) + ProviderFHIRConverter.convert(workout, context: context)
            return try results.flatMap { result -> [String?] in
                let json = try #require(result.record?.json)
                let bundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: json)
                let observation = try #require(bundle.entry?.compactMap { $0.resource?.get() as? Observation }.first)
                let times: [FHIRPrimitive<DateTime>?] = switch observation.effective {
                case .dateTime(let time): [time]
                case .period(let period): [period.start, period.end]
                default: []
                }
                return times.map { time in
                    guard case .code(let name)? = time?.extension?.first(where: { $0.url == Canonicals.timezone })?.value else {
                        return nil
                    }
                    return name.value?.string
                }
            }
        }
        #expect(try zoneNames(#require(TimeZone(identifier: "Europe/Berlin"))) == ["Europe/Berlin", "Europe/Berlin", "Europe/Berlin"])
        #expect(try zoneNames(#require(TimeZone(secondsFromGMT: 3_600))) == [nil, nil, nil])
    }

    @Test("Withings heart rate and summary periods keep fractional source dates and their offset")
    func preservesFractionalSourceDates() throws {
        let zone = try #require(TimeZone(secondsFromGMT: -7 * 3_600))
        let context = try Self.context(timeZone: zone)
        let start = Self.date.addingTimeInterval(0.123456)
        let end = Self.date.addingTimeInterval(60.987654)
        let group = WithingsMeasureGroup(id: "fractional", date: start, measures: [
            .init(type: 11, value: 72, unit: 0)
        ])
        let result = try #require(try ProviderFHIRConverter.convert(group, context: context).first?.record)
        let bundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: result.json)
        let observation = try #require(bundle.entry?.compactMap { $0.resource?.get() as? Observation }.first)
        guard case .dateTime(let point) = observation.effective else {
            Issue.record("Withings heart rate must retain its source date-time")
            return
        }
        #expect(point.value?.description == "2027-01-15T01:00:00.123456-07:00")
        let correction = WithingsMeasureGroup(id: group.id, date: start.addingTimeInterval(0.000001), measures: group.measures)
        let corrected = try #require(try ProviderFHIRConverter.convert(correction, context: context).first?.record)
        #expect(result.sourceRecord == corrected.sourceRecord)
        #expect(result.version != corrected.version)
        var sleep = WithingsSummary.Sleep()
        sleep.averageHeartRate = 60
        let summary = WithingsSummary.sleep(id: "fractional-period", interval: DateInterval(start: start, end: end), values: sleep)
        let summaryRecord = try #require(try ProviderFHIRConverter.convert(summary, context: context).first?.record)
        let summaryBundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: summaryRecord.json)
        let average = try #require(summaryBundle.entry?.compactMap { $0.resource?.get() as? Observation }.first)
        guard case .period(let period) = average.effective else {
            Issue.record("Withings sleep average must retain its source period")
            return
        }
        #expect(period.start?.value?.description == "2027-01-15T01:00:00.123456-07:00")
        #expect(period.end?.value?.description == "2027-01-15T01:01:00.987654-07:00")
    }

    @Test("Withings periods retain both signed fractional endpoints and source identity")
    func preciseReferenceInterval() throws {
        let context = try Self.context()
        let start = Date(timeIntervalSinceReferenceDate: -1.14)
        let end = Date(timeIntervalSinceReferenceDate: 1.14)
        var sleep = WithingsSummary.Sleep()
        sleep.averageHeartRate = 60
        func record(_ interval: DateInterval) throws -> ExchangeRecord {
            let summary = WithingsSummary.sleep(id: "signed-interval", interval: interval, values: sleep)
            return try #require(try ProviderFHIRConverter.convert(summary, context: context).first?.record)
        }
        let first = try record(DateInterval(start: start, end: end))
        let corrected = try record(DateInterval(start: start, end: Date(timeIntervalSinceReferenceDate: 1.140001)))
        #expect(first.sourceRecord == corrected.sourceRecord)
        #expect(first.version != corrected.version)
        let bundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: first.json)
        let observation = try #require(bundle.entry?.compactMap { $0.resource?.get() as? Observation }.first)
        guard case .period(let period) = observation.effective else {
            Issue.record("Withings sleep average must retain its source period")
            return
        }
        #expect(period.start?.value?.description == "2000-12-31T23:59:58.86Z")
        #expect(period.end?.value?.description == "2001-01-01T00:00:01.14Z")
        let reference = Date(timeIntervalSinceReferenceDate: 0)
        let invalidStart = Date(timeIntervalSinceReferenceDate: -1.1400000000000001)
        let invalidEnd = Date(timeIntervalSinceReferenceDate: 1.1400000000000001)
        #expect(throws: ProviderTimestamp.ValidationError.invalidTimestamp) {
            try record(DateInterval(start: invalidStart, end: reference))
        }
        #expect(throws: ProviderTimestamp.ValidationError.invalidTimestamp) {
            try record(DateInterval(start: reference, end: invalidEnd))
        }
    }

    @Test("Withings period endpoints use their independent daylight-saving offsets")
    func daylightSavingPeriod() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let context = try Self.context(timeZone: zone)
        let formatter = ISO8601DateFormatter()
        let start = try #require(formatter.date(from: "2026-11-01T08:30:00Z")).addingTimeInterval(0.125)
        let end = try #require(formatter.date(from: "2026-11-01T09:30:00Z")).addingTimeInterval(0.375)
        var sleep = WithingsSummary.Sleep()
        sleep.averageHeartRate = 60
        let summary = WithingsSummary.sleep(id: "dst", interval: DateInterval(start: start, end: end), values: sleep)
        let record = try #require(try ProviderFHIRConverter.convert(summary, context: context).first?.record)
        let bundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: record.json)
        let observation = try #require(bundle.entry?.compactMap { $0.resource?.get() as? Observation }.first)
        guard case .period(let period) = observation.effective else {
            Issue.record("Withings sleep average must retain its source period")
            return
        }
        #expect(period.start?.value?.description == "2026-11-01T01:30:00.125-07:00")
        #expect(period.end?.value?.description == "2026-11-01T01:30:00.375-08:00")
        for time in [period.start, period.end] {
            let extensionValue = time?.extension?.first { $0.url == Canonicals.timezone }?.value
            guard case .code(let name)? = extensionValue else {
                Issue.record("A named source zone must be retained at each endpoint")
                continue
            }
            #expect(name.value?.string == "America/Los_Angeles")
        }
    }

    @Test("An unpaired pressure, ambiguous type, and undocumented AF value never produce a fabricated measurement")
    func missingOrConflictingEvidence() throws {
        let context = try Self.context()
        let unpaired = try ProviderFHIRConverter.convert(WithingsMeasureGroup(id: "one", date: Self.date, measures: [.init(type: 9, value: 80, unit: 0)]), context: context)
        #expect(unpaired.first?.record == nil)
        #expect(unpaired.first?.omissions.first?.reason == .missingRequiredEvidence)
        #expect(throws: ProviderConversionError.conflictingMeasurement(1)) {
            try ProviderFHIRConverter.convert(
                WithingsMeasureGroup(
                    id: "one",
                    date: Self.date,
                    measures: [
                        .init(type: 1, value: 70, unit: 0), .init(type: 1, value: 71, unit: 0)
                    ]
                ),
                context: context
            )
        }
        let refused = try ProviderFHIRConverter.convert(
            WithingsMeasureGroup(
                id: "one",
                date: Self.date,
                measures: [
                    .init(type: 130, value: 1, unit: 0), .init(type: 174, value: 10, unit: 0)
                ]
            ),
            context: context
        )
        #expect(refused.allSatisfy { $0.record == nil })
        #expect(refused.map(\.omissions.first?.reason) == [.missingRequiredEvidence, .notAdmitted])
    }

    @Test("An invalid value is an omission and never costs the valid measurements next to it")
    func invalidValuesAreOmitted() throws {
        let context = try Self.context()
        let group = WithingsMeasureGroup(
            id: "group",
            date: Self.date,
            measures: [
                .init(type: 1, value: 72, unit: 0),
                .init(type: 54, value: 101, unit: 0),
                .init(type: 77, value: 1, unit: 1_000),
                .init(type: 9, value: 80, unit: 1_000),
                .init(type: 10, value: 120, unit: 0)
            ]
        )
        let measured = try ProviderFHIRConverter.convert(group, context: context)
        #expect(measured.filter { $0.record != nil }.map(\.sourceToken) == ["getmeas:1"])
        #expect(measured.filter { $0.record == nil }.flatMap(\.omissions) == [
            .init(sourceToken: "getmeas:9+10", element: "measure-group", reason: .invalidValue),
            .init(sourceToken: "getmeas:54", element: "measure.value", reason: .invalidValue),
            .init(sourceToken: "getmeas:77", element: "measure.value", reason: .invalidValue)
        ])

        var sleep = WithingsSummary.Sleep()
        sleep.deepSleepDuration = 7_200
        sleep.remSleepDuration = 600
        sleep.averageHeartRate = 60
        let hour = DateInterval(start: Self.date.addingTimeInterval(-3_600), end: Self.date)
        let summarized = try ProviderFHIRConverter.convert(WithingsSummary.sleep(id: "sleep", interval: hour, values: sleep), context: context)
        #expect(summarized.filter { $0.record != nil }.map(\.sourceToken) == ["getsummary:remsleepduration", "getsummary:hr_average"])
        #expect(summarized.filter { $0.record == nil }.flatMap(\.omissions) == [
            .init(sourceToken: "getsummary:deepsleepduration", element: "deepsleepduration", reason: .invalidValue)
        ])
    }

    @Test("Every advertised structured Withings source has a positive conversion fixture")
    func structuredCoverage() throws {
        let context = try Self.context()
        let types = [1, 4, 5, 6, 8, 11, 54, 71, 73, 76, 77, 88, 91, 123, 155, 167, 168, 169, 170]
        let measures =
            types.map { type in WithingsMeasureGroup.Measure(type: type, value: 50, unit: 0) }
            + [.init(type: 9, value: 80, unit: 0), .init(type: 10, value: 120, unit: 0)]
        var results = try ProviderFHIRConverter.convert(WithingsMeasureGroup(id: "group", date: Self.date, measures: measures), context: context)
        var activity = WithingsSummary.Activity()
        activity.steps = 1_000
        activity.distance = 750
        activity.calories = 100
        let day = try ProviderCivilDay(year: 2026, month: 11, day: 1, timeZone: context.sourceTimeZone)
        results += try ProviderFHIRConverter.convert(WithingsSummary.activity(id: "activity", day: day, values: activity), context: context)
        var sleep = WithingsSummary.Sleep()
        sleep.deepSleepDuration = 3_600
        sleep.remSleepDuration = 7_200
        sleep.lightSleepDuration = 14_400
        sleep.wakeupDuration = 3_600
        sleep.averageHeartRate = 60
        sleep.averageRespiratoryRate = 15
        let interval = DateInterval(start: Self.date.addingTimeInterval(-28_800), end: Self.date)
        results += try ProviderFHIRConverter.convert(WithingsSummary.sleep(id: "sleep", interval: interval, values: sleep), context: context)
        results += try ProviderFHIRConverter.convert(
            WithingsSummary.workout(id: "workout", interval: interval, activity: #require(.init(rawValue: "walking"))),
            context: context
        )
        let advertised = ProviderCapabilities.sources(for: .withings).filter { $0.conversionSupport == .structured }
        #expect(Set(results.map(\.sourceToken)) == Set(advertised.map(\.token)))
        #expect(results.allSatisfy { $0.record != nil && $0.omissions.isEmpty })
        try ProviderFixtures.write(results, provider: "withings")
    }

    @Test("A supported type without a converter and a type missing its evidence stay visible without fabricated values")
    func unconvertedTypesAreOmitted() throws {
        let results = try ProviderFHIRConverter.convert(
            WithingsMeasureGroup(
                id: "group",
                date: Self.date,
                measures: [
                    .init(type: 196, value: 70, unit: 0),
                    .init(type: 135, value: 100, unit: 0)
                ]
            ),
            context: Self.context()
        )
        #expect(results.allSatisfy { $0.record == nil })
        #expect(results.first { $0.sourceToken == "getmeas:196" }?.omissions.first?.reason == .notYetImplemented)
        #expect(ProviderCapabilities.sources(for: .withings).first { $0.token == "getmeas:196" }?.conversionSupport == .notYetImplemented)
        #expect(results.first { $0.sourceToken == "getmeas:135" }?.omissions.first?.reason == .missingRequiredEvidence)
    }
}
