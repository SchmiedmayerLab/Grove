//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

public import CoreLocation
public import Foundation
public import GroveFHIRContract
public import HealthKit


/// A complete workout route or heartbeat series, written into a recording file without retaining its samples or its
/// complete CSV in memory, or a clinical record's FHIR resource or a CDA document's bytes, staged unchanged.
///
/// Export one as ``HealthKitFHIRExporter/Record/fileRecording(_:)``: its document references the file instead of
/// embedding the bytes. The file is a temporary snapshot; copy it into durable storage before acknowledging collection.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct HealthKitRecordingFile: Sendable {
    /// Why a recording file could not be created.
    public enum RecordingError: Error, Equatable, Sendable {
        /// The attachment path is not a relative reference without empty or dot segments, a query, a fragment or a
        /// percent-encoded byte.
        case invalidRelativePath
        /// The sequence delivered another number of elements than the series sample states.
        case elementCountMismatch
        /// HealthKit stores files with the clinical record, which a file recording cannot carry. Stage the record's
        /// resource with ``HealthKitRecordingFile/clinicalRecordResource(_:relativePath:maximumByteCount:)`` and export it
        /// as ``HealthKitFHIRExporter/Record/clinicalRecord(_:attachments:)`` with its files instead.
        case clinicalRecordHasAttachments
    }

    /// The recording's bytes in the sample's registered format.
    public let file: RecordingFile
    /// The relative path the recording's attachment URL states.
    public let relativePath: String
    /// The registered format of the recording.
    public let format: RegisteredRecordingFormat
    /// The title the attachment states.
    let title: String
    /// The media type the attachment states.
    let contentType: String
    let sample: HKSample
    /// Whether this is a clinical record's resource staged for export with the record's files, which only
    /// ``HealthKitFHIRExporter/Record/clinicalRecord(_:attachments:)`` exports.
    let exportsWithAttachments: Bool

    /// Writes a workout route's locations as a location track.
    ///
    /// The sequence must deliver exactly the route's number of locations. A query error, cancellation, an invalid row or
    /// an exceeded byte limit throws instead of returning a partial recording.
    ///
    /// - Parameters:
    ///   - route: The workout route.
    ///   - locations: The route's locations, in order, as a demand-driven sequence.
    ///   - relativePath: The relative path the attachment URL states.
    ///   - maximumByteCount: The most bytes the recording may take, between 1 and `Int32.max`.
    @concurrent
    public static func workoutRoute(
        _ route: HKWorkoutRoute,
        locations: sending some AsyncSequence<CLLocation, any Error>,
        relativePath: String,
        maximumByteCount: Int
    ) async throws -> Self {
        try await recording(
            of: route,
            type: .workoutRoute,
            elements: locations,
            relativePath: relativePath,
            maximumByteCount: maximumByteCount,
            fields: DocumentPlan.locationFields
        )
    }

    /// Writes a heartbeat series' beats as a beat interval series.
    ///
    /// The sequence must deliver exactly the series' number of beats. A query error, cancellation, an invalid row or an
    /// exceeded byte limit throws instead of returning a partial recording.
    ///
    /// - Parameters:
    ///   - series: The heartbeat series.
    ///   - beats: The series' beats, in order, as a demand-driven sequence.
    ///   - relativePath: The relative path the attachment URL states.
    ///   - maximumByteCount: The most bytes the recording may take, between 1 and `Int32.max`.
    @concurrent
    public static func heartbeatSeries(
        _ series: HKHeartbeatSeriesSample,
        beats: sending some AsyncSequence<HealthKitFHIRExporter.Record.Heartbeat, any Error>,
        relativePath: String,
        maximumByteCount: Int
    ) async throws -> Self {
        let start = series.startDate.timeIntervalSince1970
        return try await recording(
            of: series,
            type: .heartbeatSeries,
            elements: beats,
            relativePath: relativePath,
            maximumByteCount: maximumByteCount
        ) { DocumentPlan.heartbeatFields($0, start: start) }
    }

    // The sample, its type and path, the byte limit and the row mapping each vary by recording kind.
    @concurrent
    // swiftlint:disable:next function_parameter_count
    private static func recording<Element>(
        of sample: HKSeriesSample,
        type: HealthKitSourceType,
        elements: sending some AsyncSequence<Element, any Error>,
        relativePath: String,
        maximumByteCount: Int,
        fields: @Sendable (Element) -> [RecordingCSVWriter.Field]
    ) async throws -> Self {
        guard isRelativeAttachmentPath(relativePath) else {
            throw RecordingError.invalidRelativePath
        }
        guard sample.count >= 1 else {
            throw HealthKitConversionError.ValueFailure.emptyRecordingSeries
        }
        let document = try HealthKitContentPlan[type].recordingDocument()
        var writer = try RecordingCSVFileWriter(format: document.format, maximumByteCount: maximumByteCount)
        var count = 0
        for try await element in elements {
            guard count < sample.count else {
                throw RecordingError.elementCountMismatch
            }
            try writer.append(fields(element))
            count += 1
        }
        // A stream ends without an error when its reader is cancelled, which would read as missing elements.
        try Task.checkCancellation()
        guard count == sample.count else {
            throw RecordingError.elementCountMismatch
        }
        return try Self(file: writer.finish(), relativePath: relativePath, document: document, sample: sample)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitRecordingFile {
    /// The recording `file` of `sample` in `document`'s format, titled `title` or else as the document plan titles it,
    /// with `contentType` or else the format's registered media type.
    init(
        file: RecordingFile,
        relativePath: String,
        document: DocumentPlan,
        sample: HKSample,
        title: String? = nil,
        contentType: String? = nil,
        exportsWithAttachments: Bool = false
    ) throws {
        guard let contentType = contentType ?? document.format.registeredContentType else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        self.file = file
        self.relativePath = relativePath
        self.format = document.format
        self.title = title ?? document.title
        self.contentType = contentType
        self.sample = sample
        self.exportsWithAttachments = exportsWithAttachments
    }
}

#endif
