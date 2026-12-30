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


@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitAssembly {
    /// Converts a vision prescription through its plan. A sample of another class is the wrong shape.
    func convertVisionPrescription(
        _ sample: HKSample,
        plan: HealthKitContentPlan,
        request: Request
    ) throws -> [Conversion] {
        guard case .visionPrescription = plan.route else {
            throw plan.refusal
        }
        let metadata = HealthKitSampleMetadata(sample, rule: plan.metadata)
        let prescription: VisionPrescription
        do {
            prescription = try HealthKitMedicationVisionContent.visionPrescription(sample, metadata: metadata)
        } catch {
            throw HealthKitConversionError(conversionFailure: error, source: plan.sourceType)
        }
        let output = plan.outputs[0].draft(.visionPrescription(prescription))
        return [try graph(for: sample, type: plan.sourceType, metadata: metadata, outputs: [output], request: request)]
    }

    /// Converts a logged dose through its plan. A sample of another class, or an OS without the type, is refused.
    func convertMedicationDoseEvent(
        _ sample: HKSample,
        plan: HealthKitContentPlan,
        request: Request
    ) throws -> [Conversion] {
        guard case .medicationAdministration = plan.route else {
            throw plan.refusal
        }
        guard #available(iOS 26, macOS 26, watchOS 26, *), let event = sample as? HKMedicationDoseEvent else {
            throw HealthKitConversionError.invalidValue(plan.sourceType, .shapeInvalid)
        }
        let metadata = HealthKitSampleMetadata(sample, rule: plan.metadata)
        let administration: MedicationAdministration
        do {
            let identity = try HealthKitConceptIdentity(event.medicationConceptIdentifier)
            let concept = try identity.sourceContext(of: scope)
            administration = try HealthKitMedicationVisionContent.medicationAdministration(
                event,
                metadata: metadata,
                medication: concept
            )
        } catch {
            throw HealthKitConversionError(conversionFailure: error, source: plan.sourceType)
        }
        let output = plan.outputs[0].draft(.medicationAdministration(administration))
        return [try graph(for: sample, type: plan.sourceType, metadata: metadata, outputs: [output], request: request)]
    }

    /// Converts a user-annotated medication. It is not a sample: identity is the concept identifier, not a UUID.
    @available(iOS 26, macOS 26, watchOS 26, *)
    func convertUserAnnotatedMedication(
        _ medication: HKUserAnnotatedMedication,
        plan: HealthKitContentPlan = HealthKitContentPlan[.userAnnotatedMedicationConcept],
        request: Request
    ) throws -> [Conversion] {
        guard case .medicationStatement = plan.route else {
            throw plan.refusal
        }
        let identity: HealthKitConceptIdentity
        let statement: MedicationStatement
        do {
            identity = try HealthKitConceptIdentity(medication.medication.identifier)
            let concept = try identity.sourceContext(of: scope)
            statement = try HealthKitMedicationVisionContent.medicationStatement(medication, concept: concept)
        } catch {
            throw HealthKitConversionError(conversionFailure: error, source: plan.sourceType)
        }
        let metadata = HealthKitSampleMetadata(empty: plan.metadata)
        let output = plan.outputs[0].draft(.medicationStatement(statement))
        let origin = GraphOrigin(
            nativeRecordID: identity.nativeRecordID,
            uuid: identity.uuid,
            type: plan.sourceType,
            sample: nil
        )
        let facts = SourceFacts(nativeRecordID: identity.nativeRecordID, disclosure: disclosure)
        return [try graph(origin: origin, metadata: metadata, facts: facts, outputs: [output], request: request)]
    }
}

#endif
