//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveFHIRContract
@testable import GroveSensorKitFHIR
import Testing


@Suite
struct SensorKitFHIRCatalogTests {
    @Test
    func inventoryIsCompleteSortedAndTruthful() {
        let catalog = SensorKitCatalog.current
        let tokens = catalog.entries.map(\.sourceToken)

        #expect(catalog.schemaVersion == 0)
        #expect(catalog.version == "0.10.0")
        #expect(catalog.fhirVersion == "4.0.1")
        #expect(tokens == tokens.sorted())
        #expect(Set(tokens).count == 24)
        #expect(catalog.entries.count { $0.scope == .catalogBaseline } == 20)
        #expect(catalog.entries.count { $0.scope == .stableAddition } == 4)
    }

    @Test
    func onlyLosslessStructuredShapesClaimSupport() {
        let catalog = SensorKitCatalog.current
        let supported: [String: SensorKitStructuredContract] = Dictionary(
            uniqueKeysWithValues: catalog.entries.compactMap { entry in
                guard entry.status == .supported else {
                    return nil
                }
                return entry.structuredContract.map { (entry.sourceToken, $0) }
            }
        )

        #expect(supported == [
            "SRSensor.electrocardiogram": .electrocardiogram,
            "SRSensor.rotationRate": .sampledData
        ])
        // The SDK 27.2 headphone sensors are recorded exactly; the earlier stable additions have no raw contract.
        #expect(catalog.entries.filter { $0.scope != .catalogBaseline && !$0.rawProfiles.isEmpty }.map(\.sourceToken) == [
            "SRSensor.headphoneMotion",
            "SRSensor.headphoneSettings"
        ])
        #expect(catalog.entries.filter { $0.scope == .catalogBaseline }.allSatisfy {
            !$0.rawProfiles.isEmpty
        })
        #expect(catalog.entries.filter { $0.status == .platformExclusive }.map(\.sourceToken) == [
            "SRSensor.accelerometer",
            "SRSensor.deviceUsageReport",
            "SRSensor.keyboardMetrics",
            "SRSensor.messagesUsageReport",
            "SRSensor.onWristState",
            "SRSensor.phoneUsageReport",
            "SRSensor.photoplethysmogram",
            "SRSensor.sleepSessions",
            "SRSensor.visits",
            "SRSensor.wristTemperature"
        ])
    }

    @Test
    func everyAdmittedRawRowDeclaresItsRegistryFormats() throws {
        let catalog = SensorKitCatalog.current

        #expect(catalog.entries.allSatisfy { $0.rawProfiles.isEmpty == $0.rawFormats.isEmpty })
        let formats: [String: [RegisteredRecordingFormat]] = Dictionary(
            uniqueKeysWithValues: catalog.entries.map { ($0.sourceTypeCode, $0.rawFormats) }
        )
        #expect(formats["accelerometer"] == [.triaxialAccelerationSamples])
        #expect(formats["ppg"] == [.photoplethysmogramSamples])
        #expect(formats["device-usage"] == [.sensorSampleCollectionBundle, .nativeRecordingJSON])
        #expect(formats["keyboard-metrics"] == [.nativeRecordingJSON])
        #expect(formats["sleep-sessions"]?.isEmpty == true)
    }
}
