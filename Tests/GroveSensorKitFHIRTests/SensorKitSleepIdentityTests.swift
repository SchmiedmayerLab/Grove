//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import GroveSensorKitFHIR
import ModelsR4
import Testing


@Suite
struct SensorKitSleepIdentityTests {
    private static let sleepSystem = IdentifierSystem("https://grovealliance.org/fhir/testing/identifiers/sensorkit-sleep-session")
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

    @Test("The sleep-session identifier takes the place of a disclosed record id, so the Observation carries one")
    func sessionIdentifierIsTheOneGovernedIdentifier() async throws {
        let both = (
            native: GovernedSourceIdentifierDisclosurePolicy.authorized(system: Self.nativeSystem),
            sleep: GovernedSourceIdentifierDisclosurePolicy.authorized(system: Self.sleepSystem)
        )
        let named = try await Self.export(
            Self.sleepSession("native-session"), nativeIdentifier: both.native, sleepSessionIdentifier: both.sleep
        )
        #expect(try Self.identifiers(named, system: Self.nativeSystem).isEmpty)
        #expect(try Self.identifiers(named, system: Self.sleepSystem).map { $0.value?.value?.string } == ["native-session"])
        // A session that states no identifier keeps the record id.
        let unnamed = try await Self.export(Self.sleepSession(nil), nativeIdentifier: both.native, sleepSessionIdentifier: both.sleep)
        #expect(try Self.identifiers(unnamed, system: Self.nativeSystem).map { $0.value?.value?.string } == [
            "cd44465f-cb2a-4e5c-a2e3-1d59ee36ba75"
        ])
        #expect(try Self.identifiers(unnamed, system: Self.sleepSystem).isEmpty)
    }

    @Test("A session without a native identifier, or with an empty one, discloses none")
    func absentIdentifierDisclosesNothing() async throws {
        for identifier in [nil, ""] {
            let record = try await Self.export(Self.sleepSession(identifier), sleepSessionIdentifier: .authorized(system: Self.sleepSystem))
            #expect(try Self.identifiers(record, system: Self.sleepSystem).isEmpty)
        }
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
        let visitSystem = SensorFHIRIdentityTestSupport.visitLocationIdentifierSystem
        #expect(throws: SensorKitFHIRExporter.ConfigurationError.sharedIdentifierSystem(visitSystem)) {
            try SensorKitExporterFixtures.exporter(
                SensorKitExporterFixtures.producer(),
                sleepSessionIdentifier: .authorized(system: visitSystem)
            )
        }
    }
}
