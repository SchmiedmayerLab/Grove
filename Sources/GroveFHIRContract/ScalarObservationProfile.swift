//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

/// The producer measurement contract and the independently resolved snapshot facts for one ordinary measurement.
struct ScalarObservationProfile: Sendable {
    enum Adapter {
        case mobile
        case healthKit
        case withings
    }

    static let supported: [String: ScalarObservationProfile] = {
        var result: [String: ScalarObservationProfile] = [:]
        for measurement in [
            MeasurementCatalog.heartRate,
            MeasurementCatalog.bodyWeight,
            MeasurementCatalog.oxygenSaturation,
            MeasurementCatalog.stepCount,
            MeasurementCatalog.heartRateVariabilityRmssd,
            MeasurementCatalog.heartRateVariabilitySdnn,
            MeasurementCatalog.bloodPressure
        ] {
            guard let canonical = measurement.profile.value?.url.absoluteString else { continue }
            let selected: GeneratedProfileValidation.ObservationProfileFacts?
            if canonical == GeneratedProfileValidation.heartRate.mobileProfile {
                selected = heartRateFacts
            } else if canonical == GeneratedProfileValidation.bloodPressure.mobileProfile {
                selected = GeneratedProfileValidation.bloodPressure
            } else {
                selected = GeneratedProfileValidation.scalarProfiles[canonical]
            }
            guard let facts = selected, matches(measurement, facts: facts) else {
                continue
            }
            result[canonical] = ScalarObservationProfile(measurement: measurement, facts: facts)
        }
        return result
    }()

    /// The original heart-rate snapshot facts predate the shared scalar representation.
    private static var heartRateFacts: GeneratedProfileValidation.ObservationProfileFacts {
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
            withingsSourceCodes: heart.withingsHeartRateSourceCodes,
            withingsPanelMemberCodes: [],
            componentCardinality: nil,
            componentSlices: []
        )
    }

    let measurement: MeasurementContract
    let facts: GeneratedProfileValidation.ObservationProfileFacts

    var isHeartRate: Bool { measurement.id == MeasurementCatalog.heartRate.id }

    static func claim(in root: [String: LosslessJSONValue]) -> (ScalarObservationProfile, Adapter)? {
        guard let profiles = root["meta"]?.object?["profile"]?.array, (1...2).contains(profiles.count),
              let first = profiles[0].string else {
            return nil
        }
        if profiles.count == 1 {
            return ScalarObservationProfile.supported[first].map { ($0, .mobile) }
        }
        guard let second = profiles[1].string, first != second,
              let profile = ScalarObservationProfile.supported[first] ?? ScalarObservationProfile.supported[second] else {
            return nil
        }
        let adapter = first == profile.facts.mobileProfile ? second : first
        let heartRateFacts = GeneratedProfileValidation.heartRate
        if adapter == heartRateFacts.healthKitProfile, !profile.facts.healthKitSourceCodes.isEmpty {
            return (profile, .healthKit)
        }
        if adapter == heartRateFacts.withingsProfile,
           !profile.facts.withingsSourceCodes.isEmpty, profile.facts.withingsProvider != nil, profile.facts.withingsSourceType != nil {
            return (profile, .withings)
        }
        return nil
    }

    private static func matches(_ measurement: MeasurementContract, facts: GeneratedProfileValidation.ObservationProfileFacts) -> Bool {
        guard measurement.id == facts.measurementID,
              measurement.requiredCodings.isEmpty,
              measurement.profile.value?.url.absoluteString == facts.mobileProfile,
              measurement.code.system == facts.code.system, measurement.code.code == facts.code.code,
              measurement.category?.system == facts.category?.system, measurement.category?.code == facts.category?.code,
              Set(facts.effectiveTypes) == effectiveTypes(measurement.effective) else {
            return false
        }
        guard let quantity = measurement.quantity else {
            return matchesPanel(measurement, facts: facts)
        }
        guard facts.componentSlices.isEmpty, measurement.components.isEmpty,
              facts.quantityValue != nil, facts.quantityUnit != nil, facts.quantityComparator != nil,
              quantity.system == facts.quantitySystem, quantity.code == facts.quantityCode else {
            return false
        }
        guard let domain = quantity.valueDomain else {
            return facts.minimumValue == nil && facts.maximumValue == nil && !facts.integerOnly
        }
        return domain.minimum.inclusive && facts.minimumValue.map { Decimal($0) } == domain.minimum.value
            && (domain.maximum?.inclusive ?? true) && facts.maximumValue.map { Decimal($0) } == domain.maximum?.value
            && domain.integerOnly == facts.integerOnly
    }

    private static func matchesPanel(_ measurement: MeasurementContract, facts: GeneratedProfileValidation.ObservationProfileFacts) -> Bool {
        guard facts.value.maximum == 0, facts.componentCardinality != nil, !facts.componentSlices.isEmpty,
              facts.componentSlices.count == measurement.components.count,
              Set(facts.componentSlices.map(\.id)) == Set(measurement.components.map(\.id)) else {
            return false
        }
        return facts.componentSlices.allSatisfy { slice in
            measurement.components.contains { component in
                component.id == slice.id && component.system == slice.code.system && component.code == slice.code.code
                    && component.quantity?.system == slice.quantitySystem && component.quantity?.code == slice.quantityCode
                    && component.quantity?.valueDomain == nil && component.resultCodes.isEmpty && component.extensionValues.isEmpty
            }
        }
    }

    private static func effectiveTypes(_ type: MeasurementEffective) -> Set<GeneratedProfileValidation.EffectiveType> {
        switch type {
        case .dateTime: [.dateTime]
        case .period: [.period]
        case .dateTimeOrPeriod: [.dateTime, .period]
        }
    }
}
