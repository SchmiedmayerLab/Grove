//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// The fixture corpus is intentionally declared together so every admitted SensorKit graph shape is visible.
// swiftlint:disable function_body_length

import Foundation
import GroveFHIRContract
import GroveSensorKitFHIR
import ModelsR4
import Testing


@Suite
struct SensorConformanceFixtureTests {
    private static var fixtureDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/conformance-fixtures/sensor")
    }

    private static func sourceID(_ value: String) throws -> SensorKitSourceRecordID {
        SensorKitSourceRecordID(try #require(UUID(uuidString: value)))
    }

    private static func nativeRecording(title: String) throws -> SensorKitNativeRecording {
        try SensorKitNativeRecording(
            title: title,
            format: .nativeRecordingJSON,
            payload: .inline(Data(#"{"source":"SensorKit","complete":true}"#.utf8)),
            admission: .verifiedSanitizedInput
        )
    }

    /// One device motion row with a batch identifier above `Int64.max`.
    private static func headphoneMotionPayload(at timestamp: Date) throws -> Data {
        let format = RegisteredRecordingFormat.deviceMotionSamples
        var writer = try RecordingCSVWriter(format: format)
        try writer.append(try #require(format.csvColumns).map { column -> RecordingCSVWriter.Field in
            switch column {
            case "timestamp": .timestamp(timestamp)
            case "storedTimestamp": .timestamp(timestamp.addingTimeInterval(5))
            case "identifier": .unsignedInteger(UInt64(Int64.max) + 1)
            case "magneticFieldAccuracy", "sensorLocation": .integer(1)
            case "device": .text("AirPods")
            default: .number(0.25)
            }
        })
        return writer.data()
    }

    /// Two headphone settings rows: one with its hearing-assistance settings, one without them.
    private static func headphoneSettingsPayload(at timestamp: Date) throws -> Data {
        let format = RegisteredRecordingFormat.headphoneSettingsSamples
        var writer = try RecordingCSVWriter(format: format)
        let required: [RecordingCSVWriter.Field] = [.integer(2), .integer(3), .integer(1), .integer(1), .integer(2), .integer(0)]
        let hearingAssistance: [RecordingCSVWriter.Field] = Array(repeating: .integer(1), count: 6)
            + [.number(0.5), .number(0), .number(-0.25), .number(0.75)]
        try writer.append([.timestamp(timestamp)] + required + hearingAssistance + [.text("AirPods")])
        try writer.append(
            [.timestamp(timestamp.addingTimeInterval(60))] + required
                + Array(repeating: .absent, count: hearingAssistance.count) + [.text("AirPods")]
        )
        return writer.data()
    }

    @Test
    func writeSharedSensorFixtures() async throws {
        let timestamp = Date(timeIntervalSince1970: 1_787_009_400)
        let rotation = SensorKitRotationRateRecord(
            sourceRecordID: try Self.sourceID("754cdecc-6733-4610-935b-f19425cff68e"),
            samples: [
                .init(timestamp: timestamp, x: 0.1, y: 0.2, z: 0.3),
                .init(timestamp: timestamp.addingTimeInterval(0.01), x: 0.4, y: 0.5, z: 0.6),
                .init(timestamp: timestamp.addingTimeInterval(0.02), x: 0.7, y: 0.8, z: 0.9)
            ]
        )
        let ecg = SensorKitECGRecord(
            sourceRecordID: try Self.sourceID("294651b1-a796-483a-a324-fcac997ae361"),
            startDate: timestamp,
            durationSeconds: 0.006,
            frequencyHertz: 500,
            lead: .leftArmMinusRightArm,
            guidance: .guided,
            batches: [
                .init(offsetSeconds: 0, millivolts: [0.01, 0.02]),
                .init(offsetSeconds: 0.004, millivolts: [0.03, 0.04])
            ],
            nativeRecording: try Self.nativeRecording(title: "Exact SensorKit ECG record")
        )
        let onWrist = SensorKitOnWristRecord(
            sourceRecordID: try Self.sourceID("539bfe8c-ce3c-4410-a9a7-d133bc6d5230"),
            timestamp: timestamp,
            onWrist: true,
            currentStateStart: timestamp.addingTimeInterval(-120),
            wristLocation: .left,
            crownOrientation: .right
        )
        let deviceUsage = SensorKitDeviceUsageRecord(
            sourceRecordID: try Self.sourceID("c014060e-284c-47e3-a0f8-e6ba029ae950"),
            timestamp: timestamp,
            durationSeconds: 300,
            totalScreenWakes: 3,
            totalUnlocks: 2,
            totalUnlockDurationSeconds: 42.5,
            nativeRecording: try Self.nativeRecording(title: "Exact SensorKit device usage report")
        )
        let visit = SensorKitVisitRecord(
            sourceRecordID: try Self.sourceID("406da8b7-9e66-4afa-b13a-f2854674fab5"),
            locationCategory: .work,
            distanceFromHomeMeters: 1_250,
            arrivalWindow: DateInterval(
                start: timestamp.addingTimeInterval(-3_600),
                end: timestamp.addingTimeInterval(-3_300)
            ),
            departureWindow: DateInterval(
                start: timestamp.addingTimeInterval(-300),
                end: timestamp
            )
        )
        let raw = try SensorKitRawRecord(
            sourceRecordID: try Self.sourceID("248b854a-8d64-4308-9ee0-d220e7d747d3"),
            sourceToken: "SRSensor.heartRate",
            effectivePeriod: DateInterval(start: timestamp, duration: 1),
            nativeRecording: try SensorKitNativeRecording(
                title: "Exact SensorKit heart rate batch",
                format: .heartRateSamples,
                payload: .inline(Data("timestamp,value,confidence,device\n1787009400,72,3,Watch\n".utf8)),
                admission: .verifiedSanitizedInput
            )
        )
        let messagesUsage = SensorKitMessagesUsageRecord(
            sourceRecordID: try Self.sourceID("0dbb1f47-46eb-42ec-b6b7-402e33d3e463"),
            timestamp: timestamp,
            durationSeconds: 3_600,
            totalIncomingMessages: 12,
            totalOutgoingMessages: 8,
            totalUniqueContacts: 3,
            nativeRecording: try Self.nativeRecording(title: "Exact SensorKit messages usage report")
        )
        let phoneUsage = SensorKitPhoneUsageRecord(
            sourceRecordID: try Self.sourceID("d51c855c-9d40-4900-83a2-3547872b0a86"),
            timestamp: timestamp,
            durationSeconds: 3_600,
            totalIncomingCalls: 2,
            totalOutgoingCalls: 5,
            totalPhoneCallDurationSeconds: 42.5,
            totalUniqueContacts: 4
        )
        let keyboardMetrics = SensorKitKeyboardMetricsRecord(
            sourceRecordID: try Self.sourceID("f4a4d31e-40fc-4c9c-a582-ecf077aa8674"),
            timestamp: timestamp,
            durationSeconds: 3_600,
            totalTypingDurationSeconds: 125.5,
            totalWords: 240,
            totalAlteredWords: 12,
            totalTaps: 1_050,
            totalDeletes: 33,
            totalEmojis: 7,
            totalAutocorrections: 19,
            totalPauses: 41,
            totalTypingEpisodes: 6,
            typingSpeed: 3.5,
            nativeRecording: try Self.nativeRecording(title: "Exact SensorKit keyboard metrics report")
        )
        let sleepSession = SensorKitSleepSessionRecord(
            sourceRecordID: try Self.sourceID("cd44465f-cb2a-4e5c-a2e3-1d59ee36ba75"),
            session: DateInterval(start: timestamp.addingTimeInterval(-28_800), end: timestamp)
        )
        let accelerometer = try SensorKitAccelerometerRecord(
            sourceRecordID: try Self.sourceID("41a1d817-6b0b-4b90-a0b7-3e0969395d24"),
            nativeRecording: try SensorKitNativeRecording(
                title: "Exact SensorKit accelerometer batch",
                format: .triaxialAccelerationSamples,
                payload: .inline(Data("timestamp,identifier,x,y,z,device\n1787009400,1,0.1,0.2,0.3,Watch\n".utf8)),
                admission: .verifiedSanitizedInput
            )
        )
        let ppg = try SensorKitPPGRecord(
            sourceRecordID: try Self.sourceID("74b04bf3-e2ad-421c-8b98-84582f22cd7a"),
            nativeRecording: try SensorKitNativeRecording(
                title: "Exact SensorKit PPG batch",
                format: .photoplethysmogramSamples,
                payload: .inline(try SensorKitPPGTestSupport.recording(start: timestamp).encoded()),
                admission: .callerAuthorizedOpaquePayload
            )
        )
        let headphoneMotion = try SensorKitRawRecord(
            sourceRecordID: try Self.sourceID("6a1d2f7e-3b4c-4d5e-8f90-1a2b3c4d5e6f"),
            sourceToken: "SRSensor.headphoneMotion",
            effectivePeriod: DateInterval(start: timestamp, duration: 0),
            nativeRecording: try SensorKitNativeRecording(
                title: "Exact SensorKit headphone motion batch",
                format: .deviceMotionSamples,
                payload: .inline(try Self.headphoneMotionPayload(at: timestamp)),
                admission: .verifiedSanitizedInput
            )
        )
        let headphoneSettings = try SensorKitRawRecord(
            sourceRecordID: try Self.sourceID("7b2e3a8f-4c5d-4e6f-9a01-2b3c4d5e6f70"),
            sourceToken: "SRSensor.headphoneSettings",
            effectivePeriod: DateInterval(start: timestamp, duration: 60),
            nativeRecording: try SensorKitNativeRecording(
                title: "Exact SensorKit headphone settings batch",
                format: .headphoneSettingsSamples,
                payload: .inline(try Self.headphoneSettingsPayload(at: timestamp)),
                admission: .verifiedSanitizedInput
            )
        )
        // The sleep session again, with its native identifier disclosed under a deployment-governed system.
        let disclosedSleepSession = SensorKitSleepSessionRecord(
            sourceRecordID: try Self.sourceID("0b6f6f43-7d0c-4a8e-9f61-5d2a8c4e7b19"),
            session: DateInterval(start: timestamp.addingTimeInterval(-28_800), end: timestamp),
            nativeSessionIdentifier: "5F0C2B9A-1D4E-4C7B-8A3F-6E2D9B1C0A47"
        )
        let sleepSessionIdentifiers: [String: GovernedSourceIdentifierDisclosurePolicy] = [
            "sleep-session-native-identifier": .authorized(
                system: IdentifierSystem("https://grovealliance.org/fhir/testing/identifiers/sensorkit-sleep-session")
            )
        ]
        let records: [(name: String, record: SensorKitRecord)] = [
            ("rotation-rate", .rotationRate(rotation)),
            ("ecg-hybrid", .electrocardiogram(ecg)),
            ("on-wrist", .onWrist(onWrist)),
            ("device-usage-hybrid", .deviceUsage(deviceUsage)),
            ("visit", .visit(visit)),
            ("raw-recording", .raw(raw)),
            ("headphone-motion-recording", .raw(headphoneMotion)),
            ("headphone-settings-recording", .raw(headphoneSettings)),
            ("messages-usage-hybrid", .messagesUsage(messagesUsage)),
            ("phone-usage", .phoneUsage(phoneUsage)),
            ("keyboard-metrics-hybrid", .keyboardMetrics(keyboardMetrics)),
            ("sleep-session", .sleepSession(sleepSession)),
            ("sleep-session-native-identifier", .sleepSession(disclosedSleepSession)),
            ("accelerometer-summary-hybrid", .accelerometer(accelerometer)),
            ("ppg-summary-hybrid", .ppg(ppg))
        ]
        var fixtures: [String: ModelsR4.Bundle] = [:]
        for entry in records {
            let producer = try SensorKitExporterFixtures.producer(
                application: ApplicationDevice.test(
                    name: "Sensor Conformance Fixture",
                    bundleIdentifier: "org.grovealliance.sensor-conformance",
                    version: "0.5.0"
                )
            )
            let exports = try await SensorKitExporterFixtures.collect(
                SensorKitExporterFixtures.exporter(producer, sleepSessionIdentifier: sleepSessionIdentifiers[entry.name] ?? .omit),
                [entry.record],
                timeZone: SensorKitExporterFixtures.timeZone,
                recordingDevice: RecordingDevice.test(name: "Sensor Fixture Device"),
                at: timestamp.addingTimeInterval(20)
            )
            fixtures[entry.name] = try #require(exports.first?.record).graph.bundle
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]

        try FileManager.default.createDirectory(at: Self.fixtureDirectory, withIntermediateDirectories: true)
        for (name, bundle) in fixtures {
            try encoder.encode(bundle).write(to: Self.fixtureDirectory.appendingPathComponent("\(name).json"))
        }
        #expect(fixtures.count == 15)

        try await writePackedBundle(of: records.map(\.record), at: timestamp.addingTimeInterval(20))
    }

    /// Writes `records` as one Bundle, as an upload packs them, under the published test key: the grove-fhir producer kit
    /// recomputes every key of it rather than checking its shape.
    private func writePackedBundle(of records: [SensorKitRecord], at instant: Date) async throws {
        let epoch = KeyEpoch(1)
        let identityScope = try OpaqueIdentityScope.conformanceTesting(
            systems: DeploymentIdentifierSystems.derived(
                root: "https://grovealliance.org/fhir/testing/identifiers/sensorkit",
                keyID: "test-key",
                epoch: epoch
            ),
            keyID: "test-key",
            epoch: epoch
        )
        let producer = try ExchangeProducer(
            identityScope: identityScope,
            subject: SensorFHIRIdentityTestSupport.subject,
            application: SensorKitExporterFixtures.application,
            host: SensorFHIRIdentityTestSupport.converterHost,
            studies: [.test("study-a"), .test("study-b")]
        )
        let exporter = try SensorKitFHIRExporter(
            producer: producer,
            repositoryScope: SensorFHIRIdentityTestSupport.repositoryScope,
            visitLocationIdentifierSystem: SensorFHIRIdentityTestSupport.visitLocationIdentifierSystem
        )
        let exports = try await SensorKitExporterFixtures.collect(
            exporter,
            records,
            timeZone: SensorKitExporterFixtures.timeZone,
            recordingDevice: RecordingDevice.test(name: "Sensor Fixture Device"),
            sourceDevices: [.testPeripheral()],
            at: instant
        )
        var packer = ExchangeBundlePacker(kind: .active)
        for export in exports {
            #expect(try packer.insert(try #require(export.record)) == .inserted)
        }
        #expect(packer.recordCount == records.count)
        try packer.bundle(packedAt: instant).json.write(to: Self.fixtureDirectory.appendingPathComponent("packed-exchange-bundle.json"))
    }
}
