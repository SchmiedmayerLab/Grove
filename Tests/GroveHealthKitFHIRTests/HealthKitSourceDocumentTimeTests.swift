//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit) && !os(watchOS)

import Foundation
@testable import GroveFHIRContract
@testable import GroveHealthKitFHIR
import HealthKit
import ModelsR4
import Testing


/// The source document time of clinical records and CDA documents: on the conversion Provenance's source entity, with
/// a clinical record's time zone on both endpoints, and nowhere else in the record.
@Suite
struct HealthKitSourceDocumentTimeTests {
    private struct SourceDocumentTimeMissing: Error {}

    private static let resource = Data(#"{"resourceType":"Observation","id":"a1c","status":"final"}"#.utf8)

    private static let start = GoldenFixtures.sampleStart.addingTimeInterval(0.2505)
    private static let end = GoldenFixtures.sampleStart.addingTimeInterval(90)
    /// Dates no FHIR Period states: the end before the start, and an instant after the year 9999 in every time zone.
    private static let unstatablePeriods = [(end, start), (start, Date(timeIntervalSince1970: 253_402_387_200))]

    private static func facts(
        _ ordinal: UInt8,
        start: Date = start,
        end: Date = end,
        metadata: [String: any Sendable]
    ) -> StoredSampleFixtures.SampleFacts {
        StoredSampleFixtures.SampleFacts(
            uuid: GoldenFixtures.uuid(ordinal),
            start: start,
            end: end,
            device: nil,
            metadata: metadata.isEmpty ? nil : metadata,
            writer: GoldenFixtures.foreignWriter
        )
    }

    private static func clinicalRecord(
        start: Date = start,
        end: Date = end,
        metadata: [String: any Sendable] = GoldenFixtures.timeZoneMetadata
    ) throws -> HKClinicalRecord {
        try StoredSampleFixtures.clinicalRecord(
            HKClinicalType(.labResultRecord),
            fhirVersion: .primaryR4(),
            resource: resource,
            facts: facts(0xC1, start: start, end: end, metadata: metadata)
        )
    }

    private static func cdaDocument(
        start: Date = start,
        end: Date = end,
        metadata: [String: any Sendable] = GoldenFixtures.timeZoneMetadata
    ) throws -> HKCDADocumentSample {
        try StoredSampleFixtures.cdaDocument(
            title: "Grove Golden Summary",
            document: Data(GoldenCase.clinicalDocumentXML.utf8),
            facts: facts(0xC2, start: start, end: end, metadata: metadata)
        )
    }

    /// The source document time extensions of the record's conversion Provenance source entity.
    private static func sourceDocumentTimes(_ record: ExportedRecord) throws -> [Extension] {
        let source = try #require(record.provenance.entity?.first { $0.role.value == .source })
        return (source.extension ?? []).filter { $0.url == HealthKitSourceDocumentTime.extensionURL }
    }

    private static func dateTime(_ value: FHIRPrimitive<DateTime>?) -> (lexeme: String?, zones: [String]) {
        let zones = (value?.extension ?? []).compactMap { zone -> String? in
            guard zone.url == Canonicals.timezone, case .code(let code) = zone.value else {
                return nil
            }
            return code.value?.string
        }
        return (value?.value?.description, zones)
    }

    /// The basis and period the record's one source document time states.
    private static func sourceDocumentTime(_ record: ExportedRecord) throws -> (basis: String?, period: Period) {
        let times = try sourceDocumentTimes(record)
        try #require(times.count == 1)
        let members = try #require(times[0].extension)
        #expect(members.map { $0.url.value?.url.absoluteString } == ["basis", "period"])
        guard case .code(let basis)? = members.first?.value, case .period(let period)? = members.last?.value else {
            throw SourceDocumentTimeMissing()
        }
        return (basis.value?.string, period)
    }

    private static func documentText(_ record: ExportedRecord) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(record.document), as: UTF8.self)
    }

    /// The time zone the document preserves as source metadata.
    private static func metadataTimeZones(_ record: ExportedRecord) throws -> Int {
        let containers = (record.document.extension ?? []).filter { $0.url.value?.url.absoluteString == HealthKitContract.metadataExtensionURL }
        return try containers.count { String(decoding: try JSONEncoder().encode($0), as: UTF8.self).contains(HKMetadataKeyTimeZone) }
    }

    @Test("A clinical record states when HealthKit downloaded it, with the time zone on both endpoints")
    func clinicalRecordTime() async throws {
        let record = try await ExporterFixtures.export(try Self.clinicalRecord())
        let (basis, period) = try Self.sourceDocumentTime(record)
        #expect(basis == "clinical-record-download")
        // Half-even milliseconds: .2505 rounds to .250.
        #expect(Self.dateTime(period.start) == ("2026-08-17T15:30:00.250-07:00", ["America/Los_Angeles"]))
        #expect(Self.dateTime(period.end) == ("2026-08-17T15:31:30-07:00", ["America/Los_Angeles"]))
        // The dates describe the source document, so the document itself states none of them, and the time zone is
        // not repeated in source metadata or withheld.
        #expect(record.document.context?.period == nil)
        #expect(record.document.date == FHIRPrimitive(try ExchangeInstant.fhirInstant(GoldenFixtures.conversionInstant)))
        #expect(try Self.metadataTimeZones(record) == 0)
        #expect(record.warnings.isEmpty)
    }

    /// HealthKit takes a CDA document's dates from the document, so the zone of the app that created the sample does not
    /// describe them, whether or not it can be read.
    @Test("A CDA document states its time in UTC and keeps the app's time zone as metadata", arguments: ["America/Los_Angeles", "Mars/Olympus"])
    func cdaDocumentTime(zone: String) async throws {
        let record = try await ExporterFixtures.export(try Self.cdaDocument(metadata: [HKMetadataKeyTimeZone: zone]))
        let (basis, period) = try Self.sourceDocumentTime(record)
        #expect(basis == "cda-document-effective-time")
        #expect(Self.dateTime(period.start) == ("2026-08-17T22:30:00.250Z", []))
        #expect(Self.dateTime(period.end) == ("2026-08-17T22:31:30Z", []))
        #expect(record.document.context?.period == nil)
        #expect(try Self.metadataTimeZones(record) == 1)
        #expect(record.warnings.isEmpty)
    }

    /// What HealthKit's own initializer stores, not a sample whose dates a test restated: the document's `effectiveTime`
    /// in place of the app's dates, read as UTC without an offset, and the app's dates only when there is none to read.
    @Test("HealthKit replaces the app's dates with the time the document states", arguments: [
        (#"value="20260817153000""#, "2026-08-17T15:30:00Z", "2026-08-17T15:30:00Z"),
        (#"value="20260817153000-0700""#, "2026-08-17T22:30:00Z", "2026-08-17T22:30:00Z"),
        (#"value="20260817""#, "2026-08-17T00:00:00Z", "2026-08-17T00:00:00Z"),
        (#"nullFlavor="UNK""#, "2026-08-20T22:30:00Z", "2026-08-20T22:31:00Z")
    ])
    func theDocumentsOwnTime(effectiveTime: String, start: String, end: String) async throws {
        let stated = #"<effectiveTime value="20260817153000"/>"#
        try #require(GoldenCase.clinicalDocumentXML.contains(stated))
        let appStart = GoldenFixtures.sampleStart.addingTimeInterval(3 * 86_400)
        let document = try HKCDADocumentSample.validated(
            data: Data(GoldenCase.clinicalDocumentXML.replacingOccurrences(of: stated, with: "<effectiveTime \(effectiveTime)/>").utf8),
            start: appStart,
            end: appStart.addingTimeInterval(60),
            metadata: GoldenFixtures.timeZoneMetadata
        )
        let stored = try StoredSampleFixtures.stored(document, uuid: GoldenFixtures.uuid(0xC4), writer: GoldenFixtures.foreignWriter)
        let (_, period) = try Self.sourceDocumentTime(try await ExporterFixtures.export(stored))
        #expect(Self.dateTime(period.start) == (start, []))
        #expect(Self.dateTime(period.end) == (end, []))
    }

    @Test("A clinical record without a time zone states its period in UTC without a timezone extension")
    func withoutTimeZone() async throws {
        let record = try await ExporterFixtures.export(try Self.clinicalRecord(metadata: [:]))
        let times = try Self.sourceDocumentTimes(record)
        guard case .period(let period)? = times.first?.extension?.last?.value else {
            Issue.record("The source document time states a period")
            return
        }
        #expect(Self.dateTime(period.start) == ("2026-08-17T22:30:00.250Z", []))
        #expect(Self.dateTime(period.end) == ("2026-08-17T22:31:30Z", []))
    }

    /// The download time is provenance of the record, so a zone it cannot be stated in must not cost the record.
    @Test("A clinical record with an unreadable time zone states its period in UTC and keeps the zone as metadata")
    func unreadableTimeZone() async throws {
        let record = try await ExporterFixtures.export(try Self.clinicalRecord(metadata: [HKMetadataKeyTimeZone: "Mars/Olympus"]))
        let (basis, period) = try Self.sourceDocumentTime(record)
        #expect(basis == "clinical-record-download")
        #expect(Self.dateTime(period.start) == ("2026-08-17T22:30:00.250Z", []))
        #expect(Self.dateTime(period.end) == ("2026-08-17T22:31:30Z", []))
        #expect(try Self.metadataTimeZones(record) == 1)
        #expect(try Self.documentText(record).contains("Mars/Olympus"))
        #expect(record.warnings.isEmpty)
    }

    /// Los Angeles kept local mean time until 1883, an offset with seconds that no FHIR date-time states.
    @Test("A clinical record whose time zone has no statable offset states its period in UTC and keeps the zone as metadata")
    func unstatableOffset() async throws {
        let start = Date(timeIntervalSince1970: -3_000_000_000)
        let record = try await ExporterFixtures.export(try Self.clinicalRecord(start: start, end: start.addingTimeInterval(90)))
        let (_, period) = try Self.sourceDocumentTime(record)
        #expect(Self.dateTime(period.start) == ("1874-12-07T18:40:00Z", []))
        #expect(Self.dateTime(period.end) == ("1874-12-07T18:41:30Z", []))
        #expect(try Self.metadataTimeZones(record) == 1)
        #expect(record.warnings.isEmpty)
    }

    @Test("A document whose dates no period states exports without a source document time", arguments: unstatablePeriods)
    func unstatablePeriod(start: Date, end: Date) async throws {
        let samples: [HKSample] = [try Self.clinicalRecord(start: start, end: end), try Self.cdaDocument(start: start, end: end)]
        for sample in samples {
            let record = try await ExporterFixtures.export(sample)
            #expect(try Self.sourceDocumentTimes(record).isEmpty)
            #expect(record.document.context?.period == nil)
            #expect(try Self.metadataTimeZones(record) == 1)
            #expect(try Self.documentText(record).contains("America/Los_Angeles"))
            #expect(record.warnings.isEmpty)
        }
    }

    @Test("Only clinical records and CDA documents state a source document time")
    func otherSamples() async throws {
        let record = try await ExporterFixtures.export(try GoldenFixtures.heartRate(uuid: GoldenFixtures.uuid(0xC3)))
        #expect(try Self.sourceDocumentTimes(record).isEmpty)
        // The assembly picks the basis by the sample's class, which the guide names.
        #expect(HealthKitSourceDocumentTime.Basis.clinicalRecordDownload.sourceClass == String(describing: HKClinicalRecord.self))
        #expect(HealthKitSourceDocumentTime.Basis.cdaDocumentEffectiveTime.sourceClass == String(describing: HKCDADocumentSample.self))
    }
}

#endif
