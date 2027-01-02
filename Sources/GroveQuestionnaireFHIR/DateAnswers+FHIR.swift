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

    /// The value as written: the components its text states, the offset of a date and time with a time of day, and the
    /// digits after the second's decimal point; `nil` when no answer can have it, such as a leap second with a fraction.
    @available(iOS 18, macOS 15, watchOS 11, *)
    var asWritten: GroveQuestionnaire.Questionnaire.Condition.Temporal? {
        typealias Temporal = GroveQuestionnaire.Questionnaire.Condition.Temporal
        return switch self {
        case .date(let date):
            Temporal(type: .date, components: DateComponents(year: date.year, month: date.month.map(numericCast), day: date.day.map(numericCast)))
        case .time(let time):
            Temporal(
                type: .time,
                components: DateComponents(hour: numericCast(time.hour), minute: numericCast(time.minute), second: time.wholeSeconds),
                secondFraction: time.secondFraction
            )
        case .dateTime(let value):
            Temporal(
                type: .dateTime,
                components: DateComponents(
                    timeZone: value.time == nil ? nil : value.timeZone,
                    year: value.date.year,
                    month: value.date.month.map(numericCast),
                    day: value.date.day.map(numericCast),
                    hour: (value.time?.hour).map(numericCast),
                    minute: (value.time?.minute).map(numericCast),
                    second: value.time?.wholeSeconds
                ),
                secondFraction: value.time?.secondFraction ?? ""
            )
        }
    }
}

extension FHIRTemporalValue {
    /// The value `text` writes as a FHIR dateTime (with `T`), time (with `:`) or date; `nil` if it writes none.
    init?(writingAs text: String) {
        if text.contains("T") {
            guard let dateTime = try? DateTime(text) else {
                return nil
            }
            self = .dateTime(dateTime)
        } else if text.contains(":") {
            guard let time = try? FHIRTime(text) else {
                return nil
            }
            self = .time(time)
        } else {
            guard let date = try? FHIRDate(text) else {
                return nil
            }
            self = .date(date)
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
        // Digits given for the fraction belong to a stated second, also where the value is written without a time.
        guard secondFraction.isEmpty || (components.second != nil && components.admitsSecondFraction(secondFraction)) else {
            throw FHIRResponseConversionError("The digits '\(secondFraction)' are no fraction of a second of the value")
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
            return .dateTime(DateTime(date: date, time: time, timezone: components.timeZone ?? .current))
        }
    }
}
