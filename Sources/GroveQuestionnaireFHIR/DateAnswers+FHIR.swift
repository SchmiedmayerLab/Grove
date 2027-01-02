//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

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

    /// The value its FHIR text states, read as answers in FHIR JSON are: the components, the offset of a date and time
    /// with a time of day, and the digits after the second's decimal point; `nil` for text those rules refuse, such as a
    /// day the calendar does not have, a leap second with a fraction, or digits that are not ASCII.
    @available(iOS 18, macOS 15, watchOS 11, *)
    var asWritten: GroveQuestionnaire.Questionnaire.Condition.Temporal? {
        switch self {
        case .date(let date): .init(fhir: date.description, type: .date)
        case .time(let time): .init(fhir: time.description, type: .time)
        case .dateTime(let dateTime): .init(fhir: dateTime.description, type: .dateTime)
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

    /// `components` typed as FHIR types this style's values: `date`, `time` or `dateTime`.
    ///
    /// Answers, initial values and bounds are all typed this way. Their components are Gregorian, as FHIR's are, so
    /// they are written as they stand, with the digits `secondFraction` gives, or else those of the nanosecond. A date
    /// and time with a time of day states the offset it was given in; one without names the device's wall clock. Returns
    /// `nil` when a date lacks its year.
    func fhirValue(of components: DateComponents, secondFraction: String = "") throws -> FHIRTemporalValue? {
        // The form reads a value by the same rules, so a value it compares with nothing is refused here: a day the calendar
        // does not have, a time outside a day, or digits of a fraction without a time of day or on a leap second.
        guard self == .timeOnly || components.year != nil else {
            return nil
        }
        let fraction = components.fractionDigits(writtenAs: secondFraction, as: temporalKind)
        guard EnablementTemporal(components, fraction: fraction, kind: temporalKind) != nil else {
            throw FHIRResponseConversionError("The date or time with the fraction '\(fraction)' is no value FHIR can write")
        }
        switch self {
        case .dateOnly:
            return Self.fhirDate(of: components).map(FHIRTemporalValue.date)
        case .timeOnly:
            return .time(try FHIRTime(timeOf: components, secondFraction: secondFraction))
        case .dateAndTime:
            guard let date = Self.fhirDate(of: components) else {
                return nil
            }
            // An answer keeps the precision it states: a partial date such as 2026-12, or a day without a time, is no
            // instant, so it is written without a time and offset. A time needs a full date.
            guard date.month != nil, date.day != nil, components.hour != nil else {
                return .dateTime(DateTime(date: date))
            }
            // Without a zone, FHIRModels serializes a DateTime as date-only, silently dropping
            // the time of day; R4 also requires an offset whenever a time is present.
            let time = try FHIRTime(timeOf: components, secondFraction: secondFraction)
            return .dateTime(DateTime(date: date, time: time, timezone: components.fixedOffsetZone))
        }
    }
}


extension DateComponents {
    /// The time zone of these components, the current one without, as the fixed offset it has at their whole second; a
    /// leap second takes the offset of its minute.
    ///
    /// FHIRModels finds the offset of a named zone from a floating-point `Date` that includes the fraction, which can
    /// round onto the other side of a daylight saving change, and Foundation moves second 60 into the next minute.
    var fixedOffsetZone: TimeZone {
        let zone = timeZone ?? .current
        var whole = self
        whole.nanosecond = nil
        if whole.second == 60 {
            whole.second = 59
        }
        return Calendar.dateAnswers(in: zone).date(from: whole).flatMap { TimeZone(secondsFromGMT: zone.secondsFromGMT(for: $0)) } ?? zone
    }
}
