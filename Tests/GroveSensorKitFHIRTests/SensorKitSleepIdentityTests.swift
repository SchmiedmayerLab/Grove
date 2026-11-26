//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
#if os(iOS)
import GroveSensorKit
#endif
import GroveSensorKitFHIR
import ModelsR4
#if os(iOS)
import SensorKit
#endif
import Testing


@Suite
struct SensorKitSleepIdentityTests {
    private static let sleepSystem = IdentifierSystem("https://study.example.org/fhir/NamingSystem/sensorkit-sleep-session")
    private static let nativeSystem = IdentifierSystem("https://study.example.org/fhir/NamingSystem/sensorkit-source-record")

    private static func sleepSession(_ identifier: String?, duration: TimeInterval = 3_600) -> SensorKitRecord {
        .sleepSession(SensorKitSleepSessionRecord(
            sourceRecordID: SensorKitSourceRecordID(UUID(uuidString: "cd44465f-cb2a-4e5c-a2e3-1d59ee36ba75")!), // swiftlint:disable:this force_unwrapping
            session: DateInterval(start: SensorKitExporterFixtures.instant.addingTimeInterval(-duration), duration: duration),
            nativeSessionIdentifier: identifier
        ))
    }

    private static func export(
        _ record: SensorKitRecord,
        nativeIdentifier: GovernedSourceIdentifierDisclosurePolicy = .omit,
        sleepSessionIdentifier: GovernedSourceIdentifierDisclosurePolicy
    ) async throws -> ExchangeRecord {
        let exporter = try SensorKitExporterFixtures.exporter(
            SensorKitExporterFixtures.producer(),
            nativeIdentifier: nativeIdentifier,
            sleepSessionIdentifier: sleepSessionIdentifier
        )
        let exports = try await SensorKitExporterFixtures.collect(exporter, [record])
        return try #require(exports.first?.record)
    }

    private static func identifiers(_ record: ExchangeRecord, system: IdentifierSystem) throws -> [Identifier] {
        let observation = try #require(record.graph.observations.first)
        return (observation.identifier ?? []).filter { $0.system?.value?.url.absoluteString == system.rawValue }
    }

    @Test("A disclosed sleep-session identifier is the exact native string, without a type, beside the Grove identity")
    func disclosedIdentifierIsExactAndKeepsTheIdentity() async throws {
        let native = " Exact-Native/Identifier "
        for duration in [0.0, 3_600] {
            let omitted = try await Self.export(Self.sleepSession(native, duration: duration), sleepSessionIdentifier: .omit)
            let disclosed = try await Self.export(
                Self.sleepSession(native, duration: duration),
                sleepSessionIdentifier: .authorized(system: Self.sleepSystem)
            )
            #expect(disclosed.outputFullURLs == omitted.outputFullURLs)
            #expect(try Self.identifiers(omitted, system: Self.sleepSystem).isEmpty)
            let identifiers = try Self.identifiers(disclosed, system: Self.sleepSystem)
            #expect(identifiers.count == 1)
            #expect(identifiers.first?.value?.value?.string == native)
            #expect(identifiers.first?.type == nil)
        }
    }

    @Test("The sleep-session identifier sits beside a disclosed source record identifier, each under its own system")
    func bothDisclosedIdentifiersUseTheirOwnSystems() async throws {
        let record = try await Self.export(
            Self.sleepSession("native-session"),
            nativeIdentifier: .authorized(system: Self.nativeSystem),
            sleepSessionIdentifier: .authorized(system: Self.sleepSystem)
        )
        #expect(try Self.identifiers(record, system: Self.sleepSystem).map { $0.value?.value?.string } == ["native-session"])
        #expect(try Self.identifiers(record, system: Self.nativeSystem).map { $0.value?.value?.string } == [
            "cd44465f-cb2a-4e5c-a2e3-1d59ee36ba75"
        ])
    }

    @Test("A session without a native identifier discloses none")
    func absentIdentifierDisclosesNothing() async throws {
        let record = try await Self.export(Self.sleepSession(nil), sleepSessionIdentifier: .authorized(system: Self.sleepSystem))
        #expect(try Self.identifiers(record, system: Self.sleepSystem).isEmpty)
    }

    @Test("An exporter refuses a sleep-session system that is reserved or shared with the native identifier")
    func exporterRefusesReservedAndSharedSystems() throws {
        let reserved = SensorFHIRIdentityTestSupport.identityScope.systems.sourceRecord
        #expect(throws: SensorKitFHIRExporter.ConfigurationError.reservedIdentifierSystem(reserved)) {
            try SensorKitExporterFixtures.exporter(
                SensorKitExporterFixtures.producer(),
                sleepSessionIdentifier: .authorized(system: reserved)
            )
        }
        #expect(throws: SensorKitFHIRExporter.ConfigurationError.sharedIdentifierSystem(Self.sleepSystem)) {
            try SensorKitExporterFixtures.exporter(
                SensorKitExporterFixtures.producer(),
                nativeIdentifier: .authorized(system: Self.sleepSystem),
                sleepSessionIdentifier: .authorized(system: Self.sleepSystem)
            )
        }
    }
}


#if os(iOS)
@Suite
struct SensorKitSleepPreparationTests {
    private static let instant = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A prepared sleep session keeps its bounds and native identifier, which enters the retry evidence")
    @available(iOS 26, *)
    func preparationKeepsTheSessionAndItsIdentifier() throws {
        let sample = SRSleepSession.SafeRepresentation(
            timestamp: Self.instant, startDate: Self.instant.addingTimeInterval(-3_600), duration: 3_000, identifier: "native"
        )
        let prepared = try SensorKitPreparedStructuredRecord(sleepSession: sample)
        #expect(prepared.nativePayload == nil)
        let identity = SensorKitSourceRecordID(UUID())
        guard case .sleepSession(let record) = try prepared.sensorKitRecord(sourceRecordID: identity) else {
            Issue.record("Expected a sleep session record")
            return
        }
        #expect(record.sourceRecordID == identity)
        #expect(record.session == DateInterval(start: sample.startDate, duration: 3_000))
        #expect(record.nativeSessionIdentifier == "native")
        let renamed = SRSleepSession.SafeRepresentation(
            timestamp: Self.instant, startDate: sample.startDate, duration: 3_000, identifier: "other"
        )
        #expect(try SensorKitPreparedStructuredRecord(sleepSession: renamed).retryEvidence != prepared.retryEvidence)
        #expect(try SensorKitPreparedStructuredRecord(sleepSession: sample).retryEvidence == prepared.retryEvidence)
    }

    @Test("A sleep session without an identifier or with a negative duration")
    @available(iOS 26, *)
    func emptyIdentifierAndNegativeDuration() throws {
        let unnamed = SRSleepSession.SafeRepresentation(timestamp: Self.instant, startDate: Self.instant, duration: 0, identifier: "")
        guard case .sleepSession(let record) = try SensorKitPreparedStructuredRecord(sleepSession: unnamed)
            .sensorKitRecord(sourceRecordID: SensorKitSourceRecordID(UUID())) else {
            Issue.record("Expected a sleep session record")
            return
        }
        #expect(record.nativeSessionIdentifier == nil)
        let negative = SRSleepSession.SafeRepresentation(timestamp: Self.instant, startDate: Self.instant, duration: -1, identifier: "native")
        #expect(throws: SensorKitRecordError.invalidReportDuration(field: "duration")) {
            try SensorKitPreparedStructuredRecord(sleepSession: negative)
        }
    }
}
#endif
