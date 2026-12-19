//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

/// The producer measurement contract and the independently resolved snapshot facts for one ordinary scalar.
struct ScalarObservationProfile: Sendable {
    static let supported: [String: ScalarObservationProfile] = {
        var result: [String: ScalarObservationProfile] = [:]
        for measurement in [
            MeasurementCatalog.heartRate,
            MeasurementCatalog.bodyWeight,
            MeasurementCatalog.oxygenSaturation,
            MeasurementCatalog.stepCount,
            MeasurementCatalog.heartRateVariabilityRmssd,
            MeasurementCatalog.heartRateVariabilitySdnn
        ] {
            guard let canonical = measurement.profile.value?.url.absoluteString,
                  let facts = canonical == GeneratedProfileValidation.heartRate.mobileProfile
                    ? heartRateFacts : GeneratedProfileValidation.scalarProfiles[canonical],
                  matches(measurement, facts: facts) else {
                continue
            }
            result[canonical] = ScalarObservationProfile(measurement: measurement, facts: facts)
        }
        return result
    }()

    /// The original heart-rate snapshot facts predate the shared scalar representation.
    private static var heartRateFacts: GeneratedProfileValidation.ScalarProfileFacts {
        let heart = GeneratedProfileValidation.heartRate
        return .init(
            measurementID: MeasurementCatalog.heartRate.id,
            mobileProfile: heart.mobileProfile,
            imposedProfiles: heart.imposedProfiles,
            inheritedProfiles: heart.inheritedProfiles,
            code: heart.code,
            category: heart.category,
            codeValueSet: nil,
            categoryCardinality: .init(minimum: 1, maximum: nil),
            categorySlice: heart.categorySlice,
            codeSlice: heart.codeSlice,
            status: heart.status,
            subject: heart.subject,
            effective: heart.effective,
            effectiveTypes: heart.effectiveTypes,
            periodStart: .init(minimum: 1, maximum: 1),
            periodEnd: .init(minimum: 0, maximum: 1),
            value: heart.value,
            quantityValue: heart.quantityValue,
            quantityComparator: heart.quantityComparator,
            quantityUnit: heart.quantityUnit,
            quantityUnitMustSupport: true,
            quantitySystem: heart.quantitySystem,
            quantityCode: heart.quantityCode,
            quantityCodeValueSet: nil,
            minimumValue: nil,
            maximumValue: nil,
            integerOnly: false,
            dataAbsentReason: heart.dataAbsentReason,
            sourceRecord: heart.sourceRecord,
            sourceOutput: heart.sourceOutput,
            constraintKeys: ["vs-1", "vs-2", "vs-3"],
            healthKitSourceType: heart.healthKitSourceType,
            healthKitSourceCodes: heart.healthKitHeartRateSourceCodes,
            withingsProvider: heart.withingsProvider,
            withingsSourceType: heart.withingsSourceType,
            withingsSourceCodes: heart.withingsHeartRateSourceCodes
        )
    }

    let measurement: MeasurementContract
    let facts: GeneratedProfileValidation.ScalarProfileFacts

    var isHeartRate: Bool { measurement.id == MeasurementCatalog.heartRate.id }

    private static func matches(_ measurement: MeasurementContract, facts: GeneratedProfileValidation.ScalarProfileFacts) -> Bool {
        guard let quantity = measurement.quantity,
              measurement.id == facts.measurementID,
              measurement.requiredCodings.isEmpty,
              measurement.profile.value?.url.absoluteString == facts.mobileProfile,
              measurement.code.system == facts.code.system, measurement.code.code == facts.code.code,
              measurement.category?.system == facts.category?.system, measurement.category?.code == facts.category?.code,
              quantity.system == facts.quantitySystem, quantity.code == facts.quantityCode,
              Set(facts.effectiveTypes) == effectiveTypes(measurement.effective) else {
            return false
        }
        guard let domain = quantity.valueDomain else {
            return facts.minimumValue == nil && facts.maximumValue == nil && !facts.integerOnly
        }
        return domain.minimum.inclusive && facts.minimumValue.map { Decimal($0) } == domain.minimum.value
            && (domain.maximum?.inclusive ?? true) && facts.maximumValue.map { Decimal($0) } == domain.maximum?.value
            && domain.integerOnly == facts.integerOnly
    }

    private static func effectiveTypes(_ type: MeasurementEffective) -> Set<GeneratedProfileValidation.EffectiveType> {
        switch type {
        case .dateTime: [.dateTime]
        case .period: [.period]
        case .dateTimeOrPeriod: [.dateTime, .period]
        }
    }
}
