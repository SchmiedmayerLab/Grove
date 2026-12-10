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

    private static func fhirTime(of components: DateComponents) -> FHIRTime {
        FHIRTime(
            hour: UInt8(clamping: components.hour ?? 0),
            minute: UInt8(clamping: components.minute ?? 0),
            second: Decimal(components.second ?? 0)
        )
    }

    /// `components` typed as FHIR types this style's values: `date`, `time` or `dateTime`.
    ///
    /// Answers, initial values and bounds are all typed this way. Their components are Gregorian, as FHIR's are, so
    /// they are written as they stand. A date and time states the offset it was given in; one without names the
    /// device's wall clock. Returns `nil` when a date lacks its year.
    func fhirValue(of components: DateComponents) -> FHIRTemporalValue? {
        switch self {
        case .dateOnly:
            return Self.fhirDate(of: components).map(FHIRTemporalValue.date)
        case .timeOnly:
            return .time(Self.fhirTime(of: components))
        case .dateAndTime:
            guard let date = Self.fhirDate(of: components) else {
                return nil
            }
            // A time needs a full date: a partial one such as 2026-12 stays partial.
            guard date.month != nil, date.day != nil else {
                return .dateTime(DateTime(date: date))
            }
            // Without a zone, FHIRModels serializes a DateTime as date-only, silently dropping
            // the time of day; R4 also requires an offset whenever a time is present.
            return .dateTime(DateTime(date: date, time: Self.fhirTime(of: components), timezone: components.timeZone ?? .current))
        }
    }
}
