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
    /// The value accessors are part of the public interface: this file compiles without an SPI import.
    /// Reading a value needs authorization, so the test does not call them.
    @Test
    func valueAccessorsArePublic() {
        let readBloodType: (HKHealthStore) throws -> HKBloodType = HealthKitCharacteristic.bloodType.value(in:)
        let characteristic: any HealthKitCharacteristicProtocol = HealthKitCharacteristic.dateOfBirthComponents
        let readDateOfBirth: (HKHealthStore) throws -> Any = { try characteristic.value(in: $0) }
        #expect(characteristic.hkType == HKCharacteristicType(.dateOfBirth))
        _ = (readBloodType, readDateOfBirth)
    }
}
#endif
