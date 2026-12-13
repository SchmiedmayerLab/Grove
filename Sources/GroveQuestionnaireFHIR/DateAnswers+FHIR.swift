//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
import GroveQuestionnaire
import ModelsR4


/// A value of a date question as FHIR types it.
enum FHIRTemporalValue {
    case date(FHIRDate)
    case time(FHIRTime)
    case dateTime(DateTime)

    var answerValue: QuestionnaireResponseItemAnswer.ValueX {
        switch self {
        case .date(let date): .date(FHIRPrimitive(date))
        case .time(let time): .time(FHIRPrimitive(time))
        case .dateTime(let dateTime): .dateTime(FHIRPrimitive(dateTime))
        }
    }

    var initialValue: QuestionnaireItemInitial.ValueX {
        switch self {
        case .date(let date): .date(FHIRPrimitive(date))
        case .time(let time): .time(FHIRPrimitive(time))
        case .dateTime(let dateTime): .dateTime(FHIRPrimitive(dateTime))
        }
    }

    var extensionValue: Extension.ValueX {
        switch self {
        case .date(let date): .date(FHIRPrimitive(date))
        case .time(let time): .time(FHIRPrimitive(time))
        case .dateTime(let dateTime): .dateTime(FHIRPrimitive(dateTime))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style {
    private static func fhirDate(of components: DateComponents) -> FHIRDate? {
        guard let year = components.year else {
            return nil
        }
        return FHIRDate(
            year: year,
            month: components.month.map { UInt8(clamping: $0) },
            day: components.day.map { UInt8(clamping: $0) }
        )
    }

    private static func fhirTime(of components: DateComponents, fraction: String?) -> FHIRTime {
        let hour = UInt8(clamping: components.hour ?? 0)
        let minute = UInt8(clamping: components.minute ?? 0)
        let second = components.second ?? 0
        if let fraction, let preserved = try? FHIRTime(String(format: "%02d:%02d:%02d", hour, minute, second) + "." + fraction) {
            return preserved
        }
        let nanos = Decimal(components.nanosecond ?? 0) / 1_000_000_000
        return FHIRTime(hour: hour, minute: minute, second: Decimal(second) + nanos)
    }

    /// `components` typed as FHIR types this style's values: `date`, `time` or `dateTime`.
    ///
    /// Answers, initial values and bounds are all typed this way. Their components are Gregorian, as FHIR's are, so
    /// they are written as they stand. A date and time states the offset it was given in; one without names the
    /// device's wall clock. Returns `nil` when a date lacks its year.
    func fhirValue(of components: DateComponents, fraction: String? = nil) -> FHIRTemporalValue? {
        switch self {
        case .dateOnly:
            return Self.fhirDate(of: components).map(FHIRTemporalValue.date)
        case .timeOnly:
            return .time(Self.fhirTime(of: components, fraction: fraction))
        case .dateAndTime:
            guard let date = Self.fhirDate(of: components) else {
                return nil
            }
            // A calendar date without clock components stays a date-precision dateTime.
            let hasClock = components.hour != nil || components.minute != nil || components.second != nil || components.nanosecond != nil
            guard date.month != nil, date.day != nil, hasClock else {
                return .dateTime(DateTime(date: date))
            }
            // Without a zone, FHIRModels serializes a DateTime as date-only, silently dropping
            // the time of day; R4 also requires an offset whenever a time is present.
            return .dateTime(DateTime(
                date: date, time: Self.fhirTime(of: components, fraction: fraction), timezone: components.timeZone ?? .current
            ))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension DateTime {
    /// Reads a timestamp in the participant's zone without rounding its fraction through Foundation Date.
    func questionnaireInitialComponents(in zone: TimeZone) -> DateComponents {
        let source = dateComponents(missingDateComponentFallback: nil)
        guard let time, let timeZone, let second = source.second, second < 60 else {
            // A partial date has no instant. Foundation Date cannot carry a leap second.
            return source
        }
        let wholeTime = FHIRTime(hour: time.hour, minute: time.minute, second: Decimal(second))
        let wholeValue = DateTime(date: date, time: wholeTime, timezone: timeZone)
        guard let instant = try? wholeValue.asNSDate() else {
            return source
        }
        var localized = GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style.dateAndTime.answer(for: instant, in: zone)
        localized.nanosecond = source.nanosecond
        return localized
    }
}
