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


/// Clinical records and CDA documents staged as file recordings: the bytes unchanged, the attachment referencing them,
/// and the same admission, title and media type as the inline document.
@Suite
struct HealthKitClinicalRecordingFileTests {
    /// A staged recording and what its document must state.
    private struct Staged {
        let recording: HealthKitRecordingFile
        let bytes: Data
        let sample: HKSample
        let title: String
        let contentType: String
    }

    private static let resource = Data(#"{"resourceType":"Observation","id":"a1c","status":"final"}"#.utf8)
    private static let cda = Data(GoldenCase.clinicalDocumentXML.utf8)

    private static func clinicalRecord(_ version: HKFHIRVersion = .primaryR4(), resource: Data? = resource) throws -> HKClinicalRecord {
        try StoredSampleFixtures.clinicalRecord(
            HKClinicalType(.labResultRecord),
            fhirVersion: version,
            resource: resource,
            facts: GoldenCase.seriesFacts(uuid: 0xD1, duration: 60)
        )
    }

    private static func cdaDocument(_ document: Data? = cda, title: String = "Grove Golden Summary") throws -> HKCDADocumentSample {
        try StoredSampleFixtures.cdaDocument(title: title, document: document, facts: GoldenCase.seriesFacts(uuid: 0xD2, duration: 60))
    }

    private static func bytes(_ file: RecordingFile) throws -> Data {
        var data = Data()
        try file.readChunks { data.append($0) }
        return data
    }

    @Test("A clinical record's resource and a CDA document's bytes are staged unchanged and referenced by the document")
    func stagedAndReferenced() async throws {
        let record = try Self.clinicalRecord()
        let cda = try Self.cdaDocument()
        let cases = [
            Staged(
                recording: try await HealthKitRecordingFile.clinicalRecord(record, relativePath: "documents/a1c.json", maximumByteCount: 4_096) { 0 },
                bytes: Self.resource,
                sample: record,
                title: "Lab Result Record",
                contentType: "application/fhir+json; fhirVersion=4.0"
            ),
            Staged(
                recording: try await HealthKitRecordingFile.cdaDocument(cda, relativePath: "documents/summary.xml", maximumByteCount: 1_000_000),
                bytes: Self.cda,
                sample: cda,
                title: "Grove Golden Summary",
                contentType: "application/hl7-cda+xml"
            )
        ]
        #expect(cases.map(\.recording.format) == [.providerIssuedFHIRJSON, .cdaDocument])
        for staged in cases {
            let (recording, bytes, title, contentType) = (staged.recording, staged.bytes, staged.title, staged.contentType)
            #expect(try Self.bytes(recording.file) == bytes)
            let inline = try await ExporterFixtures.export(staged.sample)
            let file = try await ExporterFixtures.export(.fileRecording(recording))
            let attachment = try #require(file.document.content.first?.attachment)
            #expect(attachment.data == nil)
            #expect(attachment.url?.value?.url.absoluteString == recording.relativePath)
            #expect(attachment.title?.value?.string == title)
            #expect(attachment.contentType?.value?.string == contentType)
            #expect(attachment.size?.value?.integer == Int32(bytes.count))
            #expect(attachment.hash == inline.document.content.first?.attachment.hash)
            #expect(attachment.title == inline.document.content.first?.attachment.title)
            #expect(attachment.contentType == inline.document.content.first?.attachment.contentType)
            #expect(file.document.context?.period == nil)
            #expect(file.identifiers.sourceRecord == inline.identifiers.sourceRecord)
            #expect(file.provenance.entity?.first?.extension == inline.provenance.entity?.first?.extension)
        }
    }

    @Test("A clinical record or CDA document the inline export refuses is refused when staged")
    func refusals() async throws {
        await #expect(throws: HealthKitConversionError.clinicalRecord(.empty)) {
            try await HealthKitRecordingFile.clinicalRecord(try Self.clinicalRecord(resource: nil), relativePath: "a.json", maximumByteCount: 10) { 0 }
        }
        await #expect(throws: HealthKitConversionError.clinicalRecord(.undecodable)) {
            let record = try Self.clinicalRecord(resource: Data("[]".utf8))
            return try await HealthKitRecordingFile.clinicalRecord(record, relativePath: "a.json", maximumByteCount: 10) { 0 }
        }
        await #expect(throws: HealthKitConversionError.clinicalRecord(.empty)) {
            try await HealthKitRecordingFile.cdaDocument(try Self.cdaDocument(nil), relativePath: "a.xml", maximumByteCount: 10)
        }
        await #expect(throws: RecordingFile.FileError.byteLimitExceeded) {
            let record = try Self.clinicalRecord()
            return try await HealthKitRecordingFile.clinicalRecord(record, relativePath: "a.json", maximumByteCount: Self.resource.count - 1) { 0 }
        }
        await #expect(throws: RecordingFile.FileError.invalidByteLimit) {
            try await HealthKitRecordingFile.cdaDocument(try Self.cdaDocument(), relativePath: "a.xml", maximumByteCount: 0)
        }
        for path in ["", "/documents/a.json", "documents/../a.json", "a.json?b", "a%20b.json"] {
            await #expect(throws: HealthKitRecordingFile.RecordingError.invalidRelativePath) {
                try await HealthKitRecordingFile.clinicalRecord(try Self.clinicalRecord(), relativePath: path, maximumByteCount: 4_096) { 0 }
            }
        }
    }

    @Test("A clinical record HealthKit stores files with is refused as a file recording, and one without files is staged")
    func attachmentsRefuseStaging() async throws {
        let record = try Self.clinicalRecord()
        await #expect(throws: HealthKitRecordingFile.RecordingError.clinicalRecordHasAttachments) {
            try await HealthKitRecordingFile.clinicalRecord(record, relativePath: "a.json", maximumByteCount: 4_096) { 1 }
        }
        await #expect(throws: CancellationError.self) {
            try await HealthKitRecordingFile.clinicalRecord(record, relativePath: "a.json", maximumByteCount: 4_096) {
                throw CancellationError()
            }
        }
        let staged = try await HealthKitRecordingFile.clinicalRecord(record, relativePath: "a.json", maximumByteCount: 4_096) { 0 }
        #expect(try Self.bytes(staged.file) == Self.resource)
    }

    @Test("A resource staged for export with its files is exported only as a clinical record with files")
    func resourceExportsOnlyWithFiles() async throws {
        let record = try Self.clinicalRecord()
        let resource = try await HealthKitRecordingFile.clinicalRecordResource(record, relativePath: "a.json", maximumByteCount: 4_096)
        #expect(try Self.bytes(resource.file) == Self.resource)
        let fileRecording = try await HealthKitRecordingFile.clinicalRecord(record, relativePath: "a.json", maximumByteCount: 4_096) { 0 }
        let cda = try await HealthKitRecordingFile.cdaDocument(try Self.cdaDocument(), relativePath: "a.xml", maximumByteCount: 1_000_000)
        let exporter = try ExporterFixtures.exporter()
        let records: [HealthKitFHIRExporter.Record] = [
            .clinicalRecord(resource, attachments: []),
            .fileRecording(resource),
            .clinicalRecord(fileRecording, attachments: []),
            .clinicalRecord(cda, attachments: [])
        ]
        var refused: [Bool] = []
        for record in records {
            let exports = try await ExporterFixtures.collect(exporter, [record])
            #expect(exports.count == 1)
            guard case .refused(let error)? = exports.first?.outcome else {
                refused.append(false)
                continue
            }
            #expect(error == .invalidValue(.labResultRecord, .shapeInvalid) || error == .invalidValue(.cda, .shapeInvalid))
            refused.append(true)
        }
        #expect(refused == [false, true, true, true])
    }

    @Test("A CDA document without a title is staged under the plan's title")
    func untitledDocument() async throws {
        let document = try Self.cdaDocument(title: "  ")
        let recording = try await HealthKitRecordingFile.cdaDocument(document, relativePath: "a.xml", maximumByteCount: 1_000_000)
        #expect(recording.title == "Clinical document")
    }
}

#endif
