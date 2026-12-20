//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
import GroveFHIRContract
import HealthKit
import ModelsR4


/// The HealthKit adapter's graph assembly for one producer and one HealthKit store.
///
/// It turns a sample into the outputs its catalog contract names, resolves what the sample says about
/// its writer and recording device, and hands the draft to the shared ``ExchangeGraphAssembler``.
@available(iOS 18, macOS 15, watchOS 11, *)
struct HealthKitAssembly: Sendable {
    /// What one record's conversion needs beyond the exporter's scope and options: the conversion instant, the producer's
    /// facts, and what the exporter's policies answered for its sample.
    struct Request: Sendable {
        let instant: Date
        /// The application, host and studies the record states.
        let facts: ConversionFacts
        let converterRole: ConverterRole
        /// The source revision the record states in place of its sample's own, which only an unsaved sample's record
        /// does (see ``HealthKitFHIRExporter/Record/unsavedSample(_:source:)``); `nil` for every other record.
        let sourceRevisionOverride: HKSourceRevision?
        /// What the writer and unit-token policies answered for the sample; a retraction states no sample's origin and
        /// resolves nothing.
        let policies: HealthKitFHIRExporter.ResolvedPolicies

        init(
            instant: Date,
            facts: ConversionFacts,
            converterRole: ConverterRole = .assembler,
            sourceRevisionOverride: HKSourceRevision? = nil,
            policies: HealthKitFHIRExporter.ResolvedPolicies = .unresolved
        ) {
            self.instant = instant
            self.facts = facts
            self.converterRole = converterRole
            self.sourceRevisionOverride = sourceRevisionOverride
            self.policies = policies
        }
    }

    /// One record as the assembly built it: the sample it is for, the identities it states, and what the sample carried
    /// that the record does not.
    struct Conversion: Sendable {
        let source: HealthKitFHIRExporter.Export.Source
        let identifiers: ExchangeGraphIdentifiers
        let record: ExchangeRecord
        /// Each one registered `mobile-omission` rule; empty when the record carries everything its sample supplied.
        let warnings: [ProducerDiagnostic]
        /// The metadata keys the sample, or an object it contains, carried that the record does not represent, each once
        /// and sorted. The `mobile-omission.unmodeled-metadata` warning states only that there are some.
        let withheldMetadataKeys: [String]
        let metadataSummary: HealthKitFHIRExporter.Export.MetadataSummary
        /// How long encoding and validating the record took; zero unless the exporter measures its throughput.
        let validation: Swift.Duration

        /// The export that delivers this record.
        var export: HealthKitFHIRExporter.Export {
            HealthKitFHIRExporter.Export(source: source, outcome: .record(record), warnings: warnings, metadata: metadataSummary)
        }
    }

    /// What the envelope keys a record by: the native id, the UUID the exporter reports, the source type, and the
    /// sample when the record has one.
    struct GraphOrigin: Sendable {
        let nativeRecordID: String
        let uuid: UUID
        let type: HealthKitSourceType
        let sample: HKSample?
    }

    /// The HealthKit adapter: its closed token, which every HealthKit identity preimage carries, and the profiles and
    /// application identifier its envelopes state.
    static let adapter = ExchangeAdapterContract(
        adapterID: "healthkit",
        provenanceProfile: HealthKitContract.conversionProvenanceProfile,
        applicationDeviceProfile: HealthKitContract.applicationDeviceProfile
    ) { $0.appleBundleIdentifier }

    /// The producer's scope. It holds no facts: each record's envelope takes its own request's.
    let scope: ExchangeEnvelope.Scope
    /// The exporter's options: what every graph discloses.
    let options: HealthKitFHIRExporter.Options
    /// What the options disclose about a sample's origin, resolved once for the scope's store.
    let disclosure: SourceFacts.Disclosure

    init(scope: ExchangeEnvelope.Scope, options: HealthKitFHIRExporter.Options = HealthKitFHIRExporter.Options()) {
        self.scope = scope
        self.options = options
        self.disclosure = SourceFacts.Disclosure(options, scope: scope)
    }

    /// Converts one sample only when the closed catalog admits its exact published contract.
    func convert(_ sample: HKSample, request: Request) throws -> [Conversion] {
        guard let plan = HealthKitContentPlan.plan(for: sample) else {
            throw HealthKitConversionError.unregisteredSourceType(sample.sampleType.identifier)
        }
        return try convert(sample, plan: plan, request: request)
    }

    /// Converts one sample through its type's plan. An ECG or a recording needs the caller's companion data, so its
    /// bare sample is refused.
    func convert(_ sample: HKSample, plan: HealthKitContentPlan, request: Request) throws -> [Conversion] {
        switch plan.route {
        case .observation(let observation):
            let metadata = HealthKitSampleMetadata(sample, rule: plan.metadata)
            let primary = plan.outputs[0].draft(.observation(try observation.observation(sample, metadata: metadata)))
            var outputs = [primary]
            if case .workout(let content) = observation.value, let workout = sample as? HKWorkout {
                outputs += try content.segments(workout, metadata: metadata)
            }
            return [try graph(for: sample, type: plan.sourceType, metadata: metadata, outputs: outputs, request: request)]
        case .food:
            // Correlation members need their own policies, resolved by the exporter before concurrent construction.
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        case .clinical(let document):
            let carried = try clinicalDocument(sample, plan: plan, document: document)
            return try documentGraph(for: sample, plan: plan, document: carried, request: request)
        case .electrocardiogram:
            throw HealthKitConversionError.ecgEvidence(.evidenceRequired)
        case .recording:
            // The inventory admits the type only as a document of the caller's series, which a bare sample lacks.
            throw HealthKitConversionError.platformExclusiveSourceType(plan.sourceType)
        case .medicationStatement:
            throw HealthKitConversionError.invalidValue(plan.sourceType, .shapeInvalid)
        case .medicationAdministration:
            return try convertMedicationDoseEvent(sample, plan: plan, request: request)
        case .visionPrescription:
            return try convertVisionPrescription(sample, plan: plan, request: request)
        case .refused(let error):
            throw error
        }
    }

    /// One source record's graph: the outputs under the sample's envelope, with what the graph does not carry, and the
    /// `additionalWarnings` its caller found beside the sample's metadata.
    func graph(
        for sample: HKSample,
        type: HealthKitSourceType,
        metadata: HealthKitSampleMetadata,
        outputs: [ExchangeOutputDraft],
        additionalWarnings: [ProducerDiagnostic] = [],
        request: Request
    ) throws -> Conversion {
        guard !outputs.isEmpty else {
            throw ExchangeAssemblyError.noOutputs
        }
        let facts = try SourceFacts(
            sample,
            metadata: metadata,
            policies: request.policies,
            disclosure: disclosure,
            revisionOverride: request.sourceRevisionOverride
        )
        let origin = GraphOrigin(
            nativeRecordID: sample.uuid.uuidString.lowercased(),
            uuid: sample.uuid,
            type: type,
            sample: sample
        )
        return try graph(
            origin: origin,
            metadata: metadata,
            facts: facts,
            outputs: outputs,
            additionalWarnings: additionalWarnings,
            request: request
        )
    }

    /// One source record's graph from already-resolved origin facts, whether or not the record is a sample.
    func graph(
        origin: GraphOrigin,
        metadata: HealthKitSampleMetadata,
        facts: SourceFacts,
        outputs: [ExchangeOutputDraft],
        additionalWarnings: [ProducerDiagnostic] = [],
        request: Request
    ) throws -> Conversion {
        var outputs = outputs
        outputs[0].clearIdentifiers = facts.nativeIdentifiers
        for index in outputs.indices {
            outputs[index].wasUserEntered = facts.wasUserEntered
        }
        for index in outputs.indices {
            if case .document = outputs[index].resource, index > 0 {
                continue
            }
            outputs[index].writerRecord = facts.writerRecord
        }
        let sourceMetadata = sourceMetadata(of: origin.sample, metadata: metadata, outputs: outputs, facts: facts)
        if let container = sourceMetadata.container {
            outputs[0].trailingExtensions.append(container)
        }
        let draft = ExchangeRecordDraft(
            instant: request.instant,
            sourceRecord: try scope.sourceRecord(sourceType: origin.type.rawValue, nativeRecordID: origin.nativeRecordID),
            outputs: outputs,
            recordingDevice: facts.recordingDevice,
            writer: facts.writer,
            sourceExtensions: facts.sourceExtensions,
            converterRole: request.converterRole
        )
        var validation = Swift.Duration.zero
        let assembled = try ExchangeGraphAssembler(envelope: ExchangeEnvelope(scope: scope, facts: request.facts))
            .assemble(draft, onValidation: options.measuresThroughput ? { validation += .seconds($0) } : nil)
        let withheld = withheldKeys(of: metadata, in: outputs, facts: facts, sourceMetadata: sourceMetadata)
        return Conversion(
            source: HealthKitFHIRExporter.Export.Source(uuid: origin.uuid, typeIdentifier: origin.type.rawValue),
            identifiers: assembled.identifiers,
            record: assembled.record,
            warnings: metadataWarnings(for: metadata, outputs: outputs, withheld: withheld) + additionalWarnings,
            withheldMetadataKeys: withheld,
            metadataSummary: sourceMetadata.summary,
            validation: validation
        )
    }

    /// The source metadata the record preserves under the metadata policy: what neither `outputs`, the facts' recording
    /// Device nor the source extensions represent and no device policy omits.
    private func sourceMetadata(
        of sample: HKSample?,
        metadata: HealthKitSampleMetadata,
        outputs: [ExchangeOutputDraft],
        facts: SourceFacts
    ) -> HealthKitSourceMetadata {
        let unmapped = metadata.unmappedValues(
            in: outputs,
            device: facts.recordingDevice,
            omittedDeviceKeys: disclosure.omittedDeviceKeys,
            sourceKeys: facts.sourceMetadataKeys
        )
        return HealthKitSourceMetadata(sample: sample, values: unmapped, policy: options.metadata)
    }

    /// The metadata keys the record withholds, sorted: what `outputs` and the facts' recording Device do not represent, the
    /// metadata extension does not preserve and no policy omits, and the sync identifier whose text could not be disclosed.
    private func withheldKeys(
        of metadata: HealthKitSampleMetadata,
        in outputs: [ExchangeOutputDraft],
        facts: SourceFacts,
        sourceMetadata: HealthKitSourceMetadata
    ) -> [String] {
        let withheld = metadata.withheldKeys(
            in: outputs,
            device: facts.recordingDevice,
            omittedDeviceKeys: disclosure.omittedDeviceKeys,
            sourceKeys: facts.sourceMetadataKeys,
            preservedSampleKeys: sourceMetadata.preservedKeys,
            excludedSampleKeys: sourceMetadata.excludedKeys
        )
        return facts.withholdsSyncIdentifier ? (withheld + [HKMetadataKeySyncIdentifier]).sorted() : withheld
    }

    /// What the decorated `outputs` do not carry of the record's metadata: the `withheld` keys, as the registered
    /// `mobile-omission.unmodeled-metadata` warning located at the source's metadata; manual entry a blood-pressure
    /// correlation or member states but the record does not establish, as `mobile-omission.recording-method` located at
    /// the extension the Observation omits; then each effective element they serialized in UTC because the record named
    /// no time zone, each once, as the registered `mobile-omission.source-offset` warning located at the element.
    private func metadataWarnings(
        for metadata: HealthKitSampleMetadata,
        outputs: [ExchangeOutputDraft],
        withheld: [String]
    ) -> [ProducerDiagnostic] {
        var omissions = withheld.isEmpty ? [] : [ExchangeGraphRule.mobileOmissionUnmodeledMetadata.diagnostic(at: "HKSample.metadata")]
        if metadata.omitsStatedManualEntry(in: outputs) {
            omissions.append(ExchangeGraphRule.mobileOmissionRecordingMethod.diagnostic(at: "Observation.extension"))
        }
        guard !metadata.statesTimeZone else {
            return omissions
        }
        var fields: [String] = []
        for output in outputs {
            fields += sourceOffsetFields(of: output).filter { !fields.contains($0) }
        }
        return omissions + fields.map(ExchangeGraphRule.mobileOmissionSourceOffset.diagnostic(at:))
    }

    /// The date-time elements `output` serialized in UTC because the record named no time zone.
    private func sourceOffsetFields(of output: ExchangeOutputDraft) -> [String] {
        switch output.resource {
        case .observation(let observation):
            switch observation.effective {
            case .dateTime: ["Observation.effectiveDateTime"]
            case .period: ["Observation.effectivePeriod.start", "Observation.effectivePeriod.end"]
            case .instant, .timing, nil: []
            }
        case .medicationAdministration(let administration):
            switch administration.effective {
            case .dateTime: ["MedicationAdministration.effectiveDateTime"]
            case .period: ["MedicationAdministration.effectivePeriod.start", "MedicationAdministration.effectivePeriod.end"]
            }
        case .visionPrescription:
            ["VisionPrescription.created", "VisionPrescription.dateWritten"]
        case .document, .medicationStatement:
            []
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitAssembly {
    /// Whether `revision` names `application` in the build it states: the same bundle identifier, and an
    /// `HKSourceRevision.version` (HealthKit copies the source's `CFBundleVersion`) equal to `application.build`.
    /// An application that states no build, or a revision without a version, never matches.
    static func isSameBuild(_ revision: HKSourceRevision, as application: ApplicationDevice) -> Bool {
        guard let build = application.build, let version = revision.version?.nonBlank else {
            return false
        }
        return version == build && revision.source.bundleIdentifier == application.bundleIdentifier
    }
}

#endif
