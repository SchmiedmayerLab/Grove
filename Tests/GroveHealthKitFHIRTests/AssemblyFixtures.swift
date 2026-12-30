//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
@testable import GroveFHIRContract
@testable import GroveHealthKitFHIR
import HealthKit
import Testing


/// The assembly's conversions of one record, read before the exporter maps them to exports. An export's
/// `mobile-omission.unmodeled-metadata` warning states only that its graph withholds some metadata keys; the tests that
/// pin which keys read them here (``HealthKitAssembly/Conversion/withheldMetadataKeys``).
enum AssemblyFixtures {
    /// Every conversion of `record` under `inputs`' facts and options, the record's own first: what the exporter builds
    /// for it.
    static func conversions(
        _ record: HealthKitFHIRExporter.Record,
        _ inputs: ExportInputs = ExportInputs()
    ) throws -> [HealthKitAssembly.Conversion] {
        let exporter = try ExporterFixtures.exporter(inputs)
        guard let sample = record.sample else {
            return try medicationConversions(record, exporter: exporter, inputs: inputs)
        }
        let plan = try #require(HealthKitContentPlan.plan(for: sample))
        let request = Self.request(
            for: sample,
            revisionOverride: record.unsavedSampleRevision(producer: exporter.producer.facts),
            exporter: exporter,
            inputs: inputs
        )
        switch record {
        case .sample, .unsavedSample:
            return try exporter.assembly.convert(sample, plan: plan, request: request)
        case let .electrocardiogram(ecg, voltages, symptoms):
            let symptomRequests = Dictionary(
                symptoms.samples.map { ($0.uuid, Self.request(for: $0, exporter: exporter, inputs: inputs)) },
                uniquingKeysWith: { first, _ in first }
            )
            let evidence = try plan.ecgEvidence(ecg, voltages: voltages)
            return try exporter.assembly.convertECG(evidence, symptoms: symptoms, plan: plan, request: request, symptomRequests: symptomRequests)
        case .fileRecording(let recording):
            guard !record.isWorkoutRoute || inputs.options.route == .authorized else {
                return []
            }
            return try exporter.assembly.documentGraph(
                for: recording.sample,
                plan: plan,
                document: plan.fileDocument().document(recording: recording),
                request: request
            )
        case let .heartbeatSeries(series, _):
            let recording = try #require(record.recording(content: plan)).get()
            return try exporter.assembly.convertHeartbeatSeries(series, recording: recording, plan: plan, request: request)
        case let .workoutRoute(route, _):
            // The exporter plans nothing for a route its options omit.
            guard inputs.options.route == .authorized else {
                return []
            }
            let recording = try #require(record.recording(content: plan)).get()
            return try exporter.assembly.convertWorkoutRoute(route, recording: recording, plan: plan, request: request)
        #if !os(watchOS)
        case let .clinicalRecord(resource, attachments):
            return try exporter.assembly.convertClinicalRecord(resource, attachments: attachments, plan: plan, request: request)
        #endif
        case .userAnnotatedMedication:
            return []
        }
    }

    /// The conversions of a record that is no sample: a user-annotated medication.
    private static func medicationConversions(
        _ record: HealthKitFHIRExporter.Record,
        exporter: HealthKitFHIRExporter,
        inputs: ExportInputs
    ) throws -> [HealthKitAssembly.Conversion] {
        guard #available(iOS 26, macOS 26, watchOS 26, *), case let .userAnnotatedMedication(boxed) = record else {
            return []
        }
        let plan = HealthKitContentPlan[.userAnnotatedMedicationConcept]
        let request = HealthKitAssembly.Request(instant: inputs.instant, facts: exporter.producer.facts)
        return try exporter.assembly.convertUserAnnotatedMedication(boxed.medication, plan: plan, request: request)
    }

    /// The record's own conversion of `sample`.
    static func conversion(_ sample: HKSample, _ inputs: ExportInputs = ExportInputs()) throws -> HealthKitAssembly.Conversion {
        try #require(try conversions(.sample(sample), inputs).first)
    }

    /// The request the exporter states for `sample` under `inputs`, whose record states `revisionOverride` in place of the
    /// sample's own revision when one is given.
    private static func request(
        for sample: HKSample,
        revisionOverride: HKSourceRevision? = nil,
        exporter: HealthKitFHIRExporter,
        inputs: ExportInputs
    ) -> HealthKitAssembly.Request {
        exporter.assemblyRequest(
            for: sample,
            revisionOverride: revisionOverride,
            policies: HealthKitFHIRExporter.ResolvedPolicies(sample, options: exporter.options, revisionOverride: revisionOverride),
            at: inputs.instant
        )
    }
}

#endif
