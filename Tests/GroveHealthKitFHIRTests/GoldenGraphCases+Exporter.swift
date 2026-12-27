//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import CryptoKit
import Foundation
@testable import GroveFHIRContract
@testable import GroveHealthKitFHIR
import HealthKit
import ModelsR4
import UniformTypeIdentifiers


/// The exporter configurations and records the exporter goldens use.
enum ExporterGolden {
    /// The deployment's own application, in the build it runs.
    static let deploymentApplication = ApplicationDevice.test(name: "Grove Study", bundleIdentifier: "org.example.study", version: "4.1.0", build: "412")
    static let deploymentStudies: [StudyEnrollment] = [.test("study-a")]
    /// The PDF bytes of ``clinicalAttachments``' sidecar file.
    static let attachedPDF = Data("%PDF-1.7\n1 0 obj << /Type /Catalog >> endobj\n%%EOF\n".utf8)
    /// The bytes of ``clinicalAttachments``' embedded file, whose type declares no MIME type.
    static let attachedScan = Data([0x47, 0x52, 0x4F, 0x56, 0x45, 0x00, 0x01, 0x02])

    /// Two files HealthKit stores with a clinical record, listed out of their part order: a PDF the caller archived beside
    /// the Bundle, with metadata, and an earlier scan of a type without a MIME type, embedded.
    static var clinicalAttachments: [HealthKitFHIRExporter.Record.ClinicalAttachment] {
        let pdfDigest = sha256Hex(attachedPDF)
        return [
            HealthKitFHIRExporter.Record.ClinicalAttachment(
                identifier: GoldenFixtures.uuid(0xBD),
                name: "Visit note.pdf",
                contentType: .pdf,
                creationDate: GoldenFixtures.sampleStart.addingTimeInterval(3600),
                metadata: ["ProviderDocumentID": "doc-1", "PageCount": NSNumber(value: 1)],
                payload: .sidecar(path: "documents/\(pdfDigest).pdf", byteCount: attachedPDF.count, sha1: attachedPDF.attachmentSHA1)
            ),
            HealthKitFHIRExporter.Record.ClinicalAttachment(
                identifier: GoldenFixtures.uuid(0xBE),
                name: "scan",
                contentType: UTType(exportedAs: "org.grovealliance.testing.scan"),
                creationDate: GoldenFixtures.sampleStart,
                payload: .inline(attachedScan)
            )
        ]
    }
    /// The deployment's own system for the HealthKit UUID; not an example URL, so the HL7 validator accepts it.
    static let deploymentNativeIdentifierSystem: IdentifierSystem = "https://grovealliance.org/fhir/testing/identifiers/native-healthkit-record"

    /// A sample the deployment's own application wrote in the build it runs.
    static let deploymentWriter = StoredSampleFixtures.Writer(
        name: deploymentApplication.name,
        bundleIdentifier: deploymentApplication.bundleIdentifier,
        version: deploymentApplication.build,
        productType: "iPhone17,1"
    )

    /// An Apple per-device source: the watch that recorded the sample, as HealthKit names it.
    static let watchSource = StoredSampleFixtures.Writer(
        name: "Lukas's Apple Watch",
        bundleIdentifier: "com.apple.health.6C4B1D1E-0000-4000-8000-0000000000B0",
        version: "26.1",
        productType: "Watch7,12"
    )

    /// Options equal to MyHeartCounts' `Options.myHeartCounts` (`HealthKitGroveConversion.swift`, MyHeartCounts
    /// 79d70dbf) under the fix round's writer policy: the HealthKit UUID disclosed under the deployment's own system, the
    /// deployment's own writes mediated by it in the build that wrote them, its own bundle identifier the one source
    /// classified as an application, and every other option at its default.
    static var deploymentOptions: HealthKitFHIRExporter.Options {
        var options = HealthKitFHIRExporter.Options()
        options.nativeIdentifier = .authorized(system: deploymentNativeIdentifierSystem)
        options.syncIdentifier = .authorized
        options.role = .gatewayForOwnWrites
        options.writer = .applications([deploymentApplication.bundleIdentifier])
        return options
    }

    /// An exporter with the deployment's application, studies and options, or with the test application and default
    /// options.
    static func exporter(deployment: Bool) throws -> HealthKitFHIRExporter {
        var inputs = ExportInputs()
        if deployment {
            inputs.converter = deploymentApplication
            inputs.studies = deploymentStudies
            inputs.options = deploymentOptions
        }
        return try ExporterFixtures.exporter(inputs)
    }

    /// The graph at `index` of the `count` exports one call delivers for `records`, in delivery order.
    static func output(
        of records: [HealthKitFHIRExporter.Record],
        deployment: Bool,
        index: Int = 0,
        of count: Int = 1
    ) async throws -> GoldenOutput {
        let exports = try await ExporterFixtures.collect(exporter(deployment: deployment), records)
        guard exports.count == count else {
            throw GoldenCaseError.unexpectedCompanions(exports.count - 1)
        }
        return try GoldenOutput(exports[index])
    }

    /// The one export or retraction of a call.
    static func single<Delivery>(_ deliveries: [Delivery]) throws -> Delivery {
        guard deliveries.count == 1, let delivery = deliveries.first else {
            throw GoldenCaseError.unexpectedCompanions(deliveries.count - 1)
        }
        return delivery
    }

    /// The sinus-rhythm ECG record with one correlated symptom.
    static func electrocardiogram() throws -> HealthKitFHIRExporter.Record {
        try ExporterFixtures.electrocardiogram(uuid: 0xB2, symptoms: [GoldenCase.symptom(uuid: GoldenFixtures.uuid(0xB3))])
    }

    #if !os(watchOS)
    /// A lab result the provider issued in `version`, carried byte for byte.
    static func clinicalRecord(uuid ordinal: UInt8, version: HKFHIRVersion, payload: String) async throws -> HKClinicalRecord {
        try StoredSampleFixtures.clinicalRecord(
            HKClinicalType(.labResultRecord),
            fhirVersion: version,
            resource: Data(payload.utf8),
            facts: GoldenCase.seriesFacts(uuid: ordinal, duration: 0)
        )
    }

    #endif

    /// The lowercase hexadecimal SHA-256 digest of `data`, as an archive names a file by its content.
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}


/// The records `HealthKitFHIRExporter` delivers under the deployment's own configuration: its options and its facts.
extension GoldenCase {
    static let exporter: [GoldenCase] = [
        // The exporter's defaults on an Apple per-device source: no writer and no author, and a recording Device whose
        // unit the sample's HKDevice names.
        GoldenCase("exporter-default-apple-watch-heart-rate") {
            let sample = try GoldenFixtures.heartRate(uuid: GoldenFixtures.uuid(0xB0), device: GoldenFixtures.watch, writer: ExporterGolden.watchSource)
            return try await ExporterGolden.output(of: [.sample(sample)], deployment: false)
        },
        // The same source whose HKDevice names no unit: a recording Device that proves none.
        GoldenCase("exporter-default-apple-watch-heart-rate-without-unit-token") {
            let sample = try GoldenFixtures.heartRate(
                uuid: GoldenFixtures.uuid(0xBB),
                device: GoldenFixtures.watchWithoutUnitToken,
                writer: ExporterGolden.watchSource
            )
            return try await ExporterGolden.output(of: [.sample(sample)], deployment: false)
        },
        // The deployment's own write in the build that runs, starting at a sub-second instant: its gateway role,
        // its classified writer, the disclosed UUID and the study context.
        GoldenCase("exporter-deployment-own-heart-rate") {
            let start = GoldenFixtures.sampleStart.addingTimeInterval(0.512)
            let heartRate = HKQuantitySample(
                type: HKQuantityType(.heartRate),
                quantity: HKQuantity(unit: GoldenFixtures.beatsPerMinute, doubleValue: 64),
                start: start,
                end: start,
                device: GoldenFixtures.watch,
                metadata: GoldenFixtures.timeZoneMetadata
            )
            let sample = try StoredSampleFixtures.stored(heartRate, uuid: GoldenFixtures.uuid(0xB1), writer: ExporterGolden.deploymentWriter)
            return try await ExporterGolden.output(of: [.sample(sample)], deployment: true)
        },
        GoldenCase("exporter-deployment-electrocardiogram") {
            try await ExporterGolden.output(of: [ExporterGolden.electrocardiogram()], deployment: true, index: 0, of: 2)
        },
        GoldenCase("exporter-deployment-electrocardiogram-symptom") {
            try await ExporterGolden.output(of: [ExporterGolden.electrocardiogram()], deployment: true, index: 1, of: 2)
        },
        GoldenCase("exporter-deployment-blood-pressure") {
            let correlation = try bloodPressure(uuid: 0xB4, components: (0xB5, 0xB6))
            return try await ExporterGolden.output(of: [.sample(correlation)], deployment: true)
        },
        GoldenCase("exporter-deployment-state-of-mind") {
            let stateOfMind = HKStateOfMind(
                date: GoldenFixtures.sampleStart,
                kind: .dailyMood,
                valence: -0.25,
                labels: [.stressed],
                associations: [.health],
                metadata: GoldenFixtures.timeZoneMetadata
            )
            let sample = try StoredSampleFixtures.stored(stateOfMind, uuid: GoldenFixtures.uuid(0xB7))
            return try await ExporterGolden.output(of: [.sample(sample)], deployment: true)
        },
        // A deletion noted between two queries, both stated at sub-second precision.
        GoldenCase("exporter-deployment-retraction") {
            let deletion = HealthKitFHIRExporter.Deletion(
                uuid: GoldenFixtures.uuid(0xB8),
                sourceType: .heartRate,
                deletedAfter: GoldenFixtures.sampleStart.addingTimeInterval(0.125),
                detectedAt: GoldenFixtures.conversionInstant.addingTimeInterval(-0.25)
            )
            let retractions = try await ExporterFixtures.retract(ExporterGolden.exporter(deployment: true), [deletion])
            return try GoldenOutput(ExporterGolden.single(retractions))
        }
    ] + exporterClinicalRecords

    #if os(watchOS)
    static let exporterClinicalRecords: [GoldenCase] = []
    #else
    /// `HKClinicalRecord` has no initializer; the stored-sample fixtures build one per release the guide admits.
    static let exporterClinicalRecords: [GoldenCase] = [
        GoldenCase("exporter-clinical-record-r4") {
            let record = try await ExporterGolden.clinicalRecord(uuid: 0xB9, version: .primaryR4(), payload: #"{"resourceType":"Observation","id":"a1c-r4","status":"final"}"#)
            return try await ExporterGolden.output(of: [.sample(record)], deployment: false)
        },
        GoldenCase("exporter-clinical-record-dstu2") {
            let record = try await ExporterGolden.clinicalRecord(uuid: 0xBA, version: .primaryDSTU2(), payload: #"{"resourceType":"Observation","id":"a1c-dstu2","status":"final"}"#)
            return try await ExporterGolden.output(of: [.sample(record)], deployment: false)
        },
        // The deployment's clinical record with two files: the clinical-record document referencing the staged resource,
        // and one attachment document per file in part order, each appending to it and stating its subject, date, author
        // and study.
        GoldenCase("exporter-deployment-clinical-record-attachments") {
            let record = try await ExporterGolden.clinicalRecord(uuid: 0xBC, version: .primaryR4(), payload: #"{"resourceType":"DiagnosticReport","id":"note-r4","status":"final"}"#)
            let resource = try await HealthKitRecordingFile.clinicalRecordResource(
                record, relativePath: "documents/note-r4.json", maximumByteCount: 4_096
            )
            return try await ExporterGolden.output(of: [.clinicalRecord(resource, attachments: ExporterGolden.clinicalAttachments)], deployment: true)
        }
    ]
    #endif
}


#endif
