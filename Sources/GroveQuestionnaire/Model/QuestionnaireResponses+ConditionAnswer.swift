//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


/// Adapts device responses and conditions to the same typed operands as the pair validator.
@available(iOS 18, macOS 15, watchOS 11, *)
package enum ConditionAnswer {
    private typealias TemporalKind = Questionnaire.Condition.TemporalKind

    static func compares(_ operation: Questionnaire.Condition.ComparisonOperator, with value: Questionnaire.Condition.Value) -> Bool {
        switch (operation, value) {
        case (.equal, _), (.notEqual, _), (_, .integer), (_, .decimal), (_, .date), (_, .temporal), (_, .quantity):
            true
        default:
            false
        }
    }

    static func compares(_ value: Questionnaire.Condition.Value, withAnswersOf task: Questionnaire.Task) -> Bool {
        switch (task.kind.variant, value) {
        case (.boolean, .bool), (.custom, _):
            return true
        case (.freeText(let config), .string):
            // A FHIR url item supports exists, but has no comparable answer[x] type.
            return !config.expectsURL
        case (.numeric(let config), .integer), (.numeric(let config), .decimal):
            return config.valueKind != .quantity
        case (.numeric(let config), .quantity):
            return config.valueKind == .quantity
        case (.dateTime(let config), .date), (.dateTime(let config), .temporal):
            return temporalKind(of: value) == temporalKind(for: config.style)
        case (.choice, .SCMCOption), (.choice, .string), (.choice, .integer):
            return true
        case (.choice, .date), (.choice, .temporal):
            return temporalKind(of: value).map { [.date, .time].contains($0) } ?? false
        default:
            return false
        }
    }

    static func expected(_ value: Questionnaire.Condition.Value) -> PairCondition? {
        switch value {
        case .bool(let bool): .boolean(bool)
        case .string(let text): .string(text)
        case .integer(let number): .integer(Decimal(number))
        case .decimal(let number): .decimal(number)
        case .unrepresentableNumber: nil
        case let .quantity(number, system, code, unit):
            .quantity(.init(value: number, system: system?.absoluteString, code: code, unit: unit))
        case .SCMCOption(let token):
            optionToken(token)
        case let .temporal(kind, text):
            parsedTemporal(kind, text)
        case .date(let components):
            nativeTemporal(components, kind: nativeKind(components), timeZone: components.timeZone)
        }
    }

    static func answers(
        of response: QuestionnaireResponses.Response,
        for task: Questionnaire.Task
    ) -> [PairCondition] {
        switch task.kind.variant {
        case .boolean:
            return response.value.boolValue.map { [.boolean($0)] } ?? []
        case .freeText:
            return response.value.stringValue.map { [.string($0)] } ?? []
        case .dateTime(let config):
            guard let components = response.value.dateValue else {
                return []
            }
            let value = nativeTemporal(
                components,
                kind: temporalKind(for: config.style),
                timeZone: components.timeZone ?? .current,
                fraction: response.importedTemporalFraction
            )
            return [value ?? .other]
        case .numeric(let config):
            guard let number = response.value.numberValue else {
                return []
            }
            return [numericAnswer(number, unitCode: response.value.quantityValue?.unitCode, config: config)]
        case .choice(let config):
            let choice = response.value.choiceValue
            let selected = config.options.filter { choice.selectedOptions.contains($0.id) }.map(optionAnswer)
            return selected + (choice.freeTextOtherResponse.map { [.string($0)] } ?? [])
        case .instructional, .fileAttachment, .custom:
            return []
        }
    }

    private static func numericAnswer(
        _ number: Double,
        unitCode: String?,
        config: Questionnaire.Task.Kind.NumericTaskConfig
    ) -> PairCondition {
        if config.valueKind == .integer {
            return Int32(exactly: number).map { .integer(Decimal(Int($0))) } ?? .other
        }
        guard let decimal = Decimal(shortestDigitsOf: number) else {
            return .other
        }
        if config.valueKind == .quantity {
            let unit = config.recordedUnit(ofAnswerIn: unitCode)
            return .quantity(.init(value: decimal, system: unit.system?.absoluteString, code: unit.code, unit: unit.text))
        }
        return .decimal(decimal)
    }

    private static func optionAnswer(_ option: Questionnaire.Task.Kind.ChoiceConfig.Option) -> PairCondition {
        switch option.answerValue {
        case .string(let text): .string(text)
        case .integer(let number): .integer(Decimal(number))
        case .date(let date): nativeTemporal(date, kind: .date, timeZone: nil) ?? .other
        case .time(let time): nativeTemporal(time, kind: .time, timeZone: nil, fraction: option.importedTemporalFraction) ?? .other
        case nil: .coding(system: option.fhirCoding?.system.absoluteString, code: option.fhirCoding?.code ?? option.id)
        }
    }

    private static func optionToken(_ token: String) -> PairCondition {
        guard let separator = token.firstIndex(of: "|") else {
            return .coding(system: nil, code: token)
        }
        return .coding(system: String(token[..<separator]), code: String(token[token.index(after: separator)...]))
    }

    private static func temporalKind(of value: Questionnaire.Condition.Value) -> TemporalKind? {
        switch value {
        case .date(let components): nativeKind(components)
        case .temporal(let kind, _): kind
        default: nil
        }
    }

    private static func nativeKind(_ components: DateComponents) -> TemporalKind {
        if components.year == nil {
            return .time
        }
        return components.hasDateTimeClock ? .dateTime : .date
    }

    private static func temporalKind(for style: Questionnaire.Task.Kind.DateTimeConfig.Style) -> TemporalKind {
        switch style {
        case .dateOnly: .date
        case .dateAndTime: .dateTime
        case .timeOnly: .time
        }
    }

    private static func parsedTemporal(_ kind: TemporalKind, _ text: String) -> PairCondition? {
        let interval = switch kind {
        case .date: PairTemporal.date(text)
        case .dateTime: PairTemporal.dateTime(text)
        case .time: PairTemporal.time(text)
        }
        return interval.map { .temporal($0) }
    }

    private static func nativeTemporal(
        _ components: DateComponents,
        kind: TemporalKind,
        timeZone: TimeZone?,
        fraction: String? = nil
    ) -> PairCondition? {
        if kind == .time {
            return parsedTemporal(kind, clock(components, fraction: fraction))
        }
        if kind == .dateTime {
            return dateTimeText(components, timeZone: timeZone, fraction: fraction).flatMap { parsedTemporal(kind, $0) }
        }
        return dateText(components).flatMap { parsedTemporal(kind, $0) }
    }

    private static func dateText(_ components: DateComponents) -> String? {
        guard let year = components.year else {
            return nil
        }
        var date = String(format: "%04d", year)
        if let month = components.month {
            date += String(format: "-%02d", month)
            if let day = components.day {
                date += String(format: "-%02d", day)
            }
        }
        return date
    }

    /// The dateTime spelling used for comparison and FHIR enableWhen export.
    package static func dateTimeText(_ components: DateComponents, timeZone: TimeZone?, fraction: String? = nil) -> String? {
        guard let date = dateText(components) else {
            return nil
        }
        guard components.hasDateTimeClock else {
            return date
        }
        guard let timeZone else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var local = components
        local.calendar = calendar
        local.timeZone = timeZone
        local.second = min(components.second ?? 0, 59)
        guard let reference = calendar.date(from: local) else {
            return nil
        }
        let offset = timeZone.secondsFromGMT(for: reference)
        let minutes = abs(offset) / 60
        let zone = String(format: "%@%02d:%02d", offset < 0 ? "-" : "+", minutes / 60, minutes % 60)
        return "\(date)T\(clock(components, fraction: fraction))\(zone)"
    }

    private static func clock(_ components: DateComponents, fraction: String?) -> String {
        let whole = String(format: "%02d:%02d:%02d", components.hour ?? 0, components.minute ?? 0, components.second ?? 0)
        if let fraction {
            return whole + "." + fraction
        }
        let nanos = components.nanosecond ?? 0
        guard nanos > 0 else {
            return whole
        }
        let digits = String(String(format: "%09d", nanos).reversed().drop(while: { $0 == "0" }).reversed())
        return whole + "." + digits
    }
}
