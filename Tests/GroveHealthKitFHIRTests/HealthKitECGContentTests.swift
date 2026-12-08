//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
import GroveFHIRContract
@testable import GroveHealthKitFHIR
import HealthKit
import ModelsR4
import Testing


/// The ECG content's checks of what a caller supplies: the voltages, the symptoms, and the facts the ECG's metadata
/// states.
@Suite
struct HealthKitECGContentTests {
    /// One voltage of the lead.
    struct VoltagePoint: Sendable {
        /// Its offset from the ECG's start, in seconds.
        let offset: TimeInterval
        /// Its value.
        let millivolts: Double
    }

    struct InvalidCase: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let reportedCount: Int
        let samplingFrequencyHertz: Double?
        let points: [VoltagePoint]
        let expected: HealthKitConversionError.ECGEvidenceFailure
    }

    private static let validPoints = [
        VoltagePoint(offset: 0.250, millivolts: 0),
        VoltagePoint(offset: 0.252, millivolts: 1),
        VoltagePoint(offset: 0.254, millivolts: -2),
        VoltagePoint(offset: 0.256, millivolts: 3)
    ]

    /// Four voltages 3 ms apart: their frequency, 1000/3 Hz, has no exact decimal.
    private static let threeMillisecondPoints = [0.25, 0.253, 0.256, 0.259].map { VoltagePoint(offset: $0, millivolts: 0) }

    /// A stored ECG reporting `reportedCount` voltages sampled at `samplingFrequencyHertz` and an average heart rate of
    /// `averageHeartRate` beats per minute, supplying `points` and stating `metadata`.
    private static func record(
        reportedCount: Int,
        samplingFrequencyHertz: Double?,
        points: [VoltagePoint],
        metadata: [String: any Sendable] = [:],
        averageHeartRate: Double? = nil,
        start: Date = GoldenFixtures.sampleStart
    ) throws -> ECGRecording {
        let facts = StoredSampleFixtures.SampleFacts(
            uuid: GoldenFixtures.uuid(0xC0),
            start: start,
            end: start.addingTimeInterval(30),
            device: nil,
            metadata: metadata.isEmpty ? nil : metadata,
            writer: .unattributed
        )
        let reading = StoredElectrocardiogram.Reading(
            classification: .sinusRhythm,
            symptomsStatus: .none,
            numberOfVoltageMeasurements: reportedCount,
            averageHeartRate: averageHeartRate.map { HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: $0) },
            samplingFrequency: samplingFrequencyHertz.map { HKQuantity(unit: .hertz(), doubleValue: $0) }
        )
        return (
            try StoredSampleFixtures.electrocardiogram(facts: facts, reading: reading),
            try points.map { try StoredSampleFixtures.voltageMeasurement(offset: $0.offset, millivolts: $0.millivolts) }
        )
    }

    /// The waveform of a stored ECG reporting `reportedCount` voltages sampled at `samplingFrequencyHertz`, supplying
    /// `points`.
    private static func waveform(
        reportedCount: Int,
        samplingFrequencyHertz: Double?,
        points: [VoltagePoint]
    ) throws -> HealthKitECGContent.Waveform {
        let record = try record(reportedCount: reportedCount, samplingFrequencyHertz: samplingFrequencyHertz, points: points)
        return try HealthKitECGContent.Waveform(record.electrocardiogram, voltages: record.voltageMeasurements, unit: .voltUnit(with: .milli))
    }

    @Test
    func completeUniformEnumerationRetainsFirstOffsetAndExactPeriod() throws {
        let waveform = try Self.waveform(reportedCount: 4, samplingFrequencyHertz: 500, points: Self.validPoints)

        #expect(waveform.firstOffset == Decimal(string: "0.250"))
        #expect(waveform.lastOffset == Decimal(string: "0.256"))
        #expect(waveform.period == 2)
        #expect(waveform.data == "0 1 -2 3")
    }

    @Test
    func sampledDataUsesPlainRoundTripDecimals() throws {
        let values = [0.123_456_789_012_345_66, 1e-16]
        let waveform = try Self.waveform(
            reportedCount: 2,
            samplingFrequencyHertz: 2,
            points: [VoltagePoint(offset: 0, millivolts: values[0]), VoltagePoint(offset: 0.5, millivolts: values[1])]
        )
        let encoded = waveform.data.split(separator: " ")

        #expect(encoded.count == values.count)
        #expect(encoded.allSatisfy { !$0.contains("e") && !$0.contains("E") })
        #expect(Double(encoded[0])?.bitPattern == values[0].bitPattern)
        #expect(Double(encoded[1])?.bitPattern == values[1].bitPattern)
    }

    @Test("Reported ECG frame counts are not constrained by a removed wire integer field")
    func reportedCountHasNoArtificialInt32Limit() throws {
        let count = Int(Int32.max) + 1
        try HealthKitECGContent.Waveform.requireCount(count, supplied: count)
        #expect(throws: HealthKitConversionError.ecgEvidence(.voltageCountMismatch(reported: count, supplied: Self.validPoints.count))) {
            try Self.waveform(reportedCount: count, samplingFrequencyHertz: 500, points: Self.validPoints)
        }
    }

    /// What the record path reads off an `HKElectrocardiogram`'s metadata beside its voltages.
    @Test("An ECG's evidence retains the zone and algorithm version only when its metadata names them")
    func evidenceReadsTheMetadata() throws {
        let plan = HealthKitContentPlan[.electrocardiogram]
        let metadata: [String: any Sendable] = [
            HKMetadataKeyTimeZone: GoldenFixtures.timeZone,
            HKMetadataKeyAppleECGAlgorithmVersion: HKAppleECGAlgorithmVersion.version2.rawValue
        ]
        let stated = try Self.record(reportedCount: 4, samplingFrequencyHertz: 500, points: Self.validPoints, metadata: metadata)
        let evidence = try plan.ecgEvidence(stated.electrocardiogram, voltages: stated.voltageMeasurements)
        #expect(evidence.electrocardiogram === stated.electrocardiogram)
        #expect(evidence.zone?.identifier == GoldenFixtures.timeZone)
        #expect(evidence.algorithmVersion == HKAppleECGAlgorithmVersion.version2.rawValue)
        #expect(evidence.waveform.data == "0 1 -2 3")
        let bare = try Self.record(reportedCount: 4, samplingFrequencyHertz: 500, points: Self.validPoints)
        let bareEvidence = try plan.ecgEvidence(bare.electrocardiogram, voltages: bare.voltageMeasurements)
        #expect(bareEvidence.zone == nil)
        #expect(bareEvidence.algorithmVersion == nil)
    }

    @Test("ECG periods retain the source zone across a DST change and invent none for UTC fallback", arguments: ["America/Los_Angeles", nil] as [String?])
    func periodsRetainOnlyTheSourceTimeZone(_ zoneName: String?) throws {
        let start = try #require(ISO8601DateFormatter().date(from: "2025-11-02T08:59:59Z"))
        let record = try Self.record(
            reportedCount: 2,
            samplingFrequencyHertz: 1,
            points: [VoltagePoint(offset: 0.25, millivolts: 0), VoltagePoint(offset: 1.25, millivolts: 1)],
            metadata: zoneName.map { [HKMetadataKeyTimeZone: $0] } ?? [:],
            start: start
        )
        let evidence = try HealthKitContentPlan[.electrocardiogram].ecgEvidence(record.electrocardiogram, voltages: record.voltageMeasurements)
        let effective = try evidence.effectivePeriod()
        let source = try evidence.sourcePeriod()
        for endpoint in [effective.start, effective.end, source.start, source.end] {
            let endpoint = try #require(endpoint)
            let zones = endpoint.extension?.filter { $0.url == Canonicals.timezone } ?? []
            #expect(zones.count == (zoneName == nil ? 0 : 1))
            #expect(zones.first?.value == zoneName.map { .code($0.asFHIRStringPrimitive()) })
        }
        #expect(effective.start?.value?.description == (zoneName == nil ? "2025-11-02T08:59:59.25Z" : "2025-11-02T01:59:59.25-07:00"))
        #expect(effective.end?.value?.description == (zoneName == nil ? "2025-11-02T09:00:00.25Z" : "2025-11-02T01:00:00.25-08:00"))
        #expect(try source.start?.value?.asNSDate() == start)
        #expect(try source.end?.value?.asNSDate() == start.addingTimeInterval(30))
    }

    /// Heart rate has no value domain, so an average the adapter cannot state exactly is evidence it cannot represent:
    /// a non-finite one, and one Foundation's `Decimal` cannot hold.
    @Test("An average heart rate without an exact decimal is invalid ECG evidence", arguments: [Double.nan, .infinity, 5e-324, 1e200])
    func averageHeartRateWithoutADecimal(_ beatsPerMinute: Double) throws {
        let plan = HealthKitContentPlan[.electrocardiogram]
        guard case .electrocardiogram(let content) = plan.route else {
            Issue.record("The ECG converts through no ECG content")
            return
        }
        let record = try Self.record(reportedCount: 4, samplingFrequencyHertz: 500, points: Self.validPoints, averageHeartRate: beatsPerMinute)
        let evidence = try plan.ecgEvidence(record.electrocardiogram, voltages: record.voltageMeasurements)
        #expect(throws: HealthKitConversionError.ecgEvidence(.invalidAverageHeartRate)) {
            try content.outputs(evidence, symptoms: [], unreadableSymptoms: false)
        }
        #expect(HealthKitConversionError.ecgEvidence(.invalidAverageHeartRate).diagnostic.code == "healthkit-input.ecg-evidence")
    }

    /// Every HealthKit classification states its code of the guide's closed code system
    /// (healthkit `terminology.fsh`, `HealthKitECGClassificationCS`).
    @Test(arguments: [
        (HKElectrocardiogram.Classification.notSet, "notSet"),
        (.sinusRhythm, "sinusRhythm"),
        (.atrialFibrillation, "atrialFibrillation"),
        (.inconclusiveLowHeartRate, "inconclusiveLowHeartRate"),
        (.inconclusiveHighHeartRate, "inconclusiveHighHeartRate"),
        (.inconclusivePoorReading, "inconclusivePoorReading"),
        (.inconclusiveOther, "inconclusiveOther"),
        (.unrecognized, "unrecognized")
    ])
    func classificationsStateTheGuideCodes(_ classification: HKElectrocardiogram.Classification, _ code: String) async throws {
        let record = try GoldenCase.electrocardiogramRecord(uuid: 0xC1, symptoms: [], classification: classification)
        let conversion = try await ExporterFixtures.export(ExporterFixtures.electrocardiogram(record, symptoms: []))
        let observations = conversion.primary.graph.bundle.entry?.compactMap { $0.resource?.get(if: Observation.self) } ?? []
        #expect(observations.compactMap(\.interpretation).map { $0.first?.coding?.map { $0.code?.value?.string } } == [[code]])
    }

    /// One record states one entry method: the ECG's own metadata marks its waveform and its average heart rate alike.
    @Test("A user-entered ECG states manual entry on the waveform and on its average heart rate")
    func userEnteredECGMarksEveryOutput() async throws {
        let record = try GoldenCase.electrocardiogramRecord(uuid: 0xC2, symptoms: [])
        let metadata = (record.electrocardiogram.metadata ?? [:]).merging([HKMetadataKeyWasUserEntered: true]) { _, new in new }
        let ecg = try StoredSampleFixtures.withMetadata(record.electrocardiogram, metadata)
        let conversion = try await ExporterFixtures.export(.electrocardiogram(ecg, voltages: record.voltageMeasurements, symptoms: []))
        let observations = conversion.primary.graph.bundle.entry?.compactMap { $0.resource?.get(if: Observation.self) } ?? []
        #expect(observations.count == 2)
        for observation in observations {
            let methods = observation.extension?.filter { $0.url == Canonicals.recordingMethod } ?? []
            #expect(methods.count == 1, "\(observation.code.coding?.first?.code?.value?.string ?? "") states no manual entry")
        }
    }

    @Test(
        "Incomplete, contradictory, or nonuniform ECG evidence fails closed",
        arguments: [
            InvalidCase(
                testDescription: "reported count is not positive",
                reportedCount: 0,
                samplingFrequencyHertz: 500,
                points: [],
                expected: .invalidReportedVoltageCount(0)
            ),
            InvalidCase(
                testDescription: "supplied count differs from HealthKit count",
                reportedCount: 5,
                samplingFrequencyHertz: 500,
                points: validPoints,
                expected: .voltageCountMismatch(reported: 5, supplied: 4)
            ),
            InvalidCase(
                testDescription: "one point cannot prove a period",
                reportedCount: 1,
                samplingFrequencyHertz: 500,
                points: [validPoints[0]],
                expected: .insufficientVoltageMeasurements
            ),
            InvalidCase(
                testDescription: "negative first offset",
                reportedCount: 2,
                samplingFrequencyHertz: 500,
                points: [VoltagePoint(offset: -0.002, millivolts: 0), validPoints[0]],
                expected: .invalidOffset(index: 0)
            ),
            InvalidCase(
                testDescription: "duplicate offset",
                reportedCount: 2,
                samplingFrequencyHertz: 500,
                points: [validPoints[0], validPoints[0]],
                expected: .invalidOffset(index: 1)
            ),
            InvalidCase(
                testDescription: "out-of-order offset",
                reportedCount: 2,
                samplingFrequencyHertz: 500,
                points: [validPoints[1], validPoints[0]],
                expected: .invalidOffset(index: 1)
            ),
            InvalidCase(
                testDescription: "nonuniform third offset",
                reportedCount: 3,
                samplingFrequencyHertz: nil,
                points: [validPoints[0], validPoints[1], VoltagePoint(offset: 0.255, millivolts: 2)],
                expected: .nonUniformOffset(index: 2)
            ),
            InvalidCase(
                testDescription: "sampling frequency is invalid",
                reportedCount: 4,
                samplingFrequencyHertz: 0,
                points: validPoints,
                expected: .invalidSamplingFrequency
            ),
            InvalidCase(
                testDescription: "sampling frequency disagrees with SampledData period",
                reportedCount: 4,
                samplingFrequencyHertz: 256,
                points: validPoints,
                expected: .samplingFrequencyMismatch
            ),
            InvalidCase(
                testDescription: "sampling frequency one binary64 step above 1000 / period",
                reportedCount: 4,
                samplingFrequencyHertz: (1_000.0 / 3).nextUp,
                points: threeMillisecondPoints,
                expected: .samplingFrequencyMismatch
            ),
            InvalidCase(
                testDescription: "nonfinite voltage",
                reportedCount: 2,
                samplingFrequencyHertz: 500,
                points: [validPoints[0], VoltagePoint(offset: 0.252, millivolts: .nan)],
                expected: .invalidLeadVoltage(index: 1)
            )
        ]
    )
    func rejectsInvalidEvidence(testCase: InvalidCase) {
        #expect(throws: HealthKitConversionError.ecgEvidence(testCase.expected)) {
            try Self.waveform(
                reportedCount: testCase.reportedCount,
                samplingFrequencyHertz: testCase.samplingFrequencyHertz,
                points: testCase.points
            )
        }
    }

    /// The guide compares the frequency and 1000 / period as shortest round-trip decimals, so the binary64 nearest the
    /// quotient is the period's frequency: 1000/3 Hz at 3 ms, though no decimal times 3 is 1000; 762.939453125 Hz at
    /// 1.31072 ms, the exact quotient, which dividing by the period's own binary64 misses (762.9394531249999); and
    /// Apple Watch's 512 Hz at 1.953125 ms.
    @Test("A sampling frequency nearest 1000 / period agrees with the period", arguments: [
        ([0.25, 0.253, 0.256, 0.259], 1_000.0 / 3),
        ([0.25, 0.251_310_72, 0.252_621_44, 0.253_932_16], 762.939_453_125),
        ([0, 0.001_953_125, 0.003_906_25, 0.005_859_375], 512)
    ] as [([Double], Double)])
    func frequencyNearestTheQuotientIsAdmitted(offsets: [Double], hertz: Double) {
        let points = offsets.map { VoltagePoint(offset: $0, millivolts: 0) }
        #expect(throws: Never.self) {
            try Self.waveform(reportedCount: points.count, samplingFrequencyHertz: hertz, points: points)
        }
    }

    /// Exactly the binary64 nearest 1000 / period agrees with the period, and its neighbours do not: for every period of
    /// at most four significant digits from 0.0001 ms to 9999 ms, and for ten-digit ones, against the division of the
    /// exact power of ten by the exact significand, which rounds the exact quotient once.
    @Test("Only the binary64 nearest 1000 / period agrees with the period")
    func onlyTheNearestBinary64AgreesWithThePeriod() throws {
        func admits(_ hertz: Double, _ period: Decimal) -> Bool {
            (try? HealthKitECGContent.Waveform.requireFrequency(hertz, period: period)) != nil
        }
        let powersOfTen = try (3...15).map { try #require(Double("1e\($0)")) }
        let short = (1..<10_000).map { ($0, 0...4) }
        let long = stride(from: 1_000_000_007, through: 9_999_999_999, by: 89_999_999).map { ($0, 0...12) }
        var disagreeing: [Decimal] = []
        for (significand, exponents) in short + long {
            for exponent in exponents {
                let period = Decimal(sign: .plus, exponent: -exponent, significand: Decimal(significand))
                let nearest = powersOfTen[exponent] / Double(significand)
                if !admits(nearest, period) || admits(nearest.nextUp, period) || admits(nearest.nextDown, period) {
                    disagreeing.append(period)
                }
            }
        }
        #expect(disagreeing.isEmpty, "\(disagreeing.count) periods disagree with their nearest frequency: \(disagreeing.prefix(10))")
    }

    @Test
    func correlatedSymptomRelationshipPreservesDistinctSourceSamples() throws {
        let first = symptom(.dizziness)
        let second = symptom(.dizziness)
        let validated = try HealthKitECGContent.validatedSymptoms(
            [second, first],
            status: .present
        )

        #expect(first.uuid != second.uuid)
        #expect(validated.map(\.uuid) == [first.uuid, second.uuid].sorted {
            $0.uuidString.lowercased() < $1.uuidString.lowercased()
        })
    }

    @Test
    func symptomRelationshipRulesFailClosed() throws {
        let first = symptom(.dizziness)
        let unsupported = symptom(.sleepAnalysis)

        #expect(try HealthKitECGContent.validatedSymptoms(.unreadable, status: .present).isEmpty)
        #expect(try HealthKitECGContent.validatedSymptoms([], status: .none).isEmpty)
        #expect(throws: HealthKitConversionError.ecgEvidence(.symptomsRequired)) {
            try HealthKitECGContent.validatedSymptoms([], status: .present)
        }
        #expect(throws: HealthKitConversionError.ecgEvidence(.unexpectedSymptoms)) {
            try HealthKitECGContent.validatedSymptoms(.unreadable, status: .none)
        }
        #expect(throws: HealthKitConversionError.ecgEvidence(.unexpectedSymptoms)) {
            try HealthKitECGContent.validatedSymptoms([first], status: .none)
        }
        #expect(throws: HealthKitConversionError.ecgEvidence(.duplicateSymptomSource(first.uuid))) {
            try HealthKitECGContent.validatedSymptoms([first, first], status: .present)
        }
        #expect(throws: HealthKitConversionError.ecgEvidence(
            .unsupportedSymptomType(HKCategoryTypeIdentifier.sleepAnalysis.rawValue)
        )) {
            try HealthKitECGContent.validatedSymptoms([unsupported], status: .present)
        }
        let repeatedTypeSamples = (0..<8).map { _ in symptom(.dizziness) }
        let repeatedTypeValidated = try HealthKitECGContent.validatedSymptoms(
            .samples(repeatedTypeSamples),
            status: .present
        )
        #expect(repeatedTypeValidated.count == repeatedTypeSamples.count)
    }

    @Test("The symptom check admits exactly the claim's symptom source types among every category type")
    func correlatedSymptomTypesAreTheClaims() throws {
        let start = GoldenFixtures.sampleStart
        var admitted: Set<HealthKitSourceType> = []
        for type in HealthKitSourceType.allCases {
            guard let categoryType = HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier(rawValue: type.rawValue)) else {
                continue
            }
            let facts = StoredSampleFixtures.SampleFacts(uuid: UUID(), start: start, end: start, device: nil, metadata: nil, writer: .unattributed)
            let sample = try StoredSampleFixtures.categorySample(categoryType, value: 0, facts: facts)
            if (try? HealthKitECGContent.validatedSymptoms([sample], status: .present)) != nil {
                admitted.insert(type)
            }
        }
        #expect(!admitted.isEmpty)
        #expect(admitted == HealthKitElectrocardiogramClaim.correlatedSymptomSourceTypes)
    }

    @Test("A symptom's warnings stay with its own graph and reach the set")
    func symptomWarningsReachTheSet() async throws {
        let start = Date(timeIntervalSince1970: 1_787_148_600)
        let facts = StoredSampleFixtures.SampleFacts(
            uuid: UUID(),
            start: start,
            end: start.addingTimeInterval(30),
            device: nil,
            metadata: [HKMetadataKeyTimeZone: "America/Los_Angeles"],
            writer: .unattributed
        )
        let reading = StoredElectrocardiogram.Reading(
            classification: .sinusRhythm,
            symptomsStatus: .present,
            numberOfVoltageMeasurements: Self.validPoints.count,
            averageHeartRate: nil,
            samplingFrequency: HKQuantity(unit: .hertz(), doubleValue: 500)
        )
        let record = HealthKitFHIRExporter.Record.electrocardiogram(
            try StoredSampleFixtures.electrocardiogram(facts: facts, reading: reading),
            voltages: try Self.validPoints.map { point in
                try StoredSampleFixtures.voltageMeasurement(offset: point.offset, millivolts: point.millivolts)
            },
            symptoms: [symptom(.dizziness)]
        )
        let set = try await ExporterFixtures.export(record)
        let symptomWarnings = [
            ExchangeGraphRule.mobileOmissionSourceOffset.diagnostic(at: "Observation.effectivePeriod.start"),
            ExchangeGraphRule.mobileOmissionSourceOffset.diagnostic(at: "Observation.effectivePeriod.end")
        ]
        #expect(set.primary.warnings.isEmpty)
        #expect(try AssemblyFixtures.conversions(record).first?.withheldMetadataKeys.isEmpty == true)
        #expect(set.companions.map(\.warnings) == [symptomWarnings])
        #expect(set.warnings == symptomWarnings)
    }

    /// Each symptom is a source record of its own, so it converts to a record of its own beside the ECG's.
    @Test("Each correlated symptom converts to its own record")
    func symptomRecordsAreTheirOwn() async throws {
        let chest = try GoldenCase.symptom(uuid: GoldenFixtures.uuid(0xD1))
        let fatigue = try GoldenCase.symptom(uuid: GoldenFixtures.uuid(0xD2), type: .fatigue)
        let pair = try GoldenCase.electrocardiogramRecord(uuid: 0xD0, symptoms: [chest, fatigue])
        let set = try await ExporterFixtures.export(ExporterFixtures.electrocardiogram(pair, symptoms: [chest, fatigue]))
        #expect(set.companions.count == 2)
        let records = set.all.map(\.record.sourceRecord)
        #expect(Set(records).count == records.count)
    }

    /// A present ECG whose symptoms the caller states as unreadable states them as unknown: one member with only the
    /// data-absent reason, no symptom record, and the exchange graph admits that member on the HealthKit ECG alone. A
    /// present ECG passed without samples, as by a caller that skipped the fetch, is refused.
    @Test("A present ECG whose symptoms could not be read states them as unknown")
    func unreadableSymptoms() async throws {
        let record = try GoldenCase.electrocardiogramRecord(uuid: 0xD3, symptoms: [], symptomsStatus: .present)
        let set = try await ExporterFixtures.export(ExporterFixtures.electrocardiogram(record, symptoms: .unreadable))
        #expect(set.companions.isEmpty)
        let members = try #require(set.observation.hasMember)
        try #require(members.count == 1)
        let reason = Extension(url: "http://hl7.org/fhir/StructureDefinition/data-absent-reason", value: .code("unknown"))
        #expect(members[0] == Reference(extension: [reason]))
        #expect(set.observation.extension?.contains {
            $0.url == Canonicals.healthKitECGSymptomsStatusExtension && $0.value == .code("present")
        } == true)

        let none = try GoldenCase.electrocardiogramRecord(uuid: 0xD4, symptoms: [])
        #expect(try await ExporterFixtures.export(ExporterFixtures.electrocardiogram(none, symptoms: [])).observation.hasMember == nil)
        await #expect(throws: HealthKitConversionError.ecgEvidence(.symptomsRequired)) {
            try await ExporterFixtures.export(ExporterFixtures.electrocardiogram(record, symptoms: []))
        }
    }

    /// The exchange graph admits a member without a target only as the unknown symptoms of a HealthKit ECG waveform.
    @Test("A data-absent member is refused on another Observation, with a reason other than unknown, and beside other members")
    func dataAbsentMemberOutsideTheECGCaseIsRefused() async throws {
        let record = try GoldenCase.electrocardiogramRecord(uuid: 0xD6, symptoms: [], symptomsStatus: .present)
        let graph = try await ExporterFixtures.export(ExporterFixtures.electrocardiogram(record, symptoms: .unreadable)).primary.graph

        /// Validates the graph after `change` replaced the `hasMember` of the waveform or of the average heart rate.
        func validate(waveform: Bool, _ change: (_ members: [[String: Any]]) -> [[String: Any]]) throws {
            var root = try #require(try JSONSerialization.jsonObject(with: graph.json) as? [String: Any])
            var entries = try #require(root["entry"] as? [[String: Any]])
            let resources = entries.map { $0["resource"] as? [String: Any] ?? [:] }
            let waveformMembers = try #require(resources.lazy.compactMap { $0["hasMember"] as? [[String: Any]] }.first)
            let index = try #require(resources.firstIndex {
                $0["resourceType"] as? String == "Observation" && ($0["component"] != nil) == waveform
            })
            var resource = resources[index]
            resource["hasMember"] = change(waveformMembers)
            entries[index]["resource"] = resource
            root["entry"] = entries
            _ = try ExchangeGraph(validating: JSONSerialization.data(withJSONObject: root), kind: graph.kind)
        }

        try validate(waveform: true) { $0 }
        let otherReason = #expect(throws: ExchangeGraphError.self) {
            try validate(waveform: true) { members in
                members.map { member in
                    var member = member
                    member["extension"] = (member["extension"] as? [[String: Any]])?.map { $0.merging(["valueCode": "masked"]) { $1 } }
                    return member
                }
            }
        }
        let otherObservation = #expect(throws: ExchangeGraphError.self) {
            try validate(waveform: false) { $0 }
        }
        let twoUnknown = #expect(throws: ExchangeGraphError.self) {
            try validate(waveform: true) { $0 + $0 }
        }
        let besideAMember = #expect(throws: ExchangeGraphError.self) {
            try validate(waveform: true) { $0 + [["identifier": ["system": "urn:ietf:rfc:3986", "value": "urn:uuid:\(UUID())"]]] }
        }
        for error in [otherReason, otherObservation, twoUnknown, besideAMember] {
            #expect(error?.diagnostic.code == ExchangeGraphRule.mobileExchangeReferenceShape.rawValue)
        }
    }

    @Test("The exchange graph admits a data-absent member only where the reference policy names the path and profile")
    func dataAbsentMembersOnlyOnTheECG() throws {
        let unknown = Reference(dataAbsent: HealthKitElectrocardiogramClaim.unreadableSymptomsReason)
        let policy = try #require(ExchangeContract.dataAbsentReferences.first)
        #expect(policy.admits(unknown, profiles: HealthKitContract.electrocardiogramProfiles))
        #expect(!policy.admits(unknown, profiles: [Profile.healthkitObservation]))
        let declined = Reference(dataAbsent: DataAbsentReasonContract(extensionURL: policy.extensionURL, code: "asked-declined"))
        #expect(!policy.admits(declined, profiles: HealthKitContract.electrocardiogramProfiles))
        let reasons = unknown.extension ?? []
        for variant in [
            Reference(extension: reasons, type: "Observation"),
            Reference(display: "Unknown", extension: reasons),
            Reference(extension: reasons + reasons)
        ] {
            #expect(!policy.admits(variant, profiles: HealthKitContract.electrocardiogramProfiles))
        }
    }

    private func symptom(_ type: HKCategoryTypeIdentifier) -> HKCategorySample {
        HKCategorySample(
            type: HKCategoryType(type),
            value: HKCategoryValueSeverity.moderate.rawValue,
            start: Date(timeIntervalSince1970: 1_787_148_600),
            end: Date(timeIntervalSince1970: 1_787_148_612)
        )
    }

    @Test(arguments: [
        ("America/Los_Angeles", "2025-11-02T09:05:00Z"),
        ("Europe/Berlin", "2025-10-26T01:30:00Z")
    ])
    func ecgTimestampsInTheRepeatedDSTHourKeepTheirInstant(_ zoneName: String, _ instantText: String) throws {
        let zone = try #require(TimeZone(identifier: zoneName))
        let instant = try #require(ISO8601DateFormatter().date(from: instantText))
        let dateTime = try HealthKitEffectiveTime.exactDateTime(instant, offset: 0.25, zone: zone)
        let decoded = try JSONDecoder().decode(DateTime.self, from: JSONEncoder().encode(dateTime))
        #expect(try decoded.asNSDate() == instant.addingTimeInterval(0.25))
    }
}

#endif
