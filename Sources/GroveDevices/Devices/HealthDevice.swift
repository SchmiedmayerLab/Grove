//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import HealthKit


/// A generic Bluetooth Health device.
@available(iOS 18, macOS 15, watchOS 11, *)
public protocol HealthDevice: GenericDevice {
    /// The HealthKit device description.
    var hkDevice: HKDevice { get }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthDevice {
    /// The HealthKit device description.
    ///
    /// Default implementation using the `DeviceInformationService`.
    /// The name is `"Generic Device"` if the device reports neither a name nor any device information.
    public var hkDevice: HKDevice {
        let name = name
        let manufacturer = deviceInformation.manufacturerName
        let model = deviceInformation.modelNumber
        let hardwareVersion = deviceInformation.hardwareRevision
        let firmwareVersion = deviceInformation.firmwareRevision
        let softwareVersion = deviceInformation.softwareRevision
        // HealthKit treats an empty string like `nil`, and raises an exception that Swift can't catch if a device has no details at all.
        let hasDetails = [name, manufacturer, model, hardwareVersion, firmwareVersion, softwareVersion].contains { $0?.isEmpty == false }
        return HKDevice(
            name: hasDetails ? name : "Generic Device",
            manufacturer: manufacturer,
            model: model,
            hardwareVersion: hardwareVersion,
            firmwareVersion: firmwareVersion,
            softwareVersion: softwareVersion,
            localIdentifier: nil,
            udiDeviceIdentifier: nil
        )
    }
}
