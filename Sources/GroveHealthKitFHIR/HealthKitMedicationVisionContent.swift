//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
import GroveFHIRContract
import HealthKit
import ModelsR4


/// Builds the MedicationStatement, MedicationAdministration and VisionPrescription the catalog admits for the three
/// HealthKit types that convert as structured clinical outputs, not as Observations or documents.
@available(iOS 18, macOS 15, watchOS 11, *)
enum HealthKitMedicationVisionContent {
    /// A quantity read in `unit`, as the wire decimal the profiles admit.
    static func decimal(_ quantity: HKQuantity, unit: HKUnit) throws(HealthKitConversionError.ValueFailure) -> FHIRPrimitive<FHIRDecimal> {
        guard quantity.is(compatibleWith: unit) else {
            throw .shapeInvalid
        }
        do {
            return try GroveFHIRDecimal(quantity.doubleValue(for: unit)).primitive
        } catch GroveFHIRDecimalError.nonFinite {
            throw .outsideDomain
        } catch {
            throw .shapeInvalid
        }
    }

    /// A UCUM quantity of `value` in `unit`.
    static func quantity(_ value: Double, unit: String, code: String) throws -> Quantity {
        var quantity = Quantity(
            code: code.asFHIRStringPrimitive(),
            system: Canonicals.ucum,
            unit: unit.asFHIRStringPrimitive()
        )
        quantity.value = try GroveFHIRDecimal(value).primitive
        return quantity
    }

    /// The zone `sample` names in metadata, if any valid one.
    static func zone(of sample: HKSample, metadata: HealthKitSampleMetadata) -> TimeZone? {
        (metadata.values[HKMetadataKeyTimeZone] as? String).flatMap(TimeZone.init(identifier:))
            ?? (sample.metadata?[HKMetadataKeyTimeZone] as? String).flatMap(TimeZone.init(identifier:))
    }
}


// MARK: - Vision prescription

@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitMedicationVisionContent {
    /// The VisionPrescription of a glasses or contacts sample. A bare `HKVisionPrescription` carries no lens
    /// specifications, so it is refused as the wrong shape.
    static func visionPrescription(
        _ sample: HKSample,
        metadata: HealthKitSampleMetadata
    ) throws -> VisionPrescription {
        let lenses = try lensSpecifications(of: sample)
        let zone = Self.zone(of: sample, metadata: metadata)
        let issued = try HealthKitEffectiveTime.dateTime(
            (sample as? HKVisionPrescription)?.dateIssued ?? sample.startDate,
            zone: zone
        )
        var prescription = VisionPrescription(
            created: issued,
            dateWritten: issued,
            lensSpecification: lenses,
            meta: Meta(profile: [Profile.healthkitVisionPrescription]),
            patient: Reference(),
            prescriber: absentPrescriber(),
            status: FHIRPrimitive(.active)
        )
        var extensions = [HealthKitSourceType.visionPrescription.lineage]
        if let expiration = (sample as? HKVisionPrescription)?.expirationDate {
            extensions.append(
                Extension(
                    url: Canonicals.healthKitVisionPrescriptionExpiration,
                    value: .dateTime(try HealthKitEffectiveTime.dateTime(expiration, zone: zone))
                )
            )
        }
        prescription.extension = extensions
        return prescription
    }

    /// The mandatory prescriber HealthKit does not supply, stated absent rather than invented.
    private static func absentPrescriber() -> Reference {
        Reference(extension: [
            Extension(url: Canonicals.dataAbsentReason, value: .code(DataAbsentReason.unknown.rawValue.asFHIRStringPrimitive()))
        ])
    }

    /// One lens specification per eye the sample carries; none is a shape the mapping cannot name.
    private static func lensSpecifications(of sample: HKSample) throws -> [VisionPrescriptionLensSpecification] {
        if let glasses = sample as? HKGlassesPrescription {
            return try eyes(right: glasses.rightEye, left: glasses.leftEye) { spec, eye in
                try glassesLens(spec, eye: eye)
            }
        }
        if let contacts = sample as? HKContactsPrescription {
            return try eyes(right: contacts.rightEye, left: contacts.leftEye) { spec, eye in
                try contactsLens(spec, eye: eye, brand: contacts.brand)
            }
        }
        throw HealthKitConversionError.ValueFailure.shapeInvalid
    }

    private static func eyes<Spec>(
        right: Spec?,
        left: Spec?,
        lens: (Spec, VisionEyes) throws -> VisionPrescriptionLensSpecification
    ) throws -> [VisionPrescriptionLensSpecification] {
        var lenses: [VisionPrescriptionLensSpecification] = []
        if let right {
            lenses.append(try lens(right, .right))
        }
        if let left {
            lenses.append(try lens(left, .left))
        }
        guard !lenses.isEmpty else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        return lenses
    }

    private static func glassesLens(_ spec: HKGlassesLensSpecification, eye: VisionEyes) throws -> VisionPrescriptionLensSpecification {
        var lens = try commonLens(spec, eye: eye, product: .lens)
        var extensions: [Extension] = []
        if let vertex = spec.vertexDistance {
            extensions.append(try millimetre(vertex, url: Canonicals.healthKitLensVertexDistance))
        }
        if let far = spec.farPupillaryDistance {
            extensions.append(try millimetre(far, url: Canonicals.healthKitLensFarPupillaryDistance))
        }
        if let near = spec.nearPupillaryDistance {
            extensions.append(try millimetre(near, url: Canonicals.healthKitLensNearPupillaryDistance))
        }
        lens.extension = extensions.isEmpty ? nil : extensions
        if let prism = spec.prism {
            lens.prism = try splitPrism(prism)
        }
        return lens
    }

    private static func contactsLens(
        _ spec: HKContactsLensSpecification,
        eye: VisionEyes,
        brand: String
    ) throws -> VisionPrescriptionLensSpecification {
        var lens = try commonLens(spec, eye: eye, product: .contact)
        if !brand.isEmpty {
            lens.brand = brand.asFHIRStringPrimitive()
        }
        let millimetres = HKUnit.meterUnit(with: .milli)
        if let curve = spec.baseCurve {
            lens.backCurve = try decimal(curve, unit: millimetres)
        }
        if let diameter = spec.diameter {
            lens.diameter = try decimal(diameter, unit: millimetres)
        }
        return lens
    }

    private static func commonLens(
        _ spec: HKLensSpecification,
        eye: VisionEyes,
        product: ExampleVisionPrescriptionProductCodes
    ) throws -> VisionPrescriptionLensSpecification {
        var lens = VisionPrescriptionLensSpecification(
            eye: FHIRPrimitive(eye),
            product: CodeableConcept(coding: [Coding(product.rawValue, system: Canonicals.visionPrescriptionProductCodeSystem)])
        )
        lens.sphere = try decimal(spec.sphere, unit: .diopter())
        if let cylinder = spec.cylinder {
            lens.cylinder = try decimal(cylinder, unit: .diopter())
        }
        if let axis = spec.axis {
            lens.axis = try axisValue(axis)
        }
        if let add = spec.addPower {
            lens.add = try decimal(add, unit: .diopter())
        }
        return lens
    }

    /// Axis is an integer degree. A non-integral reading is refused as the wrong shape.
    private static func axisValue(_ quantity: HKQuantity) throws -> FHIRPrimitive<FHIRInteger> {
        guard quantity.is(compatibleWith: .degreeAngle()) else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        let degrees = quantity.doubleValue(for: .degreeAngle())
        guard degrees.isFinite, degrees == degrees.rounded(), degrees >= Double(Int32.min), degrees <= Double(Int32.max) else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        return FHIRPrimitive(FHIRInteger(Int32(degrees)))
    }

    /// One HealthKit prism becomes its vertical and horizontal components; a zero amount or a base of none is omitted.
    private static func splitPrism(_ prism: HKVisionPrism) throws -> [VisionPrescriptionLensSpecificationPrism] {
        var components: [VisionPrescriptionLensSpecificationPrism] = []
        if let vertical = try prismComponent(prism.verticalAmount, base: prism.verticalBase, allowed: [.up, .down]) {
            components.append(vertical)
        }
        if let horizontal = try prismComponent(prism.horizontalAmount, base: prism.horizontalBase, allowed: [.in, .out]) {
            components.append(horizontal)
        }
        return components
    }

    private static func prismComponent(
        _ amount: HKQuantity,
        base: HKPrismBase,
        allowed: Set<HKPrismBase>
    ) throws -> VisionPrescriptionLensSpecificationPrism? {
        guard amount.is(compatibleWith: .prismDiopter()) else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        let value = amount.doubleValue(for: .prismDiopter())
        guard value.isFinite else {
            throw HealthKitConversionError.ValueFailure.outsideDomain
        }
        if value == 0 || base == .none {
            return nil
        }
        guard allowed.contains(base), let visionBase = visionBase(base) else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        return VisionPrescriptionLensSpecificationPrism(
            amount: try GroveFHIRDecimal(value).primitive,
            base: FHIRPrimitive(visionBase)
        )
    }

    private static func visionBase(_ base: HKPrismBase) -> VisionBase? {
        switch base {
        case .up: .up
        case .down: .down
        case .in: .in
        case .out: .out
        default: nil
        }
    }

    private static func millimetre(_ quantity: HKQuantity, url: FHIRPrimitive<FHIRURI>) throws -> Extension {
        let millimetres = HKUnit.meterUnit(with: .milli)
        guard quantity.is(compatibleWith: millimetres) else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        return Extension(
            url: url,
            value: .quantity(try Self.quantity(quantity.doubleValue(for: millimetres), unit: "mm", code: "mm"))
        )
    }
}


// MARK: - Dose event

@available(iOS 26, macOS 26, watchOS 26, *)
extension HealthKitMedicationVisionContent {
    /// The MedicationAdministration of one logged dose. R4 status is `unknown`: the catalog maps no log-status case
    /// onto it. The log status and the schedule travel beside that status as HealthKit-coded facts.
    static func medicationAdministration(
        _ event: HKMedicationDoseEvent,
        metadata: HealthKitSampleMetadata,
        medication: Identifier
    ) throws -> MedicationAdministration {
        let zone = Self.zone(of: event, metadata: metadata)
        var administration = MedicationAdministration(
            effective: .period(try HealthKitEffectiveTime.period(start: event.startDate, end: event.endDate, zone: zone)),
            medication: .reference(Reference(identifier: medication)),
            meta: Meta(profile: [Profile.healthkitMedicationDoseEvent]),
            status: FHIRPrimitive(.unknown),
            subject: Reference()
        )
        if let dose = event.doseQuantity {
            administration.dosage = MedicationAdministrationDosage(dose: try doseQuantity(dose, unit: event.unit))
        }
        administration.extension = [
            HealthKitSourceType.medicationDoseEvent.lineage,
            try logStatus(event.logStatus),
            try schedule(event, zone: zone)
        ]
        return administration
    }

    private static func logStatus(_ status: HKMedicationDoseEvent.LogStatus) throws -> Extension {
        guard let code = logStatusCode(status) else {
            throw HealthKitConversionError.ValueFailure.unsupportedValue(status.rawValue)
        }
        return Extension(
            url: Canonicals.healthKitMedicationDoseLogStatus,
            value: .coding(Coding(code, system: Canonicals.healthKitDoseLogStatusCodeSystem))
        )
    }

    private static func logStatusCode(_ status: HKMedicationDoseEvent.LogStatus) -> String? {
        switch status {
        case .notInteracted: "notInteracted"
        case .notificationNotSent: "notificationNotSent"
        case .snoozed: "snoozed"
        case .taken: "taken"
        case .skipped: "skipped"
        case .notLogged: "notLogged"
        @unknown default: nil
        }
    }

    private static func schedule(_ event: HKMedicationDoseEvent, zone: TimeZone?) throws -> Extension {
        guard let type = scheduleTypeCode(event.scheduleType) else {
            throw HealthKitConversionError.ValueFailure.unsupportedValue(event.scheduleType.rawValue)
        }
        var nested = [
            Extension(
                url: "type",
                value: .code(type.asFHIRStringPrimitive())
            )
        ]
        if let expected = event.scheduledDate {
            nested.append(Extension(url: "expectedDate", value: .dateTime(try HealthKitEffectiveTime.dateTime(expected, zone: zone))))
        }
        if let quantity = event.scheduledDoseQuantity {
            nested.append(
                Extension(url: "expectedQuantity", value: .quantity(try doseQuantity(quantity, unit: event.unit)))
            )
        }
        return Extension(extension: nested, url: Canonicals.healthKitMedicationDoseSchedule)
    }

    private static func scheduleTypeCode(_ type: HKMedicationDoseEvent.ScheduleType) -> String? {
        switch type {
        case .asNeeded: "asNeeded"
        case .schedule: "schedule"
        @unknown default: nil
        }
    }

    /// A dose in the HealthKit unit the event names: `count` as UCUM `1`, otherwise the unit string as both code and unit.
    private static func doseQuantity(_ value: Double, unit: HKUnit) throws -> Quantity {
        let spelling = unit.unitString
        let code = unit == .count() ? "1" : spelling
        return try quantity(value, unit: spelling, code: code)
    }
}


// MARK: - User-annotated medication

@available(iOS 26, macOS 26, watchOS 26, *)
extension HealthKitMedicationVisionContent {
    /// The MedicationStatement of a non-archived tracked medication. An archived medication is not admitted: archival
    /// alone does not establish that use completed or stopped.
    static func medicationStatement(
        _ medication: HKUserAnnotatedMedication,
        concept: Identifier
    ) throws -> MedicationStatement {
        guard !medication.isArchived else {
            throw HealthKitConversionError.notYetConvertible(.userAnnotatedMedicationConcept)
        }
        let conceptObject = medication.medication
        guard let display = conceptObject.displayText.nonBlank else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        var statement = MedicationStatement(
            identifier: [concept],
            medication: .codeableConcept(medicationConcept(conceptObject, display: display)),
            meta: Meta(profile: [Profile.healthkitUserAnnotatedMedication]),
            status: FHIRPrimitive(.active),
            subject: Reference()
        )
        var extensions = [
            HealthKitSourceType.userAnnotatedMedicationConcept.lineage,
            Extension(
                url: Canonicals.healthKitMedicationHasSchedule,
                value: .boolean(FHIRPrimitive(FHIRBool(medication.hasSchedule)))
            ),
            Extension(
                url: Canonicals.healthKitMedicationGeneralForm,
                value: .code(conceptObject.generalForm.rawValue.asFHIRStringPrimitive())
            )
        ]
        if let nickname = medication.nickname?.nonBlank {
            extensions.append(
                Extension(url: Canonicals.healthKitMedicationNickname, value: .string(nickname.asFHIRStringPrimitive()))
            )
        }
        statement.extension = extensions
        return statement
    }

    private static func medicationConcept(_ concept: HKMedicationConcept, display: String) -> CodeableConcept {
        let sorted = concept.relatedCodings.sorted { lhs, rhs in
            (lhs.system, lhs.code) < (rhs.system, rhs.code)
        }
        let codings = sorted.map { coding in
            Coding(
                code: coding.code.asFHIRStringPrimitive(),
                system: FHIRPrimitive(FHIRURI(stringLiteral: coding.system)),
                version: coding.version?.asFHIRStringPrimitive()
            )
        }
        return CodeableConcept(coding: codings.isEmpty ? nil : Array(codings), text: display.asFHIRStringPrimitive())
    }
}

#endif
