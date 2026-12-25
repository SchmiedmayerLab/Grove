//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// One answer of a question, in the form a ``Questionnaire/Condition/responseValueComparison(taskId:operator:value:)`` compares it.
@available(iOS 18, macOS 15, watchOS 11, *)
enum ConditionAnswer {
    case bool(Bool)
    case string(String)
    /// An integer or decimal answer, compared exactly.
    case number(Decimal)
    /// A quantity answer, compared exactly, in the unit its exported `Quantity` records.
    case quantity(Decimal, unit: RecordedQuantityUnit)
    /// The integer value of a choice option, which compares only with an integer.
    case integerOption(Int)
    case date(DateComponents, style: Questionnaire.Task.Kind.DateTimeConfig.Style)
    /// A selected choice option, together with the value it stands for.
    indirect case option(id: String, value: ConditionAnswer?)

    /// How the answer compares with an enableWhen value.
    enum Comparison {
        /// The values are ordered.
        case ordered(ComparisonResult)
        /// The values have no order, and are equal or not.
        case equal(Bool)
        /// The values could be ordered, but their precision leaves the order open.
        case unknown
        /// The values are equal or not, but their units leave the order open.
        case unordered(isEqual: Bool)
        /// The values are of different kinds: not equal, and without an order.
        case incomparable

        /// Whether the values are equal; `nil` if that is unknown.
        var isEqual: Bool? { // swiftlint:disable:this discouraged_optional_boolean
            switch self {
            case .ordered(let order): order == .orderedSame
            case .equal(let equal): equal
            case .unknown: nil
            case .unordered(let isEqual): isEqual
            case .incomparable: false
            }
        }
    }

    /// Whether `operator` can compare with `value`: the ordered operators need a value with an order.
    static func compares(_ operator: Questionnaire.Condition.ComparisonOperator, with value: Questionnaire.Condition.Value) -> Bool {
        switch (`operator`, value) {
        case (.equal, _), (.notEqual, _), (_, .integer), (_, .decimal), (_, .temporal), (_, .quantity):
            true
        default:
            false
        }
    }

    /// Whether a condition with `value` can be evaluated on the answers of `task`.
    ///
    /// These are the `answer[x]` types the pair rules compare with each item type; a custom kind compares its own.
    /// A date the calendar does not have, such as 2026-02-29, compares with no answer.
    static func compares( // swiftlint:disable:this cyclomatic_complexity
        _ value: Questionnaire.Condition.Value,
        withAnswersOf task: Questionnaire.Task
    ) -> Bool {
        func isDate(_ value: Questionnaire.Condition.Temporal) -> Bool {
            [nil, .date].contains(value.type) && value.components.year != nil && value.components.hour == nil
        }
        func isTime(_ value: Questionnaire.Condition.Temporal) -> Bool {
            [nil, .time].contains(value.type) && value.components.year == nil && value.components.hour != nil
        }
        switch (task.kind.variant, value) {
        case (.boolean, .bool), (.freeText, .string), (.custom, _):
            return true
        case let (.numeric(config), value):
            switch value {
            case .integer, .decimal: return config.valueKind != .quantity
            case .quantity: return config.valueKind == .quantity
            default: return false
            }
        case let (.dateTime(config), .temporal(value)):
            guard value.components.isCalendarDay else {
                return false
            }
            switch config.style {
            case .dateOnly: return isDate(value)
            case .timeOnly: return isTime(value)
            case .dateAndTime: return [nil, .dateTime].contains(value.type) && value.components.year != nil
            }
        case (.choice, .SCMCOption), (.choice, .string), (.choice, .integer):
            return true
        case let (.choice, .temporal(value)):
            return value.components.isCalendarDay && (isDate(value) || isTime(value))
        default:
            return false
        }
    }

    /// `value` as the exported condition records it for the answers of `task`: a quantity's unit code takes the
    /// system the question gives it, or counts as unit text without one.
    static func recorded(_ value: Questionnaire.Condition.Value, for task: Questionnaire.Task) -> Questionnaire.Condition.Value {
        guard case let .quantity(number, system, code, text) = value, case .numeric(let config) = task.kind.variant else {
            return value
        }
        let unit = config.recordedUnit(ofConditionWith: system, code: code, text: text)
        return .quantity(value: number, system: unit.system, code: unit.code, unit: unit.text)
    }

    /// The answers a response holds for the task.
    static func answers( // swiftlint:disable:this cyclomatic_complexity
        of response: QuestionnaireResponses.Response.Value,
        for task: Questionnaire.Task
    ) -> [Self] {
        switch task.kind.variant {
        case .boolean:
            return response.boolValue.map { [.bool($0)] } ?? []
        case .freeText:
            return response.stringValue.map { [.string($0)] } ?? []
        case .dateTime(let config):
            return response.dateValue.map { [.date($0, style: config.style)] } ?? []
        case .numeric(let config):
            guard let number = response.numberValue.flatMap({ Decimal(shortestDigitsOf: $0) }) else {
                return []
            }
            // A unit the participant chose (unitOption) takes precedence over the fixed unit.
            let unit = config.recordedUnit(ofAnswerIn: response.quantityValue?.unitCode)
            return [config.valueKind == .quantity ? .quantity(number, unit: unit) : .number(number)]
        case .choice(let config):
            let choice = response.choiceValue
            let selected: [Self] = config.options.filter { choice.selectedOptions.contains($0.id) }.map { option in
                let value: Self? = switch option.answerValue {
                case .string(let string): .string(string)
                case .integer(let integer): .integerOption(integer)
                case .date(let date): .date(date, style: .dateOnly)
                case .time(let time): .date(time, style: .timeOnly)
                case nil: nil
                }
                return .option(id: option.id, value: value)
            }
            // The open-choice free-text answer.
            return selected + (choice.freeTextOtherResponse.map { [.string($0)] } ?? [])
        case .instructional, .fileAttachment, .custom:
            return []
        }
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs < rhs ? .orderedAscending : lhs > rhs ? .orderedDescending : .orderedSame
    }

    /// - parameter valueFraction: The digits after the second's decimal point of `value`, as written.
    private static func compare(
        _ answer: DateComponents,
        _ value: DateComponents,
        valueFraction: String,
        style: Questionnaire.Task.Kind.DateTimeConfig.Style
    ) -> ComparisonResult? {
        switch style {
        case .timeOnly:
            let answerTime = [answer.hour ?? 0, answer.minute ?? 0, answer.second ?? 0]
            let valueTime = [value.hour ?? 0, value.minute ?? 0, value.second ?? 0]
            guard answerTime == valueTime else {
                return answerTime.lexicographicallyPrecedes(valueTime) ? .orderedAscending : .orderedDescending
            }
            return FHIRComparison.order(ofFraction: answer.fractionDigits, valueFraction)
        case .dateOnly:
            // Dates compare as far as both state them; when they agree that far and one is more precise,
            // the order is unknown, as in FHIR (`2024-03-05` neither equals nor follows `2024`).
            let answer = [answer.year, answer.month, answer.day].prefix { $0 != nil }.compactMap(\.self)
            let value = [value.year, value.month, value.day].prefix { $0 != nil }.compactMap(\.self)
            let common = min(answer.count, value.count)
            guard common > 0 else {
                return nil
            }
            if answer.prefix(common) == value.prefix(common) {
                return answer.count == value.count ? .orderedSame : nil
            }
            return answer.prefix(common).lexicographicallyPrecedes(value.prefix(common)) ? .orderedAscending : .orderedDescending
        case .dateAndTime where value.hour == nil || answer.hour == nil:
            // A value without a time compares with the date the other states, as far as both state it, so any time on
            // that day equals it. A partial date such as 2026-12 is no instant, and neither is a day without a time.
            return compare(answer, value, valueFraction: valueFraction, style: .dateOnly)
        case .dateAndTime:
            // A component without a time zone is in the current one, as the exported answer is; a condition
            // imported from FHIR keeps the offset it was given in.
            // A leap second follows second 59 of its minute and precedes the next minute, which a calendar would roll over to.
            let calendar = Calendar.dateAnswers(in: .current)
            guard let answerSecond = calendar.date(from: answer.wholeSecond.withoutLeapSecond),
                  let valueSecond = calendar.date(from: value.wholeSecond.withoutLeapSecond) else {
                return nil
            }
            guard answerSecond == valueSecond else {
                return compare(answerSecond, valueSecond)
            }
            guard answer.isLeapSecond == value.isLeapSecond else {
                return answer.isLeapSecond ? .orderedDescending : .orderedAscending
            }
            return FHIRComparison.order(ofFraction: answer.fractionDigits, valueFraction)
        }
    }

    /// An answer on a day the calendar does not have, such as 2026-02-29, has no order, as in the pair rules.
    private static func comparison(
        of answer: DateComponents,
        with value: DateComponents,
        valueFraction: String,
        style: Questionnaire.Task.Kind.DateTimeConfig.Style
    ) -> Comparison {
        // Such as a time option of a choice that also has date options.
        guard (style == .timeOnly) == (value.year == nil) else {
            return .incomparable
        }
        guard answer.isCalendarDay else {
            return .unknown
        }
        return compare(answer, value, valueFraction: valueFraction, style: style).map { .ordered($0) } ?? .unknown
    }

    /// How the answer compares with `expected`, by the rules of the pair validation.
    func comparison(with expected: Questionnaire.Condition.Value) -> Comparison {
        switch (self, expected) {
        case let (.bool(answer), .bool(value)):
            return .equal(answer == value)
        case let (.string(answer), .string(value)):
            // FHIR strings compare by their characters as written, without Unicode normalization.
            return .equal(answer.utf8.elementsEqual(value.utf8))
        case let (.option(id, _), .SCMCOption(conditionId)):
            // Option ids created from FHIR codings are `system|code` tokens, or the bare code for a
            // coding without a system, so a coding matches only when system and code are both equal, without
            // Unicode normalization.
            return .equal(id.utf8.elementsEqual(conditionId.utf8))
        case let (.option(_, value?), _):
            return value.comparison(with: expected)
        case let (.number(answer), .integer(value)):
            return .ordered(Self.compare(answer, Decimal(value)))
        case let (.number(answer), .decimal(value)):
            return .ordered(Self.compare(answer, value))
        case let (.integerOption(answer), .integer(value)):
            return .ordered(Self.compare(answer, value))
        case let (.quantity(answer, unit), .quantity(value, system, code, text)):
            // `expected` is recorded for the question (see `recorded(for:)`), as the exported condition is.
            let threshold = RecordedQuantityUnit(system: system, code: code, text: text)
            let order = Self.compare(answer, value)
            return unit.orders(with: threshold)
                ? .ordered(order)
                : .unordered(isEqual: order == .orderedSame && unit.isSame(as: threshold))
        case let (.date(answer, style), .temporal(value)):
            return Self.comparison(of: answer, with: value.components, valueFraction: value.secondFraction, style: style)
        default:
            return .incomparable
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension [ConditionAnswer] {
    /// FHIR enableWhen: `!=` holds when no answer equals the value, so also without an answer;
    /// every other operator holds when at least one answer satisfies it. `nil` if the outcome is open.
    func satisfy(
        _ operator: Questionnaire.Condition.ComparisonOperator,
        _ value: Questionnaire.Condition.Value
    ) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        let comparisons = map { $0.comparison(with: value) }
        // An answer whose comparison is open decides nothing, so the outcome is open unless another answer decides it.
        func ordered(_ accepted: Set<ComparisonResult>) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
            var isOpen = false
            for comparison in comparisons {
                switch comparison {
                case .ordered(let order) where accepted.contains(order): return true
                case .unknown, .unordered: isOpen = true
                // An open choice's free text is neither above nor below the number its condition states.
                case .ordered, .equal, .incomparable: continue
                }
            }
            return isOpen ? nil : false
        }
        let equalities = comparisons.map(\.isEqual)
        let hasEqual = equalities.contains(true) ? true : equalities.contains(nil) ? nil : false
        switch `operator` {
        case .equal:
            return hasEqual
        case .notEqual:
            return hasEqual.map(!)
        case .lessThan:
            return ordered([.orderedAscending])
        case .greaterThan:
            return ordered([.orderedDescending])
        case .lessThanOrEqual:
            return ordered([.orderedAscending, .orderedSame])
        case .greaterThanOrEqual:
            return ordered([.orderedDescending, .orderedSame])
        }
    }
}


extension DateComponents {
    /// The digits after the decimal point of the second, as the export writes them: none for a whole second.
    fileprivate var fractionDigits: String {
        guard let nanosecond, nanosecond > 0 else {
            return ""
        }
        let digits = String(nanosecond)
        let padded = String(repeating: "0", count: max(0, 9 - digits.count)) + digits
        return String(padded.reversed().drop { $0 == "0" }.reversed())
    }

    /// Whether a full date is a day of the proleptic Gregorian calendar; a partial date or a time always is.
    fileprivate var isCalendarDay: Bool {
        guard let year, let month, let day else {
            return true
        }
        let isLeapYear = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let lengths = [31, isLeapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...12).contains(month) && (1...lengths[month - 1]).contains(day)
    }

    /// Whether the components name second 60 of a minute.
    fileprivate var isLeapSecond: Bool {
        second == 60
    }

    /// The components with a leap second read as second 59 of its minute, which it follows.
    fileprivate var withoutLeapSecond: Self {
        var components = self
        if isLeapSecond {
            components.second = 59
        }
        return components
    }

    /// The components without the fraction of their second.
    fileprivate var wholeSecond: Self {
        var components = self
        components.nanosecond = nil
        return components
    }
}
