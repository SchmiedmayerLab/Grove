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
    /// The file recording carries only the resource, none of the files HealthKit stores with the record. Stage only a
    /// record without files; export a record with files as ``HealthKitFHIRExporter/Record/clinicalRecord(_:attachments:)``.
    ///
    /// - Parameters:
    ///   - record: The clinical record.
    ///   - relativePath: The relative path the attachment URL states.
    ///   - maximumByteCount: The most bytes the resource may take, between 1 and `Int32.max`.
    @concurrent
    public static func clinicalRecord(_ record: HKClinicalRecord, relativePath: String, maximumByteCount: Int) async throws -> Self {
        let document = try clinicalDocument(of: record, relativePath: relativePath)
        let payload = try document.payload(record)
        let file = try RecordingFile.stage(data: payload.data, maximumByteCount: maximumByteCount)
        return try Self(file: file, relativePath: relativePath, document: document, sample: record, contentType: payload.contentType)
    }

    /// Stages a CDA document's bytes unchanged, under the title the document states, else the plan's.
    ///
    /// Only a document HealthKit returned with its data has bytes; GroveHealthKit's `HealthKit.readCDADocument(_:)`
    /// reads them. The sample dates are the ones the creating app supplied for the document, which the record's
    /// conversion Provenance states as its source document time; no element of the document states them.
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
