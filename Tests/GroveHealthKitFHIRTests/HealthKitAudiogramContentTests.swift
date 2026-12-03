//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
@testable import GroveFHIRContract
@testable import GroveHealthKitFHIR
import HealthKit
import ModelsR4
import Testing


/// The audiogram panel: one component per sensitivity test, coded where the catalog names the ear and frequency, with
/// the test's details in the sensitivity-test extension.
@Suite
struct HealthKitAudiogramContentTests {
    /// One sensitivity test.
    @available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *)
    struct Test {
        var side: HKAudiogramSensitivityTestSide = .left
        var decibels: Double = 25
        var masked = false
        var clamping: (lower: Double?, upper: Double?)?
    }

    private static let extensionURL = "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test"

    @available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *)
    private static func point(hertz: Double, _ tests: [Test]) throws -> HKAudiogramSensitivityPoint {
        let tests = try tests.map { test in
            try HKAudiogramSensitivityTest(
                sensitivity: HKQuantity(unit: .decibelHearingLevel(), doubleValue: test.decibels),
                type: .air,
                masked: test.masked,
                side: test.side,
                clampingRange: try test.clamping.map { bounds in
                    try HKAudiogramSensitivityPointClampingRange(
                        lowerBound: bounds.lower.map { NSNumber(value: $0) },
                        upperBound: bounds.upper.map { NSNumber(value: $0) }
                    )
                }
            )
        }
        return try HKAudiogramSensitivityPoint(frequency: HKQuantity(unit: .hertz(), doubleValue: hertz), tests: tests)
    }

    @available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *)
    private static func sample(_ points: [HKAudiogramSensitivityPoint], duration: TimeInterval = 300) throws -> HKAudiogramSample {
        let start = GoldenFixtures.conversionInstant.addingTimeInterval(-600)
        let sample = HKAudiogramSample(
            sensitivityPoints: points,
            start: start,
            end: start.addingTimeInterval(duration),
            device: nil,
            metadata: GoldenFixtures.timeZoneMetadata
        )
        return try StoredSampleFixtures.stored(sample, uuid: GoldenFixtures.uuid(0xE7))
    }

    /// The components the audiogram content sets for `points`, as wire JSON objects.
    @available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *)
    private static func components(_ points: [HKAudiogramSensitivityPoint]) throws -> [[String: Any]] {
        let content = try HealthKitAudiogramContent(HealthKitMeasurementCatalog.audiogramPanel)
        var observation = Observation(code: CodeableConcept(), status: FHIRPrimitive(.final))
        try content.apply(to: &observation, sample: try sample(points))
        #expect(observation.value == nil)
        let data = try JSONEncoder().encode(try #require(observation.component))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    /// The sensitivity-test extension's members of a component, by member URL.
    private static func details(_ component: [String: Any]) throws -> [String: [String: Any]] {
        let extensions = try #require(component["extension"] as? [[String: Any]])
        #expect(extensions.count == 1)
        #expect(extensions.first?["url"] as? String == extensionURL)
        let members = try #require(extensions.first?["extension"] as? [[String: Any]])
        return Dictionary(members.map { ($0["url"] as? String ?? "", $0) }) { first, _ in first }
    }

    /// The first Observation of a record's Bundle.
    private static func observation(in json: Data) throws -> Observation? {
        let bundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: json)
        return bundle.entry?.lazy.compactMap { $0.resource?.get() as? Observation }.first
    }

    @Test("A catalog ear and frequency uses its LOINC component and the catalog's integer frequency, keeping masking and clamping bounds")
    func codedTest() throws {
        guard #available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *) else {
            return
        }
        let components = try Self.components([Self.point(hertz: 250, [Test(masked: true, clamping: (-10, 80))])])
        try #require(components.count == 1)
        let component = components[0]
        #expect(component["code"] as? NSDictionary == ["coding": [["system": "http://loinc.org", "code": "91375-6"]]])
        #expect(component["valueQuantity"] as? NSDictionary == ["value": 25, "unit": "dB", "system": "http://unitsofmeasure.org", "code": "dB"])
        let members = try Self.details(component)
        #expect(Set(members.keys) == ["frequency", "ear", "conduction", "masked", "clampingRange"])
        let frequency = try #require(members["frequency"]?["valueQuantity"] as? [String: Any])
        #expect(frequency as NSDictionary == ["value": 250, "unit": "Hz", "system": "http://unitsofmeasure.org", "code": "Hz"])
        #expect((frequency["value"] as? NSNumber).map { CFNumberIsFloatType($0) } == false)
        #expect(members["ear"]?["valueCode"] as? String == "left")
        #expect(members["conduction"]?["valueCode"] as? String == "air")
        #expect(members["masked"]?["valueBoolean"] as? Bool == true)
        let range = try #require(members["clampingRange"]?["valueRange"] as? [String: Any])
        #expect(range["low"] as? NSDictionary == ["value": -10, "unit": "dB", "system": "http://unitsofmeasure.org", "code": "dB"])
        #expect(range["high"] as? NSDictionary == ["value": 80, "unit": "dB", "system": "http://unitsofmeasure.org", "code": "dB"])
    }

    @Test("A frequency the catalog does not code keeps its exact value under a text-only code, never a neighbouring frequency's")
    func uncodedFrequency() throws {
        guard #available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *) else {
            return
        }
        let components = try Self.components([Self.point(hertz: 1_250.5, [Test(side: .right, decibels: 30)])])
        try #require(components.count == 1)
        let component = components[0]
        #expect(component["code"] as? NSDictionary == ["text": "Air conduction threshold, right ear, 1250.5 Hz"])
        #expect((component["valueQuantity"] as? [String: Any])?["value"] as? Double == 30)
        let members = try Self.details(component)
        #expect(Set(members.keys) == ["frequency", "ear", "conduction", "masked"])
        #expect((members["frequency"]?["valueQuantity"] as? [String: Any])?["value"] as? Double == 1_250.5)
        #expect(members["ear"]?["valueCode"] as? String == "right")
    }

    @Test("A frequency within a millihertz of a catalog frequency is that catalog component, as the panel invariant compares them")
    func catalogFrequencyByMillihertz() throws {
        guard #available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *) else {
            return
        }
        let components = try Self.components([Self.point(hertz: 250.000_4, [Test()])])
        try #require(components.count == 1)
        #expect((components[0]["code"] as? [String: Any])?["coding"] != nil)
        #expect((try Self.details(components[0])["frequency"]?["valueQuantity"] as? [String: Any])?["value"] as? Int == 250)
        #expect(HealthKitAudiogramContent.millihertz(try GroveFHIRDecimal(250.000_4).decimal) == 250_000)
        // In binary64, 128.003 * 1000 is 128002.99999999999; the decimal the record states is 128.003.
        #expect(HealthKitAudiogramContent.millihertz(try GroveFHIRDecimal(128.003).decimal) == 128_003)
        #expect(HealthKitAudiogramContent.millihertz(try GroveFHIRDecimal(0.000_9).decimal) == 0)
        #expect(HealthKitAudiogramContent.millihertz(0) == nil)
        #expect(HealthKitAudiogramContent.millihertz(-1) == nil)
        #expect(HealthKitAudiogramContent.millihertz(try GroveFHIRDecimal(1e17).decimal) == nil)
    }

    @Test("Each ear keeps its own masking state, and components follow frequency, then ear")
    func bothEarsInOrder() throws {
        guard #available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *) else {
            return
        }
        let components = try Self.components([
            Self.point(hertz: 125, [Test(side: .left)]),
            Self.point(hertz: 1_000, [Test(side: .right), Test(side: .left, masked: true)])
        ])
        let codes = components.map { component in
            ((component["code"] as? [String: Any])?["coding"] as? [[String: Any]])?.first?["code"] as? String
                ?? (component["code"] as? [String: Any])?["text"] as? String
        }
        #expect(codes == ["Air conduction threshold, left ear, 125 Hz", "89016-0", "89017-8"])
        let masking = try components.map { try Self.details($0)["masked"]?["valueBoolean"] as? Bool }
        #expect(masking == [false, true, false])
    }

    @Test("A second test of one ear at one frequency, an empty point or audiogram, and an empty clamping range are refused")
    func invalidShapes() throws {
        // HealthKit refuses most of these shapes itself, so they are built as readings rather than samples.
        let content = try HealthKitAudiogramContent(HealthKitMeasurementCatalog.audiogramPanel)
        let left = HealthKitAudiogramContent.Reading(ear: .left, sensitivity: 25)
        let point = { (hertz: Double, readings: [HealthKitAudiogramContent.Reading]) in
            HealthKitAudiogramContent.Point(frequency: try GroveFHIRDecimal(hertz), readings: readings)
        }
        var equalBounds = left
        equalBounds.lowerBound = 80
        equalBounds.upperBound = 80
        let cases: [[HealthKitAudiogramContent.Point]] = [
            [try point(250, [left]), try point(250.000_5, [left])],
            [try point(128.003, [left]), try point(128.003_000_1, [left])],
            [try point(250, [left, left])],
            [try point(250, [])],
            [try point(0, [left])],
            [],
            [try point(250, [equalBounds])]
        ]
        for points in cases {
            #expect(throws: HealthKitConversionError.ValueFailure.shapeInvalid, "\(points.map(\.frequency.lexical))") {
                try content.components(points)
            }
        }
        var bounded = left
        bounded.lowerBound = -10
        #expect(try content.components([try point(128.002, [left]), try point(128.003, [bounded])]).count == 2)
    }

    @Test("An audiogram exports its whole test interval as a period, a point test as an instant, and a stable record")
    func exchangeRecord() async throws {
        guard #available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *) else {
            return
        }
        let exporter = try ExporterFixtures.exporter()
        let points = [try Self.point(hertz: 250, [Test()]), try Self.point(hertz: 1_250, [Test(side: .right)])]
        let sample = try Self.sample(points)
        let first = try await ExporterFixtures.collect(exporter, [.sample(sample)])
        let second = try await ExporterFixtures.collect(exporter, [.sample(sample)])
        let record = try #require(first.first?.record)
        #expect(second.first?.record?.json == record.json)
        let observation = try #require(try Self.observation(in: record.json))
        guard case .period(let period) = observation.effective else {
            Issue.record("A hearing test interval must not be reduced to its start")
            return
        }
        #expect(period.start != period.end)
        #expect(observation.component?.count == 2)
        #expect(observation.meta?.profile == [Profile.healthkitAudiogramPanel])

        let instant = try await ExporterFixtures.collect(exporter, [.sample(try Self.sample(points, duration: 0))])
        let instantRecord = try #require(instant.first?.record)
        let pointObservation = try #require(try Self.observation(in: instantRecord.json))
        guard case .dateTime = pointObservation.effective else {
            Issue.record("A test without an interval states an instant")
            return
        }
    }
}

#endif
