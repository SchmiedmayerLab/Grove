# ``GroveHealthKit``

<!--
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#
-->

Access Health data in your Grove app.

## Overview

The Grove HealthKit module enables apps to integrate with Apple's HealthKit system, fetch data, set up long-lived background data collection, and visualize Health-related data.

### Setup

You need to add the Grove HealthKit Swift package to
 [your app in Xcode](https://developer.apple.com/documentation/xcode/adding-package-dependencies-to-your-app) or
 [Swift package](https://developer.apple.com/documentation/xcode/creating-a-standalone-swift-package-with-xcode#Add-a-dependency-on-another-Swift-package).

> Important: If your application is not yet configured to use Grove, follow the
 [Grove setup article](../../Grove/Grove.docc/Initial-Setup.md) and set up the core Grove infrastructure.

### Example

Before you configure the ``HealthKit-class`` module, make sure your `Standard` in your Grove Application conforms to the ``HealthKitConstraint`` protocol to receive HealthKit data.
The ``HealthKitConstraint/handleNewSamples(_:ofType:)`` function is called once for every batch of newly collected HealthKit samples, and the ``HealthKitConstraint/handleDeletedObjects(_:ofType:deletedAfter:)`` function is called once for every batch of deleted HealthKit objects, with the latest instant the deletions are known to follow when Grove has one. Returning confirms that the application has durably accepted the batch and permits Grove to advance its query anchor. Throwing—including cancellation or temporarily unavailable account state—retains the anchor and redelivers the exact delta, so handlers must be idempotent. Grove presents additions before deletions and advances the anchor only after both callbacks succeed. A handler that retains retry-only state can return a ``HealthKitAnchorCommitAction`` to release it after the anchor is durable.
```swift
actor ExampleStandard: Standard, HealthKitConstraint {
    // Add the newly collected HealthKit samples to your application.
    func handleNewSamples<Sample>(
        _ addedSamples: some Collection<Sample> & Sendable,
        ofType sampleType: SampleType<Sample>
    ) async throws -> HealthKitAnchorCommitAction? {
        // ...
        return nil
    }

    // Remove the deleted HealthKit objects from your application.
    func handleDeletedObjects<Sample>(
        _ deletedObjects: some Collection<HKDeletedObject> & Sendable,
        ofType sampleType: SampleType<Sample>,
        deletedAfter: Date?
    ) async throws -> HealthKitAnchorCommitAction? {
        // ...
        return nil
    }
}
```


Then, you can configure the ``HealthKit-class`` module in the configuration section of your `GroveAppDelegate`.
You can, e.g., use ``CollectSamples`` to collect a wide variety of HealthKit data types:
```swift
class ExampleAppDelegate: GroveAppDelegate {
    override var configuration: Configuration {
        Configuration(standard: ExampleStandard()) {
            HealthKit {
                CollectSamples(.activeEnergyBurned)
                CollectSamples(.stepCount, start: .manual)
                CollectSamples(.pushCount, start: .manual)
                CollectSamples(.heartRate, continueInBackground: true)
                CollectSamples(.electrocardiogram, start: .manual)
                RequestReadAccess(quantity: [.bloodOxygen])
            }
        }
    }
}
```

> Tip: See ``SampleType`` for a complete list of supported sample types.

> Important: In order to be able to read Health data, your app's `Info.plist` file must include the `NSHealthShareUsageDescription` key.

## Topics

### Module
- ``HealthKit-swift.class``
- <doc:ModuleConfiguration>

### Health Data Collection
- ``CollectSamples``
- ``HealthDataCollector``
- ``HealthDataCollectorDeliverySetting``

### HealthKit Sample Types
- ``SampleType``
- ``AnySampleType``
- ``SampleTypesCollection``

### Characteristics
- ``HealthKitCharacteristic``
- ``HealthKitCharacteristicProtocol``

### Working with Sleep Analysis Data
- ``SleepSession``
- ``Swift/Collection/splitIntoSleepSessions(threshold:separateBySource:)``

### Working with ECG Data
- ``HealthKit/HKElectrocardiogram/symptoms(from:)``
- ``HealthKit/HKElectrocardiogram/correlatedSymptomSamples(from:)``
- ``HealthKit/HKElectrocardiogram/CorrelatedSymptoms``
- ``HealthKit/HKElectrocardiogram/voltageMeasurements(from:)``
- ``HealthKit/HKElectrocardiogram/rawVoltageMeasurements(from:)``
- ``HealthKit/HKElectrocardiogram/Symptoms``
- ``HealthKit/HKElectrocardiogram/Measurement``
- ``HealthKit/HKElectrocardiogram/correlatedSymptomTypes``

### HealthKit Utilities
- ``HealthKit/HKUnit/*(_:_:)``
- ``HealthKit/HKUnit//(_:_:)``
- ``HealthKit/HKBloodType/allKnownValues``
- ``HealthKit/HKBloodType/displayTitle``
