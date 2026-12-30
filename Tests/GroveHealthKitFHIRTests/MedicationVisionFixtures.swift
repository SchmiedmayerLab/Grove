//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
import HealthKit
import ObjectiveC


/// TEST-ONLY builders for vision prescriptions, dose events and user-annotated medications, including classes
/// HealthKit offers no public synthetic initializer for.
enum MedicationVisionFixtures {
    /// The UUID every fixture sample carries unless a test names another.
    static let uuid = GoldenFixtures.uuid(0xA1)
    /// The concept HealthKit-style identifier the medication tests pin.
    static let conceptNativeID = "2f8a51c6-9d34-4e07-b2f1-63c8ad905e12"

    /// A stored glasses prescription with prism, vertex, both pupillary distances and an expiration.
    static func glasses(
        uuid: UUID = uuid,
        expiration: Date? = GoldenFixtures.sampleStart.addingTimeInterval(86_400 * 365),
        metadata: [String: any Sendable]? = GoldenFixtures.timeZoneMetadata // swiftlint:disable:this discouraged_optional_collection
    ) throws -> HKGlassesPrescription {
        let prism = HKVisionPrism(
            verticalAmount: HKQuantity(unit: .prismDiopter(), doubleValue: 1.5),
            verticalBase: .up,
            horizontalAmount: HKQuantity(unit: .prismDiopter(), doubleValue: 2),
            horizontalBase: .in,
            eye: .right
        )
        let millimetres = HKUnit.meterUnit(with: .milli)
        let right = HKGlassesLensSpecification(
            sphere: HKQuantity(unit: .diopter(), doubleValue: -1.25),
            cylinder: HKQuantity(unit: .diopter(), doubleValue: -0.5),
            axis: HKQuantity(unit: .degreeAngle(), doubleValue: 90),
            addPower: HKQuantity(unit: .diopter(), doubleValue: 1),
            vertexDistance: HKQuantity(unit: millimetres, doubleValue: 12),
            prism: prism,
            farPupillaryDistance: HKQuantity(unit: millimetres, doubleValue: 32),
            nearPupillaryDistance: HKQuantity(unit: millimetres, doubleValue: 30)
        )
        let left = HKGlassesLensSpecification(
            sphere: HKQuantity(unit: .diopter(), doubleValue: -1),
            cylinder: nil,
            axis: nil,
            addPower: nil,
            vertexDistance: nil,
            prism: nil,
            farPupillaryDistance: nil,
            nearPupillaryDistance: nil
        )
        let sample = HKGlassesPrescription(
            rightEyeSpecification: right,
            leftEyeSpecification: left,
            dateIssued: GoldenFixtures.sampleStart,
            expirationDate: expiration,
            device: nil,
            metadata: metadata.map { $0 as [String: Any] }
        )
        return try StoredSampleFixtures.stored(sample, uuid: uuid)
    }

    /// A stored contacts prescription.
    static func contacts(uuid: UUID = uuid) throws -> HKContactsPrescription {
        let millimetres = HKUnit.meterUnit(with: .milli)
        let lens = HKContactsLensSpecification(
            sphere: HKQuantity(unit: .diopter(), doubleValue: -2),
            cylinder: nil,
            axis: nil,
            addPower: nil,
            baseCurve: HKQuantity(unit: millimetres, doubleValue: 8.6),
            diameter: HKQuantity(unit: millimetres, doubleValue: 14.2)
        )
        let sample = HKContactsPrescription(
            rightEyeSpecification: lens,
            leftEyeSpecification: nil,
            brand: "Example",
            dateIssued: GoldenFixtures.sampleStart,
            expirationDate: nil,
            device: nil,
            metadata: GoldenFixtures.timeZoneMetadata
        )
        return try StoredSampleFixtures.stored(sample, uuid: uuid)
    }

    /// A stored dose event stating `logStatus` and `scheduleType`.
    @available(iOS 26, macOS 26, watchOS 26, *)
    static func doseEvent(
        logStatus: HKMedicationDoseEvent.LogStatus = .taken,
        scheduleType: HKMedicationDoseEvent.ScheduleType = .schedule,
        uuid: UUID = uuid
    ) throws -> HKMedicationDoseEvent {
        let identifier = try conceptIdentifier()
        let sample: HKMedicationDoseEvent = try StoredSampleFixtures.seriesSample(
            HKMedicationDoseEvent.self,
            sampleType: HKObjectType.medicationDoseEventType(),
            facts: StoredSampleFixtures.SampleFacts(
                uuid: uuid,
                start: GoldenFixtures.sampleStart,
                end: GoldenFixtures.sampleStart,
                device: nil,
                metadata: GoldenFixtures.timeZoneMetadata,
                writer: .unattributed
            )
        )
        try StoredSampleFixtures.restate(sample, with: [
            "logStatus": logStatus.rawValue,
            "logOrigin": scheduleType.rawValue,
            "medicationConceptIdentifier": identifier,
            "scheduledDate": scheduleType == .schedule ? GoldenFixtures.sampleStart : nil,
            "scheduledDoseQuantity": scheduleType == .schedule ? 1 : nil,
            "doseQuantity": 1,
            "doseUnitString": HKUnit.count().unitString
        ])
        return sample
    }

    /// A user-annotated medication, archived or not.
    @available(iOS 26, macOS 26, watchOS 26, *)
    static func medication(archived: Bool = false, nickname: String? = "Morning tablet") throws -> HKUserAnnotatedMedication {
        let identifier = try conceptIdentifier()
        let concept = try initialize(
            HKMedicationConcept.self,
            selector: "initWithHealthConceptIdentifier:displayText:generalForm:relatedCodings:"
        ) { object, sel in
            typealias Method = @convention(c) (AnyObject, Selector, AnyObject, NSString, NSString, NSSet) -> Unmanaged<AnyObject>
            return unsafeBitCast(object.method(for: sel), to: Method.self)(
                object,
                sel,
                identifier,
                "Ibuprofen" as NSString,
                HKMedicationGeneralForm.tablet.rawValue as NSString,
                NSSet()
            ).takeUnretainedValue()
        }
        return try initialize(
            HKUserAnnotatedMedication.self,
            selector: "initWithNickname:isArchived:hasSchedule:medication:"
        ) { object, sel in
            typealias Method = @convention(c) (AnyObject, Selector, NSString?, Bool, Bool, AnyObject) -> Unmanaged<AnyObject>
            return unsafeBitCast(object.method(for: sel), to: Method.self)(
                object,
                sel,
                nickname as NSString?,
                archived,
                true,
                concept
            ).takeUnretainedValue()
        }
    }

    /// A medication-domain concept identifier whose private underlying id is ``conceptNativeID``.
    @available(iOS 26, macOS 26, watchOS 26, *)
    static func conceptIdentifier() throws -> HKHealthConceptIdentifier {
        try initialize(HKHealthConceptIdentifier.self, selector: "initWithDomain:underlyingIdentifier:") { object, sel in
            typealias Method = @convention(c) (AnyObject, Selector, NSString, NSString) -> Unmanaged<AnyObject>
            return unsafeBitCast(object.method(for: sel), to: Method.self)(
                object,
                sel,
                HKHealthConceptDomain.medication.rawValue as NSString,
                conceptNativeID as NSString
            ).takeUnretainedValue()
        }
    }

    /// Calls a private Objective-C initializer. Production conversion never does this.
    private static func initialize<Object: NSObject>(
        _ type: Object.Type,
        selector: String,
        call: (NSObject, Selector) -> AnyObject
    ) throws -> Object {
        guard let allocated = class_createInstance(type, 0) as? NSObject else {
            throw StoredSampleFixtures.FixtureError.classNotConstructible(String(describing: type))
        }
        let sel = NSSelectorFromString(selector)
        guard allocated.responds(to: sel), let object = call(allocated, sel) as? Object else {
            throw StoredSampleFixtures.FixtureError.classNotConstructible("\(type) \(selector)")
        }
        return object
    }
}

#endif
