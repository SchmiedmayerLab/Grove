//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import CoreFoundation
import Foundation
import GroveFHIRContract
import HealthKit
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitAssembly {
    /// What a sample says about its origin, resolved once under the exporter's policies: the hardware it was measured on,
    /// who wrote it, and which clear identifiers travel.
    struct SourceFacts {
        let recordingDevice: RecordingDevice?
        let writer: ExchangeWriterDraft?
        /// The extensions the source entity of the conversion Provenance carries: the source revision, unless the
        /// writer states it or the source policy omits it, then the source document time of a clinical record or CDA
        /// document.
        let sourceExtensions: [Extension]
        /// The sample metadata keys the source extensions carry: the time zone a source document time names.
        let sourceMetadataKeys: Set<String>
        let nativeIdentifiers: [Identifier]
        let writerRecord: ExchangeOutputDraft.WriterRecord?
        /// Whether the deployment discloses readable identifiers but the writing source's bundle identifier cannot name
        /// the system of the record's sync identifier, so its text is not exported.
        let withholdsSyncIdentifier: Bool
        let wasUserEntered: Bool

        /// The facts of `sample`, whose metadata `metadata` bridged once, under what the policies answered for it. The
        /// record states `revisionOverride` in place of the sample's own revision when one is given.
        init(
            _ sample: HKSample,
            metadata: HealthKitSampleMetadata,
            policies: HealthKitFHIRExporter.ResolvedPolicies,
            disclosure: Disclosure,
            revisionOverride: HKSourceRevision? = nil
        ) throws {
            let revision = revisionOverride ?? sample.sourceRevision
            var device = sample.device.map(RecordingDevice.init) ?? RecordingDevice()
            device.fill(from: metadata)
            device.keep(disclosure.deviceFacts)
            // Every `HKDevice` is a Device while the policy includes every fact. Under a policy that omits facts, a Device
            // with no fact left is not stated, whatever unit token the sample has.
            let includesEveryFact = disclosure.deviceFacts.count == HealthKitFHIRExporter.DeviceFact.allCases.count
            if device.hasFacts || (includesEveryFact && sample.device != nil) {
                device.identifyUnit(token: policies.unitToken, writer: revision.source)
                self.recordingDevice = device
            } else {
                self.recordingDevice = nil
            }
            self.writer = try Self.writer(revision, classification: policies.writer)
            let sourceRevision = self.writer == nil ? Self.sourceRevision(revision, facts: disclosure.sourceFacts) : nil
            let documentTime = Self.sourceDocumentTime(of: sample, metadata: metadata)
            self.sourceExtensions = [sourceRevision, documentTime?.extension].compactMap(\.self)
            self.sourceMetadataKeys = documentTime?.namesZone == true ? [HKMetadataKeyTimeZone] : []
            let writerRecord = try Self.writerRecord(metadata: metadata.values, writerApplication: revision.source.bundleIdentifier)
            self.writerRecord = writerRecord
            // The sync identifier's system extends the native identifier's, so it is disclosed only beside the UUID.
            let nativeIdentifier = disclosure.nativeIdentifier
            let syncIdentifier = disclosure.syncIdentifier ? writerRecord.flatMap(nativeIdentifier.syncIdentifier) : nil
            let uuid = nativeIdentifier.identifier(for: sample.uuid.uuidString.lowercased())
            self.nativeIdentifiers = [uuid, syncIdentifier].compactMap(\.self)
            self.withholdsSyncIdentifier = disclosure.syncIdentifier && writerRecord != nil && syncIdentifier == nil
            self.wasUserEntered = metadata.wasUserEntered
        }

        /// The facts of a record that is no sample: no device, writer or revision, and the native id disclosed only
        /// when the options authorize it.
        init(nativeRecordID: String, disclosure: Disclosure) {
            recordingDevice = nil
            writer = nil
            sourceExtensions = []
            sourceMetadataKeys = []
            nativeIdentifiers = [disclosure.nativeIdentifier.identifier(for: nativeRecordID)].compactMap(\.self)
            writerRecord = nil
            withholdsSyncIdentifier = false
            wasUserEntered = false
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitAssembly.SourceFacts {
    /// What an exporter's options disclose about every sample's origin, resolved once per exporter: a custom source or
    /// device policy is asked once per fact, so every record of the exporter gets the same answer.
    struct Disclosure: Sendable {
        /// ``HealthKitFHIRExporter/Options/nativeIdentifier`` with its system resolved for the store.
        let nativeIdentifier: GovernedSourceIdentifierDisclosurePolicy
        /// Whether the sync identifier text is disclosed: its option is authorized and so is the UUID, whose system
        /// its own extends.
        let syncIdentifier: Bool
        let sourceFacts: Set<HealthKitFHIRExporter.SourceFact>
        let deviceFacts: Set<HealthKitFHIRExporter.DeviceFact>
        /// The device metadata keys whose fact the device policy omits: neither stated, preserved nor withheld.
        let omittedDeviceKeys: Set<String>

        init(_ options: HealthKitFHIRExporter.Options, scope: ExchangeEnvelope.Scope) {
            let nativeIdentifier = options.nativeIdentifier.policy(in: scope.repositoryScope, identityScope: scope.identityScope)
            let deviceFacts = options.device.includedFacts
            self.nativeIdentifier = nativeIdentifier
            self.syncIdentifier = options.syncIdentifier == .authorized && nativeIdentifier.isAuthorized
            self.sourceFacts = options.source.includedFacts
            self.deviceFacts = deviceFacts
            self.omittedDeviceKeys = Set(RecordingDevice.metadataKeyFacts.filter { !deviceFacts.contains($0.value) }.keys)
        }
    }
}


// MARK: - Source document time

@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitAssembly.SourceFacts {
    /// The source document time of a clinical record or CDA document, and whether it names the sample's time zone;
    /// `nil` for a sample of any other class, and for one whose dates no FHIR Period states.
    ///
    /// The basis is the one whose source class the sample is: a clinical record's download, or the `effectiveTime` a
    /// CDA document states, which HealthKit stores in place of the dates the creating app supplied. The period states
    /// the sample's start and end at the half-even millisecond. A clinical record's has the offset of the zone the sample
    /// states, which both endpoints then name in a `timezone` extension. A CDA document's is always in UTC: the zone of the
    /// creating app does not describe the time the document states, so it stays source metadata. The dates describe the
    /// source document, never the care it records, so no other element of the record states them.
    ///
    /// The time is provenance, so it never costs the document. With a zone that cannot be read, or that gives an endpoint
    /// no FHIR date-time, the period is in UTC. With an end before the start, or an endpoint with no FHIR date-time in UTC
    /// either, the record states no source document time; the pinned guide registers no warning for that loss. Either way
    /// the zone stays source metadata.
    static func sourceDocumentTime(
        of sample: HKSample,
        metadata: HealthKitSampleMetadata
    ) -> (extension: Extension, namesZone: Bool)? {
        #if os(watchOS)
        return nil
        #else
        let basis: HealthKitSourceDocumentTime.Basis
        let zone: TimeZone?
        switch sample {
        case is HKClinicalRecord:
            basis = .clinicalRecordDownload
            zone = try? metadata.timeZone()
        case is HKCDADocumentSample:
            basis = .cdaDocumentEffectiveTime
            zone = nil
        default:
            return nil
        }
        guard (try? EffectiveRule.interval(nonZero: false).admitsPeriod(from: sample.startDate, to: sample.endDate)) == true else {
            return nil
        }
        let zonedPeriod = zone.flatMap { try? HealthKitEffectiveTime.period(start: sample.startDate, end: sample.endDate, zone: $0) }
        guard let period = zonedPeriod ?? (try? HealthKitEffectiveTime.period(start: sample.startDate, end: sample.endDate, zone: nil)) else {
            return nil
        }
        let time = Extension(
            extension: [
                Extension(url: "basis", value: .code(basis.rawValue.asFHIRStringPrimitive())),
                Extension(url: "period", value: .period(period))
            ],
            url: HealthKitSourceDocumentTime.extensionURL
        )
        return (time, zonedPeriod != nil)
        #endif
    }
}


// MARK: - Recording device

@available(iOS 18, macOS 15, watchOS 11, *)
extension RecordingDevice {
    /// The fact each device metadata key supplies.
    fileprivate static let metadataKeyFacts: [String: HealthKitFHIRExporter.DeviceFact] = [
        HKMetadataKeyDeviceSerialNumber: .serialNumber,
        HKMetadataKeyDeviceName: .name,
        HKMetadataKeyDeviceManufacturerName: .manufacturer,
        HKMetadataKeyUDIDeviceIdentifier: .udiDeviceIdentifier,
        HKMetadataKeyUDIProductionIdentifier: .udiProductionIdentifier
    ]

    /// Whether the device states at least one fact. Descriptive facts can name source hardware without asserting a stable
    /// physical-unit identity.
    fileprivate var hasFacts: Bool {
        [
            name, manufacturer, model, hardwareVersion, firmwareVersion, softwareVersion, localIdentifier,
            udiDeviceIdentifier, udiProductionIdentifier, serialNumber
        ].contains { $0 != nil }
    }

    /// The hardware `device` names, with every fact it states.
    fileprivate init(_ device: HKDevice) {
        self.init()
        name = device.name?.nonBlank
        manufacturer = device.manufacturer?.nonBlank
        model = device.model?.nonBlank
        hardwareVersion = device.hardwareVersion?.nonBlank
        firmwareVersion = device.firmwareVersion?.nonBlank
        softwareVersion = device.softwareVersion?.nonBlank
        localIdentifier = device.localIdentifier?.nonBlank
        udiDeviceIdentifier = device.udiDeviceIdentifier?.nonBlank
    }

    /// Fills what `HKDevice` left absent from the sample's device metadata keys: an `HKDevice` property wins, and the serial
    /// number and the UDI production identifier come only from their keys. A value that is no text states nothing.
    fileprivate mutating func fill(from metadata: HealthKitSampleMetadata) {
        func stated(_ key: String) -> String? {
            (metadata.values[key] as? String)?.nonBlank
        }
        name = name ?? stated(HKMetadataKeyDeviceName)
        manufacturer = manufacturer ?? stated(HKMetadataKeyDeviceManufacturerName)
        udiDeviceIdentifier = udiDeviceIdentifier ?? stated(HKMetadataKeyUDIDeviceIdentifier)
        udiProductionIdentifier = stated(HKMetadataKeyUDIProductionIdentifier)
        serialNumber = stated(HKMetadataKeyDeviceSerialNumber)
    }

    /// Clears every fact not among `facts`, whichever of `HKDevice` and the metadata supplied it.
    fileprivate mutating func keep(_ facts: Set<HealthKitFHIRExporter.DeviceFact>) {
        func kept(_ fact: HealthKitFHIRExporter.DeviceFact, _ value: String?) -> String? {
            facts.contains(fact) ? value : nil
        }
        name = kept(.name, name)
        manufacturer = kept(.manufacturer, manufacturer)
        model = kept(.model, model)
        hardwareVersion = kept(.hardwareVersion, hardwareVersion)
        firmwareVersion = kept(.firmwareVersion, firmwareVersion)
        softwareVersion = kept(.softwareVersion, softwareVersion)
        localIdentifier = kept(.localIdentifier, localIdentifier)
        udiDeviceIdentifier = kept(.udiDeviceIdentifier, udiDeviceIdentifier)
        udiProductionIdentifier = kept(.udiProductionIdentifier, udiProductionIdentifier)
        serialNumber = kept(.serialNumber, serialNumber)
    }

    /// States `token` as the unit `writer` assigned it: without a writer's bundle identifier the record names hardware, not
    /// a unit.
    fileprivate mutating func identifyUnit(token: String?, writer: HKSource) {
        tokenScope = writer.bundleIdentifier.nonBlank
        stableUnitToken = tokenScope == nil ? nil : token
    }

    /// The fact the device states in the element the guide gives the device metadata key `key`, or `nil` for any other key.
    func statedFact(forMetadataKey key: String) -> String? {
        switch key {
        case HKMetadataKeyDeviceSerialNumber: serialNumber
        case HKMetadataKeyDeviceName: name
        case HKMetadataKeyDeviceManufacturerName: manufacturer
        case HKMetadataKeyUDIDeviceIdentifier: udiDeviceIdentifier
        case HKMetadataKeyUDIProductionIdentifier: udiProductionIdentifier
        default: nil
        }
    }
}


// MARK: - Writer

@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitAssembly.SourceFacts {
    private static func writer(
        _ revision: HKSourceRevision,
        classification: HealthKitFHIRExporter.WriterPolicy.Classification
    ) throws -> ExchangeWriterDraft? {
        switch classification {
        case .omit:
            return nil
        case .application:
            guard let name = revision.source.name.nonBlank,
                  let bundleIdentifier = revision.source.bundleIdentifier.nonBlank else {
                return nil
            }
            let version = revision.version?.nonBlank
            do {
                return ExchangeWriterDraft(
                    application: try ApplicationDevice(name: name, bundleIdentifier: bundleIdentifier, version: "unknown", build: version),
                    host: try HostDevice(
                        operatingSystemVersion: operatingSystemVersion(revision.operatingSystemVersion),
                        productType: revision.productType?.nonBlank
                    ),
                    statesVersion: false
                )
            } catch {
                throw HealthKitConversionError.sourceApplicationInvalid
            }
        }
    }

    private static func operatingSystemVersion(_ version: OperatingSystemVersion) -> String {
        "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}


// MARK: - Writer record

@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitAssembly.SourceFacts {
    /// Apple's paired sync metadata, validated independently of source attribution. A valid pair
    /// without an attributable writer stays omitted rather than being assigned to an invented writer.
    static func writerRecord(metadata: [String: Any], writerApplication: String) throws -> ExchangeOutputDraft.WriterRecord? {
        let identifierValue = metadata[HKMetadataKeySyncIdentifier]
        let versionValue = metadata[HKMetadataKeySyncVersion]
        guard identifierValue != nil || versionValue != nil else {
            return nil
        }
        guard let syncIdentifier = identifierValue as? String, !syncIdentifier.isEmpty else {
            throw HealthKitConversionError.ValueFailure.invalidMetadataValue(.syncIdentifier)
        }
        guard let versionValue else {
            throw HealthKitConversionError.ValueFailure.invalidMetadataValue(.syncVersion)
        }
        let version = try canonicalSyncVersion(versionValue)
        guard !writerApplication.isEmpty else {
            return nil
        }
        return ExchangeOutputDraft.WriterRecord(writerApplication: writerApplication, syncIdentifier: syncIdentifier, version: version)
    }

    private static func canonicalSyncVersion(_ value: Any) throws -> String {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              var decimal = Decimal(string: number.stringValue, locale: Locale(identifier: "en_US_POSIX")),
              !decimal.isNaN,
              decimal >= 0 else {
            throw HealthKitConversionError.ValueFailure.invalidMetadataValue(.syncVersion)
        }
        var integral = Decimal()
        NSDecimalRound(&integral, &decimal, 0, .down)
        guard integral == decimal else {
            throw HealthKitConversionError.ValueFailure.invalidMetadataValue(.syncVersion)
        }
        return NSDecimalString(&integral, Locale(identifier: "en_US_POSIX"))
    }
}


// MARK: - Readable sync identifier

extension GovernedSourceIdentifierDisclosurePolicy {
    /// Whether this policy discloses clear source identifiers.
    var isAuthorized: Bool {
        if case .authorized = self { true } else { false }
    }

    /// Whether path segments appended to `system` extend its path: it names an authority and has no query and no
    /// fragment. A `urn:oid:` or `urn:uuid:` system has no path to extend, and after a query or fragment the segments
    /// would land in it.
    static func acceptsSyncIdentifierPath(_ system: IdentifierSystem) -> Bool {
        guard let components = URLComponents(string: system.rawValue) else {
            return false
        }
        return components.percentEncodedHost != nil
            && components.percentEncodedQuery == nil
            && components.percentEncodedFragment == nil
    }

    /// The readable HealthKit sync identifier of one writer record: the exact sync identifier text, typed
    /// `healthkit-sync-id`, under the authorized store-scoped system followed by the `healthkit-sync-identifier` path
    /// segment and the writing application's bundle identifier. Equal text from another writing application or another
    /// store has another system (HealthKit guide `mapping.md`, readable sync identifier).
    ///
    /// It is nil when the deployment omits clear source identifiers, and when the bundle identifier is no writer segment:
    /// it is never escaped, encoded or substituted.
    func syncIdentifier(for record: ExchangeOutputDraft.WriterRecord) -> Identifier? {
        guard case let .authorized(system, _) = self, HealthKitContract.isSyncIdentifierWriterSegment(record.writerApplication) else {
            return nil
        }
        let syncIdentifierSystem = HealthKitContract.syncIdentifierSystemPrefix(in: system.rawValue) + record.writerApplication
        return Identifier(
            system: FHIRPrimitive(FHIRURI(stringLiteral: syncIdentifierSystem)),
            type: CodeableConcept(coding: [
                Coding(
                    code: HealthKitContract.syncIdentifierTypeCode.asFHIRStringPrimitive(),
                    system: HealthKitContract.syncIdentifierTypeSystem
                )
            ]),
            value: record.syncIdentifier.asFHIRStringPrimitive()
        )
    }
}

#endif
