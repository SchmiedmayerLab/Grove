//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract


/// Converts Oura documents without fetching, resampling or allocating delivery sequences.
enum OuraConversion {
    /// Converts one document into a complete record, with omissions for unsupported or incomplete source evidence.
    static func convert(_ record: OuraRecord, context: ProviderConversionContext) throws -> ProviderConversionResult {
        switch record {
        case .dailyActivity(let activity):
            return try dailyActivity(activity, context: context)
        case .sleep(let record):
            return try sleep(record, context: context)
        case let .dailyOxygenSaturation(id, day, average):
            return try dailyScalar(
                id: id,
                token: "daily_spo2",
                element: "spo2_percentage.average",
                day: day,
                value: average,
                contract: MeasurementCatalog.oxygenSaturationDailyAverage,
                context: context
            )
        case let .cardiovascularAge(id, day, years):
            return try dailyScalar(
                id: id,
                token: "daily_cardiovascular_age",
                element: "vascular_age",
                day: day,
                value: years.map { Decimal($0) },
                contract: OuraMeasurementCatalog.ouraCardiovascularAge,
                context: context
            )
        case let .readiness(id, day, score):
            return try dailyScalar(
                id: id,
                token: "daily_readiness",
                element: "score",
                day: day,
                value: score.map { Decimal($0) },
                contract: OuraMeasurementCatalog.ouraReadinessScore,
                context: context
            )
        case let .vo2Max(id, timestamp, value):
            return try vo2Max(id: id, value: value, effective: .timestamp(timestamp), context: context)
        case let .workout(id, interval, activity):
            return try workout(id: id, activity: activity, effective: .providerInterval(interval), context: context)
        }
    }

    private static func vo2Max(
        id: String, value: Decimal?, effective: ProviderObservation.Effective, context: ProviderConversionContext
    ) throws -> ProviderConversionResult {
        let output = try scalar(value, contract: MeasurementCatalog.vo2Max, effective: effective, context: context)
        return try assemble(id: id, token: "vO2_max", element: "vo2_max", outputs: output.map { [$0] } ?? [], context: context)
    }

    private static func workout(
        id: String, activity: ProviderWorkoutActivity?, effective: ProviderObservation.Effective, context: ProviderConversionContext
    ) throws -> ProviderConversionResult {
        let output = try ProviderObservation.workout(activity, adapter: Profile.ouraObservation, effective: effective, context: context)
        return try assemble(
            id: id,
            token: "workout",
            element: "workout.activity",
            outputs: output.map { [$0] } ?? [],
            context: context
        )
    }

    private static func dailyActivity(_ activity: OuraActivityRecord, context: ProviderConversionContext) throws -> ProviderConversionResult {
        let day = activity.day
        let context = context.forDay(day)
        let interval = try day.interval(startingAt: 4)
        let effective = ProviderObservation.Effective.interval(interval.start, interval.end)
        let outputs = try [
            scalar(activity.steps.map { Decimal($0) }, contract: MeasurementCatalog.stepCount, effective: effective, context: context),
            scalar(activity.activeCalories, contract: MeasurementCatalog.activeEnergy, effective: effective, context: context),
            scalar(activity.equivalentWalkingDistance, contract: MeasurementCatalog.distance, effective: effective, context: context)
        ].compactMap { $0 }
        return try assemble(
            id: activity.id,
            token: "daily_activity",
            element: "steps/active_calories/equivalent_walking_distance",
            outputs: outputs,
            context: context
        )
    }

    // Keep the source coordinate, value and semantic contract explicit at this boundary.
    // swiftlint:disable:next function_parameter_count
    private static func dailyScalar(
        id: String,
        token: String,
        element: String,
        day: ProviderCivilDay,
        value: Decimal?,
        contract: MeasurementContract,
        context: ProviderConversionContext
    ) throws -> ProviderConversionResult {
        let context = context.forDay(day)
        let output = try scalar(value, contract: contract, effective: .interval(day.interval.start, day.interval.end), context: context)
        return try assemble(id: id, token: token, element: element, outputs: output.map { [$0] } ?? [], context: context)
    }

    private static func scalar(
        _ value: Decimal?,
        contract: MeasurementContract,
        effective: ProviderObservation.Effective,
        method: String? = nil,
        context: ProviderConversionContext
    ) throws -> ExchangeOutputDraft? {
        try value.map {
            try ProviderObservation.scalar(
                $0,
                contract: contract,
                adapter: Profile.ouraObservation,
                effective: effective,
                method: method,
                context: context
            )
        }
    }

    /// A document without a value the guide admits has no record, and reports `element`, where the value belongs, as missing.
    private static func assemble(
        id: String,
        token: String,
        element: String,
        outputs: [ExchangeOutputDraft],
        omissions: [ProviderConversionResult.Omission] = [],
        context: ProviderConversionContext
    ) throws -> ProviderConversionResult {
        let missing = ProviderConversionResult.Omission(sourceToken: token, element: element, reason: .missingRequiredEvidence)
        return try ProviderObservation.assemble(
            provider: .oura,
            token: token,
            nativeID: id,
            outputs: outputs,
            omissions: omissions + (outputs.isEmpty ? [missing] : []),
            context: context
        )
    }
}


extension OuraConversion {
    private static func sleep(_ record: OuraSleepRecord, context: ProviderConversionContext) throws -> ProviderConversionResult {
        var omissions: [ProviderConversionResult.Omission] = []
        if record.averageHRV != nil {
            omissions.append(.init(sourceToken: "sleep", element: "average_hrv", reason: .notAdmitted))
        }
        guard let bedtime = record.bedtime else {
            return try assemble(
                id: record.id,
                token: "sleep",
                element: "bedtime_start/bedtime_end",
                outputs: [],
                omissions: omissions,
                context: context
            )
        }
        let effective = ProviderObservation.Effective.providerInterval(bedtime)
        var outputs = try sleepDurations(record, in: bedtime, context: context)
        outputs += try [
            scalar(
                record.lowestHeartRate,
                contract: MeasurementCatalog.sleepHeartRate,
                effective: effective,
                method: "session-minimum",
                context: context
            ),
            scalar(
                record.averageBreath,
                contract: MeasurementCatalog.respiratoryRateAverage,
                effective: effective,
                method: "session-mean",
                context: context
            )
        ].compactMap { $0 }
        return try assemble(
            id: record.id,
            token: "sleep",
            element: "sleep durations/lowest_heart_rate/average_breath",
            outputs: outputs,
            omissions: omissions,
            context: context
        )
    }

    private static func sleepDurations(
        _ record: OuraSleepRecord,
        in bedtime: ProviderInterval,
        context: ProviderConversionContext
    ) throws -> [ExchangeOutputDraft] {
        let durations: [(Int?, MeasurementContract)] = [
            (record.totalSleepDuration, MeasurementCatalog.sleepDuration),
            (record.deepSleepDuration, MeasurementCatalog.deepSleepDuration),
            (record.remSleepDuration, MeasurementCatalog.remSleepDuration),
            (record.lightSleepDuration, MeasurementCatalog.lightSleepDuration),
            (record.awakeTime, MeasurementCatalog.sleepAwakeDuration)
        ]
        return try durations.compactMap { seconds, contract -> ExchangeOutputDraft? in
            guard let seconds else {
                return nil
            }
            guard seconds >= 0, Decimal(seconds) <= bedtime.duration else {
                throw ProviderConversionError.invalidQuantity(contract.id)
            }
            let value = try ProviderObservation.duration(seconds: Decimal(seconds), in: contract)
            return try scalar(value, contract: contract, effective: .providerInterval(bedtime), context: context)
        }
    }
}
