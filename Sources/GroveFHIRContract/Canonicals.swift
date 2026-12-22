//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import ModelsR4


// Individual names intentionally mirror the machine-readable IG identifiers.
// swiftlint:disable missing_docs
/// Non-profile canonical URLs shared by Grove's R4 producer implementations.
///
/// Profile URLs are generated in ``Profile``, and the canonical ``root`` beside it. This type centralizes
/// extensions, terminology, and adapter identity systems that are also normative but are not listed as profiles in
/// the package graph catalog.
public enum Canonicals {
    // MARK: Connected providers

    public static let providerExtension = ProviderContract.providerExtension
    public static let providerSourceTypeExtension = ProviderContract.sourceTypeExtension

    // MARK: Mobile

    public static let recordingMethod = uri("/mobile/StructureDefinition/grove-recording-method")
    public static let recordingMethodCodeSystem = uri("/mobile/CodeSystem/grove-recording-method")
    public static let sleepStageCodeSystem = uri("/mobile/CodeSystem/grove-sleep-stage")
    public static let workoutSegmentTypeCodeSystem = uri("/mobile/CodeSystem/grove-workout-segment-type")
    public static let workoutStatisticCodeSystem = uri("/mobile/CodeSystem/grove-workout-statistic")
    public static let mobileMeasurementCodeSystem = uri("/mobile/CodeSystem/grove-mobile-measurement")
    public static let aggregationMethodCodeSystem = uri("/mobile/CodeSystem/grove-aggregation-method")
    public static let groveApplicationVersionType = uri("/mobile/CodeSystem/grove-application-version-type")
    public static let groveDeviceIdentifierType = uri("/mobile/CodeSystem/grove-device-identifier-type")
    public static let udiProductionIdentifier = uri("/mobile/StructureDefinition/grove-udi-production-identifier")
    public static let identifierRoleCodeSystem = uri("/mobile/CodeSystem/grove-identifier-role")
    static let identifierRoleCodeSystemValue = "\(root)/mobile/CodeSystem/grove-identifier-role"
    public static let entryKey = uri("/mobile/StructureDefinition/grove-exchange-entry-key")
    public static let recordVersion = uri("/mobile/StructureDefinition/grove-record-version")
    static let recordVersionValue = "\(root)/mobile/StructureDefinition/grove-record-version"
    public static let contextSnapshot = uri("/mobile/StructureDefinition/grove-context-snapshot")
    static let contextSnapshotValue = "\(root)/mobile/StructureDefinition/grove-context-snapshot"
    public static let retractionTargetRole = uri("/mobile/StructureDefinition/grove-retraction-target-role")
    public static let retractionTargetNativeIdentifier =
        uri("/mobile/StructureDefinition/grove-retraction-target-native-identifier")
    public static let retractionTargetRoleCodeSystem = uri("/mobile/CodeSystem/grove-retraction-target-role")
    public static let lifecycleEventCodeSystem = uri("/mobile/CodeSystem/grove-lifecycle-event")
    public static let healthKitRetainedMetadata = uri("/healthkit/StructureDefinition/healthkit-retained-metadata")

    // MARK: HealthKit

    public static let appleBundleIdentifierSystem = "\(root)/healthkit/NamingSystem/apple-bundle-id"
    /// The logical record a writing application assigns, stable across the replacements a platform
    /// performs when the same writer saves a higher version of it.
    ///
    /// One namespace serves every adapter, so the same application writing the same record on more
    /// than one platform produces the same complete identifier.
    public static let writerRecordIdentifierSystem = "\(root)/mobile/NamingSystem/grove-writer-record-id"
    public static let writerRecordVersion = uri("/mobile/StructureDefinition/grove-writer-record-version")
    public static let healthKitMetadataKey = FHIRPrimitive(FHIRURI(stringLiteral: healthKitMetadataKeyValue))
    static let healthKitMetadataKeyValue = "\(root)/healthkit/CodeSystem/healthkit-metadata-key"
    public static let healthKitSourceTypeExtension = HealthKitContract.sourceTypeExtension
    public static let healthKitHeartRateMotionContext = uri("/healthkit/CodeSystem/healthkit-heart-rate-motion-context")
    public static let healthKitInsulinDeliveryReason = uri("/healthkit/CodeSystem/healthkit-insulin-delivery-reason")
    public static let healthKitSleepAnalysis = uri("/healthkit/CodeSystem/healthkit-sleep-analysis")
    public static let healthKitSymptomSeverity = uri("/healthkit/CodeSystem/healthkit-symptom-severity")
    public static let healthKitPresence = uri("/healthkit/CodeSystem/healthkit-presence")
    public static let healthKitAppetiteChanges = uri("/healthkit/CodeSystem/healthkit-appetite-changes")
    public static let healthKitAppleStandHourValue = uri("/healthkit/CodeSystem/healthkit-apple-stand-hour-value")
    public static let healthKitWorkoutActivity = uri("/healthkit/CodeSystem/healthkit-workout-activity")
    public static let healthKitWorkoutEventType = uri("/healthkit/CodeSystem/healthkit-workout-event-type")
    public static let healthKitUnmappedSourceValue = uri("/healthkit/StructureDefinition/healthkit-unmapped-source-value")
    public static let healthKitMeasurementCodeSystem = uri("/healthkit/CodeSystem/healthkit-measurement")
    public static let healthKitCervicalMucusQuality = uri("/healthkit/CodeSystem/healthkit-cervical-mucus-quality")
    public static let healthKitContraceptive = uri("/healthkit/CodeSystem/healthkit-contraceptive")
    public static let healthKitOvulationTestResult = uri("/healthkit/CodeSystem/healthkit-ovulation-test-result")
    /// Shared by the pregnancy and progesterone test-result cases the guide retains in one system.
    public static let healthKitTestResult = uri("/healthkit/CodeSystem/healthkit-test-result")
    public static let healthKitVaginalBleeding = uri("/healthkit/CodeSystem/healthkit-vaginal-bleeding")
    public static let healthKitECGSymptomsStatusExtension = uri("/healthkit/StructureDefinition/healthkit-ecg-symptoms-status")
    public static let healthKitECGSourcePeriodExtension = uri("/healthkit/StructureDefinition/healthkit-ecg-source-period")
    public static let healthKitMedicationNickname = uri("/healthkit/StructureDefinition/healthkit-medication-nickname")
    public static let healthKitMedicationHasSchedule = uri("/healthkit/StructureDefinition/healthkit-medication-has-schedule")
    public static let healthKitMedicationGeneralForm = uri("/healthkit/StructureDefinition/healthkit-medication-general-form")
    public static let healthKitMedicationDoseLogStatus = uri("/healthkit/StructureDefinition/healthkit-medication-dose-log-status")
    public static let healthKitMedicationDoseSchedule = uri("/healthkit/StructureDefinition/healthkit-medication-dose-schedule")
    public static let healthKitVisionPrescriptionExpiration = uri("/healthkit/StructureDefinition/healthkit-vision-prescription-expiration")
    public static let healthKitLensVertexDistance = uri("/healthkit/StructureDefinition/healthkit-lens-vertex-distance")
    public static let healthKitLensFarPupillaryDistance = uri("/healthkit/StructureDefinition/healthkit-lens-far-pupillary-distance")
    public static let healthKitLensNearPupillaryDistance = uri("/healthkit/StructureDefinition/healthkit-lens-near-pupillary-distance")
    public static let healthKitMedicationGeneralFormCodeSystem = uri("/healthkit/CodeSystem/healthkit-medication-general-form")
    public static let healthKitDoseLogStatusCodeSystem = uri("/healthkit/CodeSystem/healthkit-medication-dose-log-status")
    public static let healthKitScheduleTypeCodeSystem = uri("/healthkit/CodeSystem/healthkit-medication-schedule-type")
    public static let dataAbsentReason = FHIRPrimitive(FHIRURI(stringLiteral: "http://hl7.org/fhir/StructureDefinition/data-absent-reason"))
    public static let visionPrescriptionProductCodeSystem = "http://terminology.hl7.org/CodeSystem/ex-visionprescriptionproduct"

    // MARK: Standard R4 extensions and terminology

    public static let gatewayDevice: FHIRPrimitive<FHIRURI> =
        "http://hl7.org/fhir/StructureDefinition/observation-gatewayDevice"
    public static let researchStudy: FHIRPrimitive<FHIRURI> =
        "http://hl7.org/fhir/StructureDefinition/workflow-researchStudy"
    public static let instantiatesCanonical: FHIRPrimitive<FHIRURI> =
        "http://hl7.org/fhir/StructureDefinition/workflow-instantiatesCanonical"
    public static let timezone: FHIRPrimitive<FHIRURI> =
        "http://hl7.org/fhir/StructureDefinition/timezone"
    public static let versionAlgorithm: FHIRPrimitive<FHIRURI> =
        "http://hl7.org/fhir/StructureDefinition/artifact-versionAlgorithm"
    public static let versionAlgorithmCodeSystem: FHIRPrimitive<FHIRURI> =
        "http://hl7.org/fhir/version-algorithm"
    public static let mdc: FHIRPrimitive<FHIRURI> = "urn:iso:std:iso:11073:10101"
    public static let ucumSystem = "http://unitsofmeasure.org"
    public static let ucum = FHIRPrimitive(FHIRURI(stringLiteral: ucumSystem))
    public static let provenanceParticipantType: FHIRPrimitive<FHIRURI> =
        "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
    public static let isoLifecycleEvent: FHIRPrimitive<FHIRURI> =
        "http://terminology.hl7.org/CodeSystem/iso-21089-lifecycle"


    private static func uri(_ suffix: String) -> FHIRPrimitive<FHIRURI> {
        FHIRPrimitive(FHIRURI(stringLiteral: "\(root)\(suffix)"))
    }
}
// swiftlint:enable missing_docs
