# ``GroveHealthKitFHIR``

<!--
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#
-->

@Metadata {
    @TitleHeading("Producer Package")
}

Export already-fetched HealthKit samples as auditable FHIR R4 exchange records.

## Overview

A HealthKit sample, such as the heart rate a watch measured, becomes one immutable, self-describing record: its outputs, the one Provenance that says how they were made, and the Devices and study context they reference.
FHIR is the health-data interchange standard; a Bundle is its container for a set of resources, and an Observation is the resource that holds one measurement.
A record travels in an exchange graph, a FHIR Bundle of any number of records that share their Devices and study context as single entries.
Any receiver can deduplicate, correct and retract a record without knowing that it came from HealthKit.
Grove adds what plain FHIR lacks: stable identities that never leak the HealthKit UUID, provenance saying which application assembled the record on which device, and optional study context.
The receiver gets a record it can store, recognize on a retry by its record version, and take back by identity.

``HealthKitFHIRExporter`` consumes `HKSample` values you already fetched; it does not request authorization, query samples, manage anchors, store FHIR or upload anything.
If you already know the pieces, jump to <doc:#Beyond-the-minimum>.

## What you need and why

Four inputs configure an exporter; everything else has a default.

### The subject pseudonym

The subject is the participant the sample belongs to.
FHIR wants every clinical resource to point at a Patient; Grove points at the deployment's pseudonym instead, so the record carries no name and no account.
It is one `BusinessIdentifier`: an absolute URI your deployment owns as the system, and the participant's stable pseudonym as the value.
Persist the pair with the enrollment; `Subject.logical` is the default form.

### The identity scope

Every sample and every output gets an opaque identity: an HMAC of the sample's native facts under your deployment's secret key.
The same sample exported twice yields the same identifier, so a receiver deduplicates, and nobody can recover the HealthKit UUID from it.
`OpaqueIdentityScope(root:keyID:epoch:key:)` derives the thirteen identifier systems the protocol recommends from your deployment root, a key id and an epoch, and holds them with the key.
Persist the key id and the epoch beside the key; rotating either changes every opaque system with it.

### The repository scope

Two HealthKit stores must never collide: the store on one phone and the store on another can hold the same UUID.
The repository scope is one `BusinessIdentifier` that names this installation's HealthKit store, and it enters every source-record and output identity.
Use a system your deployment owns and a token you persist once per installation, such as a UUID minted on first launch.

### The application

The conversion Provenance names the application that assembled the record, so a receiver knows who to trust and which version wrote it.
`ApplicationDevice(bundle:)` reads it from your bundle.

> Note: The host defaults to `HostDevice.current()` and the export instant to now.
> A record's version is a keyed digest of its outputs and its Provenance, the export instant included: the same content repeats the version, which is an exact retry, and anything else is a new version of the same source record.
> Only a holder of the identity key can recompute it; a receiver compares it.

## Assemble it

Once per installation, create the scope and name the application.
`hmacKey` is the `SymmetricKey` you load from the keychain, `keyID` and `epoch` the values persisted beside it.

```swift
let identityScope = try OpaqueIdentityScope(root: "https://study.example.org/fhir", keyID: keyID, epoch: epoch, key: hmacKey)
let application = try ApplicationDevice(bundle: .main)
```

Build the producer and the exporter once per configuration, and rebuild both when the participant, the studies or the application change.
`installationToken` is the token that names this HealthKit store.

```swift
let producer = try ExchangeProducer(
    identityScope: identityScope,
    subject: .logical(participant),
    application: application
)
let exporter = try HealthKitFHIRExporter(
    producer: producer,
    repositoryScope: try BusinessIdentifier(system: "https://study.example.org/fhir/NamingSystem/healthkit-store", value: installationToken)
)
```

The exporter states the application that wrote a sample only for sources you classify: HealthKit does not say whether a source is an application or a device, so by default no writer is stated.
Pass the bundle identifiers you know to be applications as `options.writer = .applications(...)`, or classify each source with `.classify`; see ``HealthKitFHIRExporter/WriterPolicy``.

Export each batch an anchored query delivered and stage each record's bytes verbatim.
Every input is a ``HealthKitFHIRExporter/Record``: most samples export as ``HealthKitFHIRExporter/Record/sample(_:)``, and an ECG, a heartbeat series and a workout route need the companion data HealthKit keeps outside the sample (see <doc:#Beyond-the-minimum>).
Commit the HealthKit anchor once the staged records are durably stored.

```swift
try await exporter.export(records: samples.map { .sample($0) }) { export in
    if let record = export.record {
        try stage(record.json)
    }
}
try commitAnchor()
```

`receive` is called once per record or refusal, as soon as it is ready: once for most inputs, once plus once per registered symptom for an ECG, once plus once per member for a food correlation, and never for a workout route while `route` is `.omit`, which emits nothing and is not a refusal.
Exporting a sample again at another instant is a new version of the same source record, so feed the exporter from anchored queries, which deliver each sample once, not from overlapping date windows.
`export(_:at:conversionInstants:receive:)` wraps every sample as ``HealthKitFHIRExporter/Record/sample(_:)``; it suits batches without those three kinds, as an ECG, a heartbeat series or a workout route passed that way is refused for want of its companion data, the ECG with ``HealthKitConversionError/ecgEvidence(_:)`` and the other two with ``HealthKitConversionError/platformExclusiveSourceType(_:)``.

`conversionInstants` supplies the retained conversion instant of a sample by its UUID, a food correlation's members and an ECG's symptoms included; a sample without an entry uses the call's `at` instant. Reusing a sample's first conversion instant keeps its record version when it is exported again, alone or through its correlation. These instants state when Grove converted a sample and change no clinical effective time.
A food correlation exports as one eating-occasion Observation that references its nutrient members, each exported as a record of its own under the same disclosure options; a member also passed as its own record in the same call is exported twice. Retracting the correlation retracts the eating occasion alone: HealthKit reports the deletion of each member on its own, and each needs its own ``HealthKitFHIRExporter/Deletion``.
An audiogram exports as one audiogram-panel Observation with a component for each sensitivity test, coded where the guide names its ear and frequency and labeled with its exact frequency otherwise. Before iOS 18.1, macOS 15.1 and watchOS 11.1, HealthKit states only each ear's air-conduction sensitivity, so those components carry no masking state or clamping bounds.
A blood-pressure reading exports only as its `HKCorrelation`: a systolic or diastolic sample on its own is refused with ``HealthKitConversionError/componentRequiresCorrelation(_:)``.
A sample your application created but did not save into HealthKit, for example because the user does not let it write the sample's type, names no source until HealthKit saves it.
Export it as ``HealthKitFHIRExporter/Record/unsavedSample(_:source:)`` from the build that created it, which takes a quantity sample or a correlation for now: the exporter states the source revision HealthKit would stamp on saving it, so the record states the writer, source revision and gateway role it would for the saved sample. The members of an unsaved food correlation state the same revision, as HealthKit attributes a saved correlation's members to its source.

To upload, add the staged records to an `ExchangeBundlePacker` and send the `json` of the `ExchangeGraph` that `bundle(packedAt:)` returns.
Records of one Bundle state each shared node once, and packing or repacking them changes no record.

What to persist, and why:

| Value | Why |
| --- | --- |
| The key id and epoch, beside the key | They select the systems every identity is minted under. |
| The installation token | It is the repository scope of every identity this store mints. |

> Important: Never change the key or the epoch without deriving new systems.
> It breaks the promise that one identifier means one thing.

## File-backed recordings

``HealthKitRecordingFile`` converts a complete workout route or heartbeat series directly from an asynchronous sequence into an immutable temporary file. It uses the same registered CSV encoding as the array-based recording inputs, without retaining all samples or the complete encoded payload in memory. ``HealthKitRecordingFile/clinicalRecord(_:from:relativePath:maximumByteCount:)`` and ``HealthKitRecordingFile/cdaDocument(_:relativePath:maximumByteCount:)`` stage a clinical record's FHIR resource or a CDA document's bytes unchanged, so the record references them instead of embedding them.

```swift
let recording = try await HealthKitRecordingFile.workoutRoute(
    route,
    locations: HKWorkoutRouteQueryDescriptor(route).results(for: healthStore),
    relativePath: "recordings/route.csv",
    maximumByteCount: recordingByteLimit
)
try await exporter.export(records: [.fileRecording(recording)], at: conversionInstant) { result in
    // Retain the record and recording.file together in the application's durable queue.
}
```

The DocumentReference carries the relative attachment URL, byte count and SHA-1 hash. Its source identifiers, device facts, metadata and conversion Provenance follow the same disclosure options as inline recordings. Workout routes still require `options.route = .authorized`; authorize collection before querying their locations.

The workout route and heartbeat series factories require the complete native series count. Query errors, cancellation, invalid rows and byte-limit failures throw instead of returning a partial recording. Supply a demand-driven sequence: the converter cannot bound memory already retained by its producer.

The file is temporary and disappears when its last owner releases it. Copy it into durable queue storage before advancing the HealthKit query anchor. Send its bytes through the receiving service's attachment-transfer contract; the relative URL alone does not upload them. Read the bytes in bounded chunks with `recording.file.readChunks(_:)` or `recording.file.chunks`.

## Beyond the minimum

<doc:ConfiguringTheExporter> explains every input in depth and <doc:TheExchangeGraph> what a record and its Bundle contain.

A known enrollment travels as a `StudyEnrollment` in the producer's `studies`, and every record carries its ResearchStudy, PlanDefinition and ResearchSubject entries; `Subject.bundled` adds the Patient itself.

```swift
let producer = try ExchangeProducer(
    identityScope: identityScope,
    subject: .logical(participant),
    application: application,
    studies: [enrollment]
)
```

By default every device and source fact HealthKit supplies travels, a serial number and a name a person gave the device included.
The route and identifier disclosures in ``HealthKitFHIRExporter/Options`` default to omission: a workout route needs `route` `.authorized`, and the clear HealthKit UUID needs `nativeIdentifier` `.authorized`, under a system the exporter derives from the repository scope or one you own. Sample metadata, source facts and device facts travel by default; `metadata`, `source` and `device` each narrow theirs with `.nonIdentifying`, `.omit` or `.custom`, and `Options.nonIdentifying` sets all three to `.nonIdentifying`.
`syncIdentifier` `.authorized` discloses the exact sync identifier of a sample that carries one, beside an authorized UUID and under a system that names the writing application's bundle identifier; <doc:ConfiguringTheExporter#Sync-identifiers> describes it.

```swift
var options = HealthKitFHIRExporter.Options()
options.route = .authorized
let disclosing = try HealthKitFHIRExporter(producer: producer, repositoryScope: repositoryScope, options: options)
```

``HealthKitFHIRExporter/RolePolicy`` states how your application relates to the measurement: `.gatewayForOwnWrites` marks the samples it wrote in the build it runs as mediated by it, and `.gatewayApplication` names a distinct application that mediated every measurement; it travels as a second application snapshot when an Observation output names it through `observation-gatewayDevice`.
Heartbeat series, workout route, clinical record and CDA records state no gateway application.

Some samples keep what their record needs outside the sample, and HealthKit makes you query it separately.
Pass them as a ``HealthKitFHIRExporter/Record`` with that companion data: an `HKElectrocardiogram` with its voltages and correlated symptoms, each symptom a record of its own; an `HKHeartbeatSeriesSample` with its ``HealthKitFHIRExporter/Record/Heartbeat``s; an `HKWorkoutRoute` with its locations.
A symptom exported with its ECG has the identities it has when a category query exports it as a plain sample, so exporting it both ways at one instant repeats one record, and at two instants states two versions of one source record. Export each symptom one way, such as with its ECG, to avoid that.
Symptom samples need their own read authorization, and HealthKit returns none for a type the app may not read, without saying so. A present symptoms status for which HealthKit returns no sample is therefore the only sign that the symptoms are unreadable, and the record states it explicitly as ``HealthKitFHIRExporter/Record/ElectrocardiogramSymptoms/unreadable``, which GroveHealthKit's `HKElectrocardiogram.correlatedSymptomSamples(from:)` returns. The waveform then keeps its status and carries one member with only the `unknown` data-absent reason. A present status passed with no samples is refused as `symptomsRequired`.
A CDA document carries its bytes in the sample, so it exports as ``HealthKitFHIRExporter/Record/sample(_:)``, or as a file recording (see <doc:#File-backed-recordings>). Read a CDA document's bytes with GroveHealthKit's `HealthKit.readCDADocument(_:)`.
A glasses or contacts prescription converts as a structured `VisionPrescription`; HealthKit supplies no prescriber, so that mandatory reference is stated absent. A logged medication dose converts as a `MedicationAdministration` whose R4 status stays `unknown` while the HealthKit log status and schedule travel beside it. A user-annotated medication is not a sample: box it as ``HealthKitFHIRExporter/Record/AnnotatedMedication`` and export it as ``HealthKitFHIRExporter/Record/userAnnotatedMedication(_:)``. An archived medication is refused, because archival does not establish that use completed or stopped.
A clinical record carries its provider-issued FHIR resource in the sample, but HealthKit keeps the files it stores with the record, such as a clinical note's PDF, in its `HKAttachmentStore`.
Stage such a record's resource with ``HealthKitRecordingFile/clinicalRecordResource(_:relativePath:maximumByteCount:)`` and export it as ``HealthKitFHIRExporter/Record/clinicalRecord(_:attachments:)`` with one ``HealthKitFHIRExporter/Record/ClinicalAttachment`` per file: the record's clinical-record document references the staged resource exactly as the record's file recording does, so the resource never travels inline, and each file becomes an attachment document that appends to it.
GroveHealthKit's `HKObject.copyAttachments(from:into:)` streams every file into a directory and states its size and digests, so a file of any size costs no memory; pass each as an inline ``HealthKitFHIRExporter/Record/ClinicalAttachment/Payload/inline(_:)`` or, for a file you send beside the Bundle, a ``HealthKitFHIRExporter/Record/ClinicalAttachment/Payload/sidecar(path:byteCount:sha1:)`` naming where it goes.
A record whose files cannot be read must not be exported without them: export it once they can be read.
A clinical record that HealthKit stores no files with can also export as ``HealthKitFHIRExporter/Record/sample(_:)`` or as a file recording, which carries only the record's resource; staging a record with files as a file recording is refused as ``HealthKitRecordingFile/RecordingError/clinicalRecordHasAttachments``, and a resource staged for export with its files is refused as a file recording.
A clinical record's sample dates state when HealthKit downloaded it, and a CDA document's state the `effectiveTime` of the document, which HealthKit stores in place of the dates the creating app supplied; neither states the time of the care the document describes. The record states them only as the source document time on its conversion Provenance: a clinical record's with the time zone of its sample, or in UTC with the zone kept as source metadata when it cannot be read; a CDA document's in UTC, since the zone of the creating app does not describe them. Dates no FHIR Period states, such as an end before the start, never cost the document: it exports without a source document time, and without a warning, since the pinned guide registers none for that loss.

```swift
try await exporter.export(records: [.electrocardiogram(ecg, voltages: voltages, symptoms: symptoms)]) { export in
    if let record = export.record {
        try stage(record.json)
    }
}
```

A sample that cannot be exported is refused in place with a ``HealthKitConversionError``, and the call continues.
``HealthKitFHIRExporter/Export/warnings`` lists what a record does not carry although its sample did, each a registered `ProducerDiagnostic`; log them with that record.
`mobile-omission.source-offset` is located at the effective element, such as `Observation.effectiveDateTime`, that is in UTC because the sample named no time zone; a blood-pressure correlation that names none takes the zone its systolic and diastolic members agree on.
`mobile-omission.unmodeled-metadata` is located at `HKSample.metadata`: the sample, or a correlation member, workout event or workout activity it contains, carried metadata its record does not represent.
A source-sample key is represented by its clinical mapping or by the typed source-metadata extension on the primary output. The sync identifier and version are represented only by the writer record of the primary output, never by the extension, and are withheld when the source states no bundle identifier. The extension also preserves supported custom keys and available device metadata that ``HealthKitFHIRExporter/Options/device`` does not omit, even when no recording Device carries it. This preservation does not invent a clinical interpretation or change a mapped value.
Contained metadata remains associated with its owner: a parent key does not represent a same-named key on a correlation member, workout event or activity. A blood-pressure member's zone or manual entry follows the guide's correlation rules; other unrepresented contained keys remain omissions.
``HealthKitFHIRExporter/Export/metadata`` reports counts of preserved, unsupported and intentionally excluded source-sample keys without exposing their values. Unsupported classes and quantities without a supported compatible unit remain observable; no value is silently stringified.
An omission an option chose, such as a route under `.omit`, is never a warning. The keys the metadata option excludes, under `.nonIdentifying` or `.omit`, are reported in the metadata summary separately from conversion failures.
Each export keeps its own warnings; to log a batch without a line per sample, add every export to one ``HealthKitFHIRExporter/WarningReport`` and log its description once.
It names each kind with its HealthKit cause and how many samples of each type raised it.

A retry is exact when it repeats `ExchangeRecord.version`.
A deleted sample is taken back with ``HealthKitFHIRExporter/retract(_:at:receive:)``.
It needs only the deleted object's UUID and the sample type it was reported for; its one target is the source record, recomputed from them, so nothing from the sample's export has to be kept.
HealthKit reports a deletion without its time, so a ``HealthKitFHIRExporter/Deletion`` bounds it: after ``HealthKitFHIRExporter/Deletion/deletedAfter``, the instant the query that produced the previous anchor was issued, which GroveHealthKit's `HealthKitConstraint.handleDeletedObjects(_:ofType:deletedAfter:)` passes, and no later than ``HealthKitFHIRExporter/Deletion/detectedAt``, when the deletion was reported.
With a raw `HKAnchoredObjectQuery`, persist the instant you issue each query beside the anchor it returns, and pass it as `deletedAfter` for the deletions the next query reports.
`sampleType` is the `HKSampleType` the anchored query that reported the deletion ran for.

```swift
guard let type = HealthKitSourceType(sampleType) else {
    return // Never exported, so there is nothing to retract.
}
let deletion = HealthKitFHIRExporter.Deletion(uuid: deletedObject.uuid, sourceType: type, deletedAfter: deletedAfter, detectedAt: reportedAt)
try await exporter.retract([deletion]) { retraction in
    if let record = retraction.record {
        try stage(record.json)
    }
}
```

Each deletion is reported once, as a ``HealthKitFHIRExporter/Retraction``.
A retraction addresses the whole source record: a receiver suppresses every output of every version of it, one only an earlier conversion emitted included.
Its key is the source record alone, so `deletedAfter` and `detectedAt` key nothing, and the first retraction accepted wins.
The target carries the HealthKit UUID as its native record identifier only under the same `nativeIdentifier` option that disclosed it on the export.
A deletion that names no output the exporter can have emitted, such as a workout route while `route` is `.omit`, reports ``HealthKitFHIRExporter/Retraction/Outcome/nothingToRetract``.

`Observation.healthKitSample(syncIdentifier:)`, `ExchangeRecord.healthKitSamples()` and `ExchangeGraph.healthKitSamples()` read a record or a packed Bundle back into HealthKit samples, syncing under the minted source-output identity.
The projection reads an `effectiveDateTime` as an instant and an `effectivePeriod` as the sample's start and end, where the measurement's profile admits that datatype and HealthKit allows the duration, and refuses with a typed error otherwise.

The conformance lane in `Scripts/validate-fhir-conformance.sh` proves this adapter's output against the grove-fhir corpora and the official validator.

## Glossary

| IG term | Swift |
| --- | --- |
| Record | `ExchangeRecord`, delivered as ``HealthKitFHIRExporter/Export/record`` |
| Record version | `RecordVersion`, the conversion Provenance's entry key, repeated in its `grove-record-version` extension |
| Exchange graph | `ExchangeGraph`, the Bundle `ExchangeBundlePacker` packs records into |
| Business identifier | `BusinessIdentifier` |
| Identifier role | `GroveIdentifierRole` on a `RoledIdentifier` |
| Opaque identity | minted by `OpaqueIdentityScope` under `DeploymentIdentifierSystems` |
| Entry key | the `Canonicals.entryKey` extension on each Bundle entry |
| Subject | `Subject` |
| Study enrollment | `StudyEnrollment` |
| Application, host and recording device | `ApplicationDevice`, `HostDevice`, and `RecordingDevice`, whose unit a ``HealthKitFHIRExporter/UnitTokenPolicy`` picks |
| Writer | ``HealthKitFHIRExporter/WriterPolicy/Classification``, answered by a ``HealthKitFHIRExporter/WriterPolicy`` |
| Retraction and target | ``HealthKitFHIRExporter/Retraction``, whose record's Provenance target carries the `Canonicals.retractionTargetRole` extension |
| Governed source identifier | `GovernedSourceIdentifierDisclosurePolicy` |
| Producer diagnostic | `ProducerDiagnostic` from ``HealthKitConversionError/diagnostic`` or ``HealthKitFHIRExporter/Export/warnings`` |

## Topics

### Essentials

- <doc:ConfiguringTheExporter>
- <doc:TheExchangeGraph>

### Exporting

- ``HealthKitFHIRExporter``
- ``HealthKitSourceType``
- ``HealthKitRecordingFile``

### Refusals

- ``HealthKitConversionError``

### Catalog

- ``HealthKitCatalog``

### Reading observations back

- ``HealthKitSampleProjectionError``
- ``HealthKitSampleProjectionFailure``
