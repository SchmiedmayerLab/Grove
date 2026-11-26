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
/// the sample's time zone on both endpoints, and nowhere else in the record.
@Suite
struct HealthKitSourceDocumentTimeTests {
    private static let resource = Data(#"{"resourceType":"Observation","id":"a1c","status":"final"}"#.utf8)

    private static func facts(_ ordinal: UInt8, metadata: [String: any Sendable]) -> StoredSampleFixtures.SampleFacts {
        StoredSampleFixtures.SampleFacts(
            uuid: GoldenFixtures.uuid(ordinal),
            start: GoldenFixtures.sampleStart.addingTimeInterval(0.2505),
            end: GoldenFixtures.sampleStart.addingTimeInterval(90),
            device: nil,
            metadata: metadata.isEmpty ? nil : metadata,
            writer: GoldenFixtures.foreignWriter
        )
    }

    private static func clinicalRecord(metadata: [String: any Sendable] = GoldenFixtures.timeZoneMetadata) throws -> HKClinicalRecord {
        try StoredSampleFixtures.clinicalRecord(
            HKClinicalType(.labResultRecord),
            fhirVersion: .primaryR4(),
            resource: resource,
            facts: facts(0xC1, metadata: metadata)
        )
    }

    private static func cdaDocument(metadata: [String: any Sendable] = GoldenFixtures.timeZoneMetadata) throws -> HKCDADocumentSample {
        try StoredSampleFixtures.cdaDocument(
            title: "Grove Golden Summary",
            document: Data(GoldenCase.clinicalDocumentXML.utf8),
            facts: facts(0xC2, metadata: metadata)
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

    @Test("Each document class states its basis and its sample period with the time zone on both endpoints", arguments: [false, true])
    func basisAndPeriod(cda: Bool) async throws {
        let sample: HKSample = cda ? try Self.cdaDocument() : try Self.clinicalRecord()
        let record = try await ExporterFixtures.export(sample)
        let times = try Self.sourceDocumentTimes(record)
        try #require(times.count == 1)
        let members = try #require(times[0].extension)
        #expect(members.map { $0.url.value?.url.absoluteString } == ["basis", "period"])
        guard case .code(let basis) = members[0].value, case .period(let period) = members[1].value else {
            Issue.record("The source document time states a code basis and a period")
            return
        }
        #expect(basis.value?.string == (cda ? "cda-document-app-supplied" : "clinical-record-download"))
        // Half-even milliseconds: .2505 rounds to .250.
        #expect(Self.dateTime(period.start).lexeme == "2026-08-17T15:30:00.250-07:00")
        #expect(Self.dateTime(period.end).lexeme == "2026-08-17T15:31:30-07:00")
        #expect(Self.dateTime(period.start).zones == ["America/Los_Angeles"])
        #expect(Self.dateTime(period.end).zones == ["America/Los_Angeles"])
        // The dates describe the source document, so the document itself states none of them, and the time zone is
        // not repeated in source metadata or withheld.
        #expect(record.document.context?.period == nil)
        #expect(record.document.date == FHIRPrimitive(try ExchangeInstant.fhirInstant(GoldenFixtures.conversionInstant)))
        #expect(record.document.extension?.contains { $0.url.value?.url.absoluteString == HealthKitContract.metadataExtensionURL } != true)
        #expect(record.warnings.isEmpty)
    }

    @Test("A sample without a time zone states its period in UTC without a timezone extension")
    func withoutTimeZone() async throws {
        let record = try await ExporterFixtures.export(try Self.cdaDocument(metadata: [:]))
        let times = try Self.sourceDocumentTimes(record)
        guard case .period(let period)? = times.first?.extension?.last?.value else {
            Issue.record("The source document time states a period")
            return
        }
        #expect(Self.dateTime(period.start) == ("2026-08-17T22:30:00.250Z", []))
        #expect(Self.dateTime(period.end) == ("2026-08-17T22:31:30Z", []))
    }

    @Test("An unreadable time zone refuses the document as an Observation's would be")
    func unreadableTimeZone() async throws {
        let exports = try await ExporterFixtures.exports(.sample(try Self.clinicalRecord(metadata: [HKMetadataKeyTimeZone: "Mars/Olympus"])))
        guard case .refused(let reason)? = exports.first?.outcome else {
            Issue.record("expected a refusal")
            return
        }
        #expect(reason == .invalidValue(.labResultRecord, .unsupportedMetadataValue(.timeZone)))
    }

    @Test("Only clinical records and CDA documents state a source document time")
    func otherSamples() async throws {
        let record = try await ExporterFixtures.export(try GoldenFixtures.heartRate(uuid: GoldenFixtures.uuid(0xC3)))
        #expect(try Self.sourceDocumentTimes(record).isEmpty)
        // The assembly picks the basis by the sample's class, which the guide names.
        #expect(HealthKitSourceDocumentTime.Basis.clinicalRecordDownload.sourceClass == String(describing: HKClinicalRecord.self))
        #expect(HealthKitSourceDocumentTime.Basis.cdaDocumentAppSupplied.sourceClass == String(describing: HKCDADocumentSample.self))
    }
}

#endif
