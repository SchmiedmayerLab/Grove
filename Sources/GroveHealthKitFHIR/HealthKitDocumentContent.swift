//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import CoreLocation
import Foundation
import GroveFHIRContract
import HealthKit
import ModelsR4
import UniformTypeIdentifiers


/// The parts of a source type's recording or clinical document that every document of the type shares, and the
/// builders that carry one record's bytes in it.
///
/// The bytes are carried exactly as HealthKit delivered them, or as the registry's column schema writes a series;
/// the guide: "Do not parse and reserialize, relabel, upgrade, downgrade, or otherwise rewrite those bytes."
@available(iOS 18, macOS 15, watchOS 11, *)
struct DocumentPlan: Sendable {
    /// The registered format of the carried bytes.
    let format: RegisteredRecordingFormat
    /// The DocumentReference before its content: status current, its profiles, its type and the source-type extension.
    let skeleton: DocumentReference
    /// The content's format coding.
    let formatCoding: Coding
    /// The attachment's title; a CDA document states its own and falls back to this one.
    let title: String

    /// The plan of documents of `format` claiming `profiles`, typed by `typeCoding`, else by their format.
    init(
        sourceType: HealthKitSourceType,
        format: RegisteredRecordingFormat,
        profiles: [FHIRPrimitive<Canonical>],
        typeCoding: Coding? = nil,
        title: String
    ) {
        let formatCoding = Coding(format.rawValue, system: RegisteredRecordingFormat.codeSystem)
        var skeleton = DocumentReference(
            content: [],
            meta: Meta(profile: profiles),
            status: FHIRPrimitive(.current),
            type: CodeableConcept(coding: [typeCoding ?? formatCoding])
        )
        skeleton.extension = [sourceType.lineage]
        self.format = format
        self.skeleton = skeleton
        self.formatCoding = formatCoding
        self.title = title
    }

    /// CoreLocation reports an unavailable reading as a negative value; the registry writes such a column empty
    /// rather than carrying a sentinel a reader would take for a measurement.
    private static func reported(_ value: Double) -> RecordingCSVWriter.Field {
        value < 0 ? .absent : .number(value)
    }

    static func locationFields(_ fix: CLLocation) -> [RecordingCSVWriter.Field] {
        [
            .timestamp(fix.timestamp),
            .number(fix.coordinate.latitude),
            .number(fix.coordinate.longitude),
            .number(fix.altitude),
            Self.reported(fix.horizontalAccuracy),
            Self.reported(fix.verticalAccuracy),
            Self.reported(fix.speed),
            Self.reported(fix.speedAccuracy),
            Self.reported(fix.course),
            Self.reported(fix.courseAccuracy)
        ]
    }

    static func heartbeatFields(_ beat: HealthKitFHIRExporter.Record.Heartbeat, start: TimeInterval) -> [RecordingCSVWriter.Field] {
        [.number(start + beat.timeSinceSeriesStart), .integer(beat.precededByGap ? 1 : 0)]
    }

    /// A heartbeat series' beats in the plan's format, the registry's `beat-interval-series` column schema: one row per
    /// beat, its instant in epoch seconds and whether a gap preceded it. A series without beats is refused.
    func beatIntervals(seriesStart: Date, heartbeats: [HealthKitFHIRExporter.Record.Heartbeat]) throws -> Data {
        guard !heartbeats.isEmpty else {
            throw HealthKitConversionError.ValueFailure.emptyRecordingSeries
        }
        var writer = try RecordingCSVWriter(format: format)
        // Composed in epoch seconds rather than by offsetting the start: `Date` counts from 2001, so offsetting one
        // and reading it back as epoch seconds rounds twice and moves the beat.
        let start = seriesStart.timeIntervalSince1970
        for beat in heartbeats {
            try writer.append(Self.heartbeatFields(beat, start: start))
        }
        return writer.data()
    }

    /// A workout route's fixes in the plan's format, the registry's `location-track-samples` column schema, one row
    /// per fix. A route without fixes is refused. A negative accuracy is an unavailable reading: its cell is empty,
    /// while the source's coordinates and row remain.
    func locationTrack(_ locations: [CLLocation]) throws -> Data {
        guard !locations.isEmpty else {
            throw HealthKitConversionError.ValueFailure.emptyRecordingSeries
        }
        var writer = try RecordingCSVWriter(format: format)
        for fix in locations {
            try writer.append(Self.locationFields(fix))
        }
        return writer.data()
    }

    /// The document of a heartbeat series or a workout route, carrying `recording`: what ``beatIntervals(seriesStart:heartbeats:)``
    /// or ``locationTrack(_:)`` serialized.
    func document(recording: Data) throws -> DocumentReference {
        try document(recording, title: title, contentType: format.registeredContentType)
    }

    /// References the complete immutable recording under the title and media type it was staged with, without
    /// embedding its bytes or rewriting its sample envelope.
    func document(recording: HealthKitRecordingFile) throws -> DocumentReference {
        guard recording.format == format, let size = Int32(exactly: recording.file.byteCount) else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        let attachment = Attachment(
            contentType: recording.contentType.asFHIRStringPrimitive(),
            hash: FHIRPrimitive(Base64Binary(with: recording.file.attachmentSHA1)),
            size: FHIRPrimitive(FHIRUnsignedInteger(size)),
            title: recording.title.asFHIRStringPrimitive(),
            url: FHIRPrimitive(FHIRURI(stringLiteral: recording.relativePath))
        )
        var document = skeleton
        document.content = [DocumentReferenceContent(attachment: attachment, format: formatCoding)]
        return document
    }

    /// The document carrying `payload` under `title`, with its SHA-1 hash and size.
    private func document(_ payload: Data, title: String, contentType: String?) throws(HealthKitConversionError.ValueFailure) -> DocumentReference {
        guard let size = Int32(exactly: payload.count) else {
            throw .recordingPayloadTooLarge(byteCount: payload.count)
        }
        let attachment = Attachment(
            contentType: contentType?.asFHIRStringPrimitive(),
            data: FHIRPrimitive(Base64Binary(with: payload)),
            hash: FHIRPrimitive(Base64Binary(with: payload.attachmentSHA1)),
            size: FHIRPrimitive(FHIRUnsignedInteger(size)),
            title: title.asFHIRStringPrimitive()
        )
        var document = skeleton
        document.content = [DocumentReferenceContent(attachment: attachment, format: formatCoding)]
        return document
    }
}


#if !os(watchOS)
@available(iOS 18, macOS 15, watchOS 11, *)
extension DocumentPlan {
    /// The release code of a FHIR release the guide may admit, or `nil` for any other.
    private static func releaseCode(_ release: HKFHIRRelease) -> String? {
        switch release {
        case .dstu2: "dstu2"
        case .r4: "r4"
        default: nil
        }
    }

    /// A clinical record's provider-issued FHIR resource and the media type of its release: one JSON resource of an
    /// admitted release. Grove never converts or claims conformance over it.
    func payload(_ record: HKClinicalRecord) throws(HealthKitConversionError) -> (data: Data, contentType: String) {
        guard let resource = record.fhirResource else {
            throw .clinicalRecord(.empty)
        }
        guard let release = Self.releaseCode(resource.fhirVersion.fhirRelease),
              let contentType = HealthKitContract.clinicalFHIRContentTypeByRelease[release],
              HealthKitContract.admittedClinicalFHIRReleaseCodes.contains(release) else {
            throw .clinicalRecord(.unsupportedRelease)
        }
        do {
            try FHIRJSONResourcePayload.validate(resource.data)
        } catch {
            throw .clinicalRecord(.undecodable)
        }
        return (resource.data, contentType)
    }

    /// The document carrying one file HealthKit stores with a clinical record of this plan's type, beside the record's
    /// clinical-record document: the same type and source type under the attachment profile, the media type the file
    /// declares, its bytes or their location with their size and SHA-1 hash, and its name and creation date.
    ///
    /// The assembly links it to the clinical-record document and states the same subject, date, author and studies, as it
    /// does on every document of one record. A file is never refused for its size; one that R4's `Attachment.size` cannot
    /// state is the exception, as for every recording.
    func attachmentDocument(_ attachment: HealthKitFHIRExporter.Record.ClinicalAttachment) throws -> DocumentReference {
        guard let format = RegisteredRecordingFormat(rawValue: HealthKitContract.clinicalAttachmentPayloadFormatCode) else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        let byteCount = attachment.payload.byteCount
        guard byteCount >= 0 else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        guard let size = Int32(exactly: byteCount) else {
            throw HealthKitConversionError.ValueFailure.recordingPayloadTooLarge(byteCount: byteCount)
        }
        var fhirAttachment = Attachment(
            contentType: format.statedContentType(declared: attachment.contentType.preferredMIMEType)?.asFHIRStringPrimitive(),
            creation: FHIRPrimitive(try ExchangeInstant.fhirDateTime(attachment.creationDate)),
            size: FHIRPrimitive(FHIRUnsignedInteger(size)),
            title: attachment.name.isEmpty ? nil : attachment.name.asFHIRStringPrimitive()
        )
        switch attachment.payload {
        case .inline(let data):
            fhirAttachment.data = FHIRPrimitive(Base64Binary(with: data))
            fhirAttachment.hash = FHIRPrimitive(Base64Binary(with: data.attachmentSHA1))
        case let .sidecar(path, _, sha1):
            // A SHA-1 digest is 20 bytes; anything else cannot be the digest of the file.
            guard !path.isEmpty, sha1.count == 20 else {
                throw HealthKitConversionError.ValueFailure.shapeInvalid
            }
            fhirAttachment.url = FHIRPrimitive(FHIRURI(stringLiteral: path))
            fhirAttachment.hash = FHIRPrimitive(Base64Binary(with: sha1))
        }
        var document = skeleton
        // An attachment claims the shared Clinical Records attachment profile beside its HealthKit one.
        document.meta = Meta(profile: [Profile.groveClinicalRecordAttachment, HealthKitContract.clinicalAttachmentProfile])
        document.content = [
            DocumentReferenceContent(
                attachment: fhirAttachment,
                format: Coding(format.rawValue, system: RegisteredRecordingFormat.codeSystem)
            )
        ]
        return document
    }

    /// A CDA document's bytes and the title it states, else the plan's. Only an `HKDocumentQuery` that asked for
    /// document data fills them in, so a sample from any other query is refused as empty.
    func payload(_ sample: HKCDADocumentSample) throws(HealthKitConversionError) -> (data: Data, title: String) {
        guard let document = sample.document, let data = document.documentData, !data.isEmpty else {
            throw .clinicalRecord(.empty)
        }
        let stated = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (data, stated.isEmpty ? title : stated)
    }

    /// The document carrying a clinical record's provider-issued FHIR resource, typed by its release's media type.
    func document(_ record: HKClinicalRecord) throws -> DocumentReference {
        let payload = try payload(record)
        return try document(payload.data, title: title, contentType: payload.contentType)
    }

    /// The document carrying a CDA document, under the title it states, else the plan's.
    func document(_ sample: HKCDADocumentSample) throws -> DocumentReference {
        let payload = try payload(sample)
        return try document(payload.data, title: payload.title, contentType: format.registeredContentType)
    }
}
#endif

#endif
