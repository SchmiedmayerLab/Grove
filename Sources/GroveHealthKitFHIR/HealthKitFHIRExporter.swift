//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

public import Foundation
public import GroveFHIRContract
public import HealthKit


/// Turns HealthKit samples into exchange records for one deployment, participant and installation.
///
/// Configure it once and keep it for as long as its `ExchangeProducer` is valid; it is safe to share across tasks. An
/// exact redelivery reproduces the same record versions as long as nothing a record states changed. A sample that cannot
/// be converted is reported as a refusal instead of ending the call. The exporter never queries HealthKit: companion data
/// such as ECG voltages arrives through ``Record``.
@available(iOS 18, macOS 15, watchOS 11, *)
public final class HealthKitFHIRExporter: Sendable {
    /// Why an exporter could not be configured.
    public enum ConfigurationError: Error, Equatable, Sendable {
        /// The disclosed native identifier's system is one of the deployment's own identity systems.
        case reservedNativeIdentifierSystem(IdentifierSystem)
        /// The disclosed native identifier's system cannot be extended by a path: it names no authority, such as a
        /// `urn:oid:` system, or it has a query or a fragment. A stated system is refused only while
        /// ``Options/syncIdentifier`` is authorized, as the readable sync identifier's system extends it. For a derived
        /// system, which always extends it, it is the repository scope's system.
        case nativeIdentifierSystemNotExtensible(IdentifierSystem)
        /// The disclosed native identifier's type is the `healthkit-sync-id` coding, which types readable sync identifiers
        /// alone.
        case reservedNativeIdentifierType(GovernedSourceIdentifierDisclosurePolicy.IdentifierType)
    }

    let producer: ExchangeProducer
    let options: Options
    let assembly: HealthKitAssembly
    /// The totals ``throughput`` reports; `nil` unless ``Options/measuresThroughput`` is set.
    let throughputRecorder: Throughput.Recorder?

    public init(
        producer: ExchangeProducer,
        repositoryScope: BusinessIdentifier,
        options: Options = Options()
    ) throws(ConfigurationError) {
        // Neither the native record identifier nor a readable sync identifier derived from it may use a Grove system, the
        // readable sync identifier's system extends the native one's path, and only a readable sync identifier is typed as one.
        let nativeIdentifier = options.nativeIdentifier.policy(in: repositoryScope, identityScope: producer.identityScope)
        if options.nativeIdentifier.isAuthorized, !nativeIdentifier.isAuthorized {
            throw .nativeIdentifierSystemNotExtensible(repositoryScope.system)
        }
        if case let .authorized(system, type) = nativeIdentifier {
            if let type, type.system.rawValue == HealthKitContract.syncIdentifierTypeSystem.value?.url.absoluteString,
               type.code == HealthKitContract.syncIdentifierTypeCode {
                throw .reservedNativeIdentifierType(type)
            }
            let syncIdentifierPrefix = HealthKitContract.syncIdentifierSystemPrefix(in: system.rawValue)
            guard !producer.identityScope.systems.all.contains(where: { $0 == system || $0.rawValue.hasPrefix(syncIdentifierPrefix) }) else {
                throw .reservedNativeIdentifierSystem(system)
            }
            // Only a disclosed sync identifier extends the system's path; a derived system always extends the scope's.
            guard options.syncIdentifier != .authorized || GovernedSourceIdentifierDisclosurePolicy.acceptsSyncIdentifierPath(system) else {
                throw .nativeIdentifierSystemNotExtensible(system)
            }
        }
        self.producer = producer
        self.options = options
        self.assembly = HealthKitAssembly(
            scope: ExchangeEnvelope.Scope(
                adapter: HealthKitAssembly.adapter,
                identityScope: producer.identityScope,
                subject: producer.subject,
                repositoryScope: repositoryScope
            ),
            options: options
        )
        self.throughputRecorder = options.measuresThroughput ? Throughput.Recorder() : nil
    }

    /// Converts samples, calling `receive` once per produced record or refusal, in input order and on the calling task.
    ///
    /// The call runs where its caller runs, on the caller's actor if it has one, so `receive` may capture the caller's
    /// state. The records are built on child tasks, at most ``Options/maximumConcurrency`` at once and a bounded number at
    /// a time, so a large call keeps that many cores busy while `receive` takes one export at a time.
    ///
    /// A record that cannot be converted is refused in place. Only these end the call:
    /// - an `instant` no FHIR instant can state (before year 1 or after year 9999) throws
    ///   `ExchangeIdentityError.invalidInstant`;
    /// - errors of `receive` are rethrown unchanged, and so is the `CancellationError` a cancelled task stops with before
    ///   it hands over its next records.
    nonisolated(nonsending) public func export<Samples: Collection>(
        _ samples: Samples,
        at instant: Date = .now,
        receive: (Export) throws -> Void
    ) async throws where Samples.Element: HKSample {
        try await export(records: samples.map { Record.sample($0) }, at: instant, receive: receive)
    }

    /// ``export(_:at:receive:)`` for records that carry companion data.
    ///
    /// The records are planned first, then built and handed to `receive` in input order, on the calling task.
    nonisolated(nonsending) public func export(
        records: some Collection<Record>,
        at instant: Date = .now,
        receive: (Export) throws -> Void
    ) async throws {
        guard (try? ExchangeInstant.fhirInstant(instant)) != nil else {
            throw ExchangeIdentityError.invalidInstant
        }
        // `nil` unless this exporter measures its throughput; then every phase below is timed.
        let measurement = throughputRecorder.map(Throughput.Call.init)
        defer {
            measurement?.end()
        }
        let measuring = measurement != nil
        let width = options.maximumConcurrency ?? ConcurrentBuild.defaultWidth
        let planned = await ConcurrentBuild.map(Array(records)[...], width: width) { record in
            let start = measuring ? ContinuousClock.now : nil
            let plan = Plan(record, exporter: self)
            return (plan, start.map { ContinuousClock.now - $0 })
        }
        let plans = planned.map(\.0)
        if let measurement {
            for (plan, planning) in planned {
                measurement.planned(plan.source.typeIdentifier, in: planning ?? .zero)
            }
        }
        try await ConcurrentBuild.forEach(plans, width: width) { plan in
            self.build(plan, at: instant, measuring: measuring)
        } hand: { plan, delivery in
            try hand(delivery, of: plan, measurement: measurement, receive: receive)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitFHIRExporter {
    /// One record prepared before it is built: its type's content plan, an ECG's evidence validated, and what the policies
    /// resolved for each sample it converts, its record and each registered ECG symptom.
    struct Plan: Sendable {
        /// The facts one record is planned with.
        private struct Planned {
            let content: HealthKitContentPlan?
            let evidence: HealthKitECGContent.Evidence?
            let recording: Result<Data, any Error>?
            let omitted: Bool
            let revisionOverride: HKSourceRevision?
            let primary: ResolvedPolicies?
            let symptoms: [ResolvedPolicies?]
        }

        /// The record.
        let record: Record
        /// The plan of the record's type, or `nil` for a type the inventory does not list.
        let content: HealthKitContentPlan?
        /// An ECG record's evidence, validated once here; `nil` for any other record, and for an ECG whose evidence
        /// does not validate, which its delivery refuses for that reason.
        let evidence: HealthKitECGContent.Evidence?
        /// A heartbeat series' beat intervals or a route's track as its recording document carries them, serialized
        /// once here; `nil` for any other record.
        let recording: Result<Data, any Error>?
        /// Whether the options export nothing for the record, a workout route while `route` is `.omit`: it hands nothing
        /// over, which is not a refusal.
        let omitted: Bool
        /// The source revision the record states in place of its sample's own; see
        /// ``Record/unsavedSampleRevision(producer:)``.
        ///
        /// Only ever an override, never the sample's own revision: HealthKit declares `sourceRevision` nonnull, but returns
        /// no object for a sample the store never held, and a nil reference stored as non-optional reads as `nil` to any
        /// `Optional` wrapping the plan, which ends the iteration that hands the plans over.
        let revisionOverride: HKSourceRevision?
        /// What the policies answered for the record, or `nil` for a type the inventory does not list and for an omitted
        /// record.
        let primary: ResolvedPolicies?
        /// One entry per correlated symptom, in the record's order; `nil` for a symptom of an unregistered type.
        let symptoms: [ResolvedPolicies?]

        var source: Export.Source {
            record.exportSource
        }

        init(_ record: Record, exporter: HealthKitFHIRExporter) {
            self.init(record, planned: Self.planned(record, exporter: exporter))
        }

        private init(_ record: Record, planned: Planned) {
            self.record = record
            content = planned.content
            evidence = planned.evidence
            recording = planned.recording
            omitted = planned.omitted
            revisionOverride = planned.revisionOverride
            primary = planned.primary
            symptoms = planned.symptoms
        }

        private static func planned(_ record: Record, exporter: HealthKitFHIRExporter) -> Planned {
            if case .userAnnotatedMedication = record {
                return Planned(
                    content: HealthKitContentPlan[.userAnnotatedMedicationConcept],
                    evidence: nil,
                    recording: nil,
                    omitted: false,
                    revisionOverride: nil,
                    primary: .unresolved,
                    symptoms: []
                )
            }
            guard let sample = record.sample else {
                return Planned(
                    content: nil,
                    evidence: nil,
                    recording: nil,
                    omitted: false,
                    revisionOverride: nil,
                    primary: nil,
                    symptoms: []
                )
            }
            let content = HealthKitContentPlan.plan(for: sample)
            let evidence: HealthKitECGContent.Evidence? = if let content, case let .electrocardiogram(ecg, voltages, _) = record {
                try? content.ecgEvidence(ecg, voltages: voltages)
            } else {
                nil
            }
            let omitted = if content != nil, case .workoutRoute = record { exporter.options.route == .omit } else { false }
            let revisionOverride = record.unsavedSampleRevision(producer: exporter.producer.facts)
            let primary = omitted || content == nil
                ? nil
                : ResolvedPolicies(sample, options: exporter.options, revisionOverride: revisionOverride)
            return Planned(
                content: content,
                evidence: evidence,
                recording: omitted ? nil : content.flatMap { record.recording(content: $0) },
                omitted: omitted,
                revisionOverride: revisionOverride,
                primary: primary,
                symptoms: primary == nil ? [] : record.symptoms.map { symptom in
                    HealthKitContentPlan.plan(for: symptom) == nil ? nil : ResolvedPolicies(symptom, options: exporter.options)
                }
            )
        }

        /// ``recording``'s bytes, or what serializing them threw.
        func recordingPayload() throws -> Data {
            guard let recording else {
                preconditionFailure("Only a heartbeat series or a workout route is converted from its recording.")
            }
            return try recording.get()
        }
    }

    /// What one record's delivery hands over: its exports, and what building them took when measured.
    struct Delivery: Sendable {
        let exports: [Export]
        /// Building the record, validation included; zero unless measured.
        let building: Swift.Duration
        /// Validating it; zero unless measured.
        let validation: Swift.Duration
    }

    /// The exports of one planned record, built without the caller: refusals in place, records otherwise.
    private func build(_ plan: Plan, at instant: Date, measuring: Bool) -> Delivery {
        let start = measuring ? ContinuousClock.now : nil
        func delivery(_ exports: [Export], validation: Swift.Duration = .zero) -> Delivery {
            Delivery(exports: exports, building: start.map { ContinuousClock.now - $0 } ?? .zero, validation: validation)
        }
        guard !plan.omitted else {
            return delivery([])
        }
        guard let primary = plan.primary, let content = plan.content else {
            let refusal = HealthKitConversionError.unregisteredSourceType(plan.source.typeIdentifier)
            return delivery([Export(source: plan.source, outcome: .refused(refusal), warnings: [])])
        }
        do {
            let conversions = try convert(plan, content: content, primary: primary, at: instant)
            return delivery(conversions.map(\.export), validation: conversions.reduce(.zero) { $0 + $1.validation })
        } catch {
            let failure = HealthKitConversionError(conversionFailure: error, source: plan.source.sourceType)
            return delivery([Export(source: plan.source, outcome: .refused(failure), warnings: [])])
        }
    }

    /// Hands one record's exports to the caller, whose time is measured apart from the exporter's.
    private func hand(
        _ delivery: Delivery,
        of plan: Plan,
        measurement: Throughput.Call?,
        receive: (Export) throws -> Void
    ) throws {
        guard let measurement else {
            for export in delivery.exports {
                try receive(export)
            }
            return
        }
        measurement.built(plan.source.typeIdentifier, in: delivery.building, validation: delivery.validation)
        for export in delivery.exports {
            let handStart = measurement.now
            try receive(export)
            measurement.received(export, in: measurement.now - handStart)
        }
    }

    private func convert(
        _ plan: Plan,
        content: HealthKitContentPlan,
        primary: ResolvedPolicies,
        at instant: Date
    ) throws -> [HealthKitAssembly.Conversion] {
        let request: HealthKitAssembly.Request
        if let sample = plan.record.sample {
            request = assemblyRequest(for: sample, revisionOverride: plan.revisionOverride, policies: primary, at: instant)
        } else {
            request = HealthKitAssembly.Request(instant: instant, facts: producer.facts, policies: primary)
        }
        switch plan.record {
        case .sample(let sample):
            return try assembly.convert(sample, plan: content, request: request)
        case .unsavedSample(let unsavedSample, source: _):
            return try assembly.convert(unsavedSample.sample, plan: content, request: request)
        case let .electrocardiogram(ecg, voltages, symptoms):
            // An ECG whose evidence did not validate when it was planned is refused now, for the same reason.
            let evidence = try plan.evidence ?? content.ecgEvidence(ecg, voltages: voltages)
            return try assembly.convertECG(
                evidence,
                symptoms: symptoms,
                plan: content,
                request: request,
                symptomRequests: symptomRequests(plan, at: instant)
            )
        case let .heartbeatSeries(series, _):
            return try assembly.convertHeartbeatSeries(series, recording: plan.recordingPayload(), plan: content, request: request)
        case let .workoutRoute(route, _):
            return try assembly.convertWorkoutRoute(route, recording: plan.recordingPayload(), plan: content, request: request)
        #if !os(watchOS)
        case let .clinicalRecord(record, attachments):
            return try assembly.convertClinicalRecord(record, attachments: attachments, plan: content, request: request)
        #endif
        case let .userAnnotatedMedication(boxed):
            guard #available(iOS 26, macOS 26, watchOS 26, *) else {
                throw HealthKitConversionError.notYetConvertible(.userAnnotatedMedicationConcept)
            }
            return try assembly.convertUserAnnotatedMedication(boxed.medication, plan: content, request: request)
        }
    }

    /// Each registered symptom's request, keyed by its sample's UUID.
    private func symptomRequests(_ plan: Plan, at instant: Date) -> [UUID: HealthKitAssembly.Request] {
        var requests: [UUID: HealthKitAssembly.Request] = [:]
        for (symptom, policies) in zip(plan.record.symptoms, plan.symptoms) {
            guard let policies, requests[symptom.uuid] == nil else {
                continue
            }
            requests[symptom.uuid] = assemblyRequest(for: symptom, policies: policies, at: instant)
        }
        return requests
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitFHIRExporter {
    /// What the assembly builds one record from: the conversion instant, the producer's facts, the source revision the
    /// record states in place of its sample's own, if any, and what the policies answered for its sample.
    func assemblyRequest(
        for sample: HKSample,
        revisionOverride: HKSourceRevision? = nil,
        policies: ResolvedPolicies,
        at instant: Date
    ) -> HealthKitAssembly.Request {
        HealthKitAssembly.Request(
            instant: instant,
            facts: producer.facts,
            // The gateway role compares the sample's revision with the producer's build.
            converterRole: options.role.converterRole(
                for: revisionOverride ?? sample.sourceRevision,
                application: producer.facts.application
            ),
            sourceRevisionOverride: revisionOverride,
            policies: policies
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitFHIRExporter.Record {
    /// The correlated symptoms, each a record of its own.
    var symptoms: [HKCategorySample] {
        guard case .electrocardiogram(_, _, let symptoms) = self else {
            return []
        }
        return symptoms
    }

    /// A user-annotated medication, which HealthKit does not model as an `HKSample`.
    ///
    /// `HKUserAnnotatedMedication` exists only on OS 26, so the record stores a floor-safe box. An archived
    /// medication is refused when the record converts.
    @available(iOS 26, macOS 26, watchOS 26, *)
    public static func userAnnotatedMedication(_ medication: HKUserAnnotatedMedication) -> Self {
        .userAnnotatedMedication(AnnotatedMedication(medication))
    }

    /// What the recording document of a heartbeat series or a workout route carries under `content`, the plan of the
    /// record's type: its beat intervals or its track, or what serializing them throws; `nil` for any other record.
    func recording(content: HealthKitContentPlan) -> Result<Data, any Error>? {
        switch self {
        case let .heartbeatSeries(series, beats):
            Result { try content.recordingDocument().beatIntervals(seriesStart: series.startDate, heartbeats: beats) }
        case let .workoutRoute(_, locations):
            Result { try content.recordingDocument().locationTrack(locations) }
        case .sample, .unsavedSample, .electrocardiogram, .userAnnotatedMedication:
            nil
        #if !os(watchOS)
        case .clinicalRecord:
            nil
        #endif
        }
    }
}

#endif
