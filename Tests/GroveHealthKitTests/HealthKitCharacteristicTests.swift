//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)
import GroveHealthKit
import HealthKit
import Testing


@Suite
struct HealthKitCharacteristicTests {
    /// The value accessors are part of the public interface and need no SPI import.
    @Test
    func readsValuesThroughThePublicInterface() {
        let readBloodType: (HKHealthStore) throws -> HKBloodType = HealthKitCharacteristic.bloodType.value(in:)
        let characteristic: any HealthKitCharacteristicProtocol = HealthKitCharacteristic.dateOfBirthComponents
        guard !HKHealthStore.isHealthDataAvailable() else {
            return
        }
        let healthStore = HKHealthStore()
        #expect(throws: (any Error).self) { try readBloodType(healthStore) }
        #expect(throws: (any Error).self) { try characteristic.value(in: healthStore) }
    }
}
#endif
