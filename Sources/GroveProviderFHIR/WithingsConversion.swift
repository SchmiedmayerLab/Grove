//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
import GroveFHIRContract
import ModelsR4


/// Converts already acquired Withings records. Each distinct source token yields its own exchange record.
enum WithingsConversion {
    /// A pressure pair is atomic within this group. A heart rate in the same group remains a separate record.
    static func convert(
        _ group: WithingsMeasureGroup,
        context: ProviderConversionContext
    ) throws -> [ProviderConversionResult] {
        var byType: [Int: WithingsMeasureGroup.Measure] = [:]
        for measure in group.measures {
            guard byType.updateValue(measure, forKey: measure.type) == nil else {
                throw ProviderConversionError.conflictingMeasurement(measure.type)
            }
        }
        var results: [ProviderConversionResult] = []
        if byType[9] != nil || byType[10] != nil {
            results.append(try bloodPressure(group, measures: byType, context: context))
        }
        for type in byType.keys.sorted() where type != 9 && type != 10 {
            guard let measure = byType[type] else {
                continue
            }
            let token = "getmeas:\(type)"
            guard let contract = contract(type) else {
                results.append(
                    try ProviderObservation.assemble(
                        provider: .withings,
                        token: token,
                        nativeID: group.id,
                        outputs: [],
                        omissions: [.init(sourceToken: token, element: "measure.value", reason: omissionReason(type))],
                        context: context
                    )
                )
                continue
            }
            results.append(
                try result(token: token, element: "measure.value", nativeID: group.id, context: context) {
                    try ProviderObservation.scalar(
                        measure.scaled(additionalExponent: type == 4 ? 2 : 0),
                        contract: contract,
                        adapter: Profile.withingsObservation,
                        effective: .instant(group.date),
                        context: context
                    )
                }
            )
        }
        return results
    }

    /// The record of one measurement, or its omission when the source value is not one the measurement admits. Every
    /// Withings measurement is a record of its own, so an invalid value never costs the valid ones next to it.
    static func result(
        token: String,
        element: String,
        nativeID: String,
        context: ProviderConversionContext,
        output: () throws -> ExchangeOutputDraft
    ) throws -> ProviderConversionResult {
        var outputs: [ExchangeOutputDraft] = []
        var omissions: [ProviderConversionResult.Omission] = []
        do {
            outputs = [try output()]
        } catch ProviderConversionError.invalidQuantity, ProviderConversionError.decimalOverflow {
            omissions = [.init(sourceToken: token, element: element, reason: .invalidValue)]
        }
        return try ProviderObservation.assemble(
            provider: .withings,
            token: token,
            nativeID: nativeID,
            outputs: outputs,
            omissions: omissions,
            context: context
        )
    }

    private static func bloodPressure(
        _ group: WithingsMeasureGroup,
        measures: [Int: WithingsMeasureGroup.Measure],
        context: ProviderConversionContext
    ) throws -> ProviderConversionResult {
        let token = "getmeas:9+10"
        guard let diastolic = measures[9], let systolic = measures[10] else {
            return try ProviderObservation.assemble(
                provider: .withings,
                token: token,
                nativeID: group.id,
                outputs: [],
                omissions: [.init(sourceToken: token, element: "measure-group", reason: .missingRequiredEvidence)],
                context: context
            )
        }
        return try result(token: token, element: "measure-group", nativeID: group.id, context: context) {
            try bloodPressurePanel(systolic: systolic, diastolic: diastolic, date: group.date, context: context)
        }
    }

    private static func bloodPressurePanel(
        systolic: WithingsMeasureGroup.Measure,
        diastolic: WithingsMeasureGroup.Measure,
        date: Date,
        context: ProviderConversionContext
    ) throws -> ExchangeOutputDraft {
        let contract = MeasurementCatalog.bloodPressure
        var observation = try ProviderObservation.base(
            contract,
            adapter: Profile.withingsObservation,
            effective: .instant(date),
            context: context
        )
        observation.component = try contract.components.map { component in
            guard let quantity = component.quantity else { throw ProviderConversionError.invalidContract(component.id) }
            let value: Decimal
            switch component.id {
            case "systolic": value = try systolic.scaled()
            case "diastolic": value = try diastolic.scaled()
            default: throw ProviderConversionError.invalidContract(component.id)
            }
            return try ObservationComponent(
                code: CodeableConcept(coding: [Coding(code: component.code.asFHIRStringPrimitive(), system: component.system.asFHIRURIPrimitive())]),
                value: .quantity(ProviderObservation.quantity(value, contract: quantity, of: component.id))
            )
        }
        return ExchangeOutputDraft(role: "blood-pressure-panel", resource: .observation(observation))
    }
}


extension WithingsConversion {
    /// The reason a measure type without a converter is omitted. A type the guide supports is not yet implemented.
    static func omissionReason(_ type: Int) -> ProviderConversionResult.Omission.Reason {
        switch type {
        case 130, 139, 135...138:
            return .missingRequiredEvidence
        default:
            let token = "getmeas:\(type)"
            let supported = ProviderContract.sources.contains { $0.provider == "withings" && $0.token == token && $0.status == .supported }
            return supported ? .notYetImplemented : .notAdmitted
        }
    }

    // Each provider type selects one generated semantic contract.
    // swiftlint:disable:next cyclomatic_complexity
    static func contract(_ type: Int) -> MeasurementContract? {
        switch type {
        case 1: MeasurementCatalog.bodyWeight
        case 4: MeasurementCatalog.bodyHeight
        case 5: MeasurementCatalog.leanBodyMass
        case 6: MeasurementCatalog.bodyFatPercentage
        case 8: WithingsMeasurementCatalog.bodyFatMass
        case 11: MeasurementCatalog.heartRate
        case 54: MeasurementCatalog.oxygenSaturation
        case 71: MeasurementCatalog.bodyTemperature
        case 73: MeasurementCatalog.skinTemperature
        case 76: WithingsMeasurementCatalog.muscleMass
        case 77: MeasurementCatalog.bodyWaterMass
        case 88: MeasurementCatalog.boneMass
        case 91: WithingsMeasurementCatalog.withingsPulseWaveVelocity
        case 123: MeasurementCatalog.vo2Max
        case 155: WithingsMeasurementCatalog.withingsVascularAge
        case 167: WithingsMeasurementCatalog.withingsNerveHealthScore
        case 168: WithingsMeasurementCatalog.extracellularWaterMass
        case 169: WithingsMeasurementCatalog.intracellularWaterMass
        case 170: WithingsMeasurementCatalog.withingsVisceralFatIndex
        default: nil
        }
    }
}
