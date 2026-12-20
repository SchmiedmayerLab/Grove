//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit) && !os(watchOS)

import Foundation
import GroveFHIRContract
public import HealthKit


@available(iOS 18, macOS 15, *)
extension HealthKitRecordingFile {
    /// Stages a clinical record's provider-issued FHIR resource, byte for byte, under its release's media type.
    ///
    /// The record is admitted as its export would admit it: one JSON resource of a FHIR release the guide admits. Its
    /// sample dates state when HealthKit downloaded the record, which the record's conversion Provenance states as its
    /// source document time; no element of the document states them.
    ///
    /// The file recording carries only the resource, none of the files HealthKit stores with the record, so a record with
    /// files is refused as ``RecordingError/clinicalRecordHasAttachments``: stage it with
    /// ``clinicalRecordResource(_:relativePath:maximumByteCount:)`` and export it as
    /// ``HealthKitFHIRExporter/Record/clinicalRecord(_:attachments:)`` instead. A failure to list the record's files throws.
    ///
    /// - Parameters:
    ///   - record: The clinical record.
    ///   - healthStore: The store that holds the record, whose attachment store lists the record's files.
    ///   - relativePath: The relative path the attachment URL states.
    ///   - maximumByteCount: The most bytes the resource may take, between 1 and `Int32.max`.
    @concurrent
    public static func clinicalRecord(
        _ record: HKClinicalRecord,
        from healthStore: HKHealthStore,
        relativePath: String,
        maximumByteCount: Int
    ) async throws -> Self {
        try await clinicalRecord(record, relativePath: relativePath, maximumByteCount: maximumByteCount) {
            try await HKAttachmentStore(healthStore: healthStore).attachments(for: record).count
        }
    }

    /// Stages a clinical record as ``clinicalRecord(_:from:relativePath:maximumByteCount:)`` does, counting the record's
    /// files with `attachmentCount`.
    @concurrent
    static func clinicalRecord(
        _ record: HKClinicalRecord,
        relativePath: String,
        maximumByteCount: Int,
        attachmentCount: @Sendable () async throws -> Int
    ) async throws -> Self {
        let document = try clinicalDocument(of: record, relativePath: relativePath)
        guard try await attachmentCount() == 0 else {
            throw RecordingError.clinicalRecordHasAttachments
        }
        return try resource(of: record, document: document, relativePath: relativePath, maximumByteCount: maximumByteCount)
    }

    /// Stages a clinical record's provider-issued FHIR resource, as ``clinicalRecord(_:from:relativePath:maximumByteCount:)``
    /// does, for export with the files HealthKit stores with the record.
    ///
    /// Export it only as ``HealthKitFHIRExporter/Record/clinicalRecord(_:attachments:)``, with the record's files: its
    /// clinical-record document references the file exactly as the record's file recording does, so the resource travels
    /// with the same byte limit, whatever the record's files. Exported as a file recording, it is refused.
    ///
    /// - Parameters:
    ///   - record: The clinical record.
    ///   - relativePath: The relative path the attachment URL states.
    ///   - maximumByteCount: The most bytes the resource may take, between 1 and `Int32.max`.
    @concurrent
    public static func clinicalRecordResource(_ record: HKClinicalRecord, relativePath: String, maximumByteCount: Int) async throws -> Self {
        let document = try clinicalDocument(of: record, relativePath: relativePath)
        return try resource(
            of: record,
            document: document,
            relativePath: relativePath,
            maximumByteCount: maximumByteCount,
            exportsWithAttachments: true
        )
    }

    /// Stages a CDA document's bytes unchanged, under the title the document states, else the plan's.
    ///
    /// Only a document HealthKit returned with its data has bytes; GroveHealthKit's `HealthKit.readCDADocument(_:)`
    /// reads them. The sample dates are the `effectiveTime` the document states, which HealthKit stores in place of the
    /// dates the creating app supplied. The record's conversion Provenance states them as its source document time; no
    /// element of the FHIR document does.
    ///
    /// - Parameters:
    ///   - sample: The CDA document sample, with its data.
    ///   - relativePath: The relative path the attachment URL states.
    ///   - maximumByteCount: The most bytes the document may take, between 1 and `Int32.max`.
    @concurrent
    public static func cdaDocument(_ sample: HKCDADocumentSample, relativePath: String, maximumByteCount: Int) async throws -> Self {
        let document = try clinicalDocument(of: sample, relativePath: relativePath)
        let payload = try document.payload(sample)
        let file = try RecordingFile.stage(data: payload.data, maximumByteCount: maximumByteCount)
        return try Self(file: file, relativePath: relativePath, document: document, sample: sample, title: payload.title)
    }

    /// `record`'s resource staged byte for byte under `document`'s release media type.
    private static func resource(
        of record: HKClinicalRecord,
        document: DocumentPlan,
        relativePath: String,
        maximumByteCount: Int,
        exportsWithAttachments: Bool = false
    ) throws -> Self {
        let payload = try document.payload(record)
        let file = try RecordingFile.stage(data: payload.data, maximumByteCount: maximumByteCount)
        return try Self(
            file: file,
            relativePath: relativePath,
            document: document,
            sample: record,
            contentType: payload.contentType,
            exportsWithAttachments: exportsWithAttachments
        )
    }

    /// The clinical document plan of `sample`'s type, after checking the attachment path.
    private static func clinicalDocument(of sample: HKSample, relativePath: String) throws -> DocumentPlan {
        guard isRelativeAttachmentPath(relativePath) else {
            throw RecordingError.invalidRelativePath
        }
        guard let plan = HealthKitContentPlan.plan(for: sample) else {
            throw HealthKitConversionError.unregisteredSourceType(sample.sampleType.identifier)
        }
        return try plan.clinicalDocument()
    }
}

#endif
