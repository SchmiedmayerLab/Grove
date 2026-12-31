//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension EnablementOperator {
    init(_ comparison: Questionnaire.Condition.ComparisonOperator) {
        self = switch comparison {
        case .equal: .equal
        case .notEqual: .notEqual
        case .lessThan: .lessThan
        case .greaterThan: .greaterThan
        case .lessThanOrEqual: .lessThanOrEqual
        case .greaterThanOrEqual: .greaterThanOrEqual
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension EnablementValue {
    /// The value a condition compares the answers of `task` with, as the exported condition records it; `nil` when it is of
    /// a type the task's kind never answers with.
    ///
    /// The types are those the pair rules compare with each item type; a custom kind compares its own. The options of a
    /// choice are not consulted, so a text condition on a choice of codes is accepted.
    init?(
        _ value: Questionnaire.Condition.Value,
        comparedWithAnswersOf task: Questionnaire.Task
    ) {
        switch (task.kind.variant, value) {
        case let (.boolean, .bool(value)):
            self = .boolean(value)
        case let (.freeText, .string(value)), let (.choice, .string(value)):
            self = .string(value)
        case let (.choice, .integer(value)):
            self = .number(Decimal(value))
        case let (.choice, .SCMCOption(id)):
            self = .coding(system: nil, code: id)
        case let (.numeric(config), .integer(value)) where config.valueKind != .quantity:
            self = .number(Decimal(value))
        case let (.numeric(config), .decimal(value)) where config.valueKind != .quantity:
            self = .number(value)
        case let (.numeric(config), .quantity(value, system, code, text)) where config.valueKind == .quantity:
            self = .quantity(.init(value, unit: config.recordedUnit(ofConditionWith: system, code: code, text: text)))
        case let (.dateTime(config), .temporal(value)):
            self.init(value, ofKind: config.style.temporalKind)
        case let (.choice, .temporal(value)):
            self.init(value, ofKind: value.components.year == nil ? .time : .date)
        default:
            return nil
        }
    }

    private init?(_ value: Questionnaire.Condition.Temporal, ofKind kind: EnablementTemporal.Kind) {
        let components = value.components
        let states = switch (value.type, kind) {
        case (nil, _), (.date, .date), (.dateTime, .dateTime), (.time, .time): true
        default: false
        }
        let fits = switch kind {
        case .date: components.year != nil && components.hour == nil
        case .dateTime: components.year != nil
        case .time: components.year == nil && components.hour != nil
        }
        guard states, fits, let temporal = EnablementTemporal(components, fraction: value.secondFraction, kind: kind) else {
            return nil
        }
        self = .temporal(temporal, kind: kind)
    }

    /// The answers a response holds for the task, for a comparison with `value`.
    ///
    /// A selected option is compared by its id with a condition that names an option, and otherwise by the value it stands for.
    static func answers( // swiftlint:disable:this cyclomatic_complexity
        of response: QuestionnaireResponses.Response.Value,
        for task: Questionnaire.Task,
        comparedWith value: Questionnaire.Condition.Value
    ) -> [Self] {
        func temporal(_ components: DateComponents, _ kind: EnablementTemporal.Kind) -> Self {
            EnablementTemporal(components, fraction: components.fractionDigits, kind: kind).map { .temporal($0, kind: kind) } ?? .other
        }
        switch task.kind.variant {
        case .boolean:
            return response.boolValue.map { [.boolean($0)] } ?? []
        case .freeText:
            return response.stringValue.map { [.string($0)] } ?? []
        case .dateTime(let config):
            return response.dateValue.map { [temporal($0, config.style.temporalKind)] } ?? []
        case .numeric(let config):
            guard let number = response.numberValue.flatMap({ Decimal(shortestDigitsOf: $0) }) else {
                return []
            }
            guard config.valueKind == .quantity else {
                return [.number(number)]
            }
            // A unit the participant chose (unitOption) takes precedence over the fixed unit.
            return [.quantity(.init(number, unit: config.recordedUnit(ofAnswerIn: response.quantityValue?.unitCode)))]
        case .choice(let config):
            let choice = response.choiceValue
            let selected: [Self] = config.options.filter { choice.selectedOptions.contains($0.id) }.map { option in
                if case .SCMCOption = value {
                    return .coding(system: nil, code: option.id)
                }
                return switch option.answerValue {
                case .string(let string): .string(string)
                case .integer(let integer): .number(Decimal(integer))
                case .date(let date): temporal(date, .date)
                case .time(let time): temporal(time, .time)
                case nil: .coding(system: nil, code: option.id)
                }
            }
            // The open-choice free-text answer.
            return selected + (choice.freeTextOtherResponse.map { [.string($0)] } ?? [])
        case .instructional, .fileAttachment, .custom:
            return []
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension EnablementValue.Quantity {
    fileprivate init(_ value: Decimal, unit: RecordedQuantityUnit) {
        self.init(value: value, system: unit.system?.absoluteString, code: unit.code, unit: unit.text)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Kind.DateTimeConfig.Style {
    fileprivate var temporalKind: EnablementTemporal.Kind {
        switch self {
        case .dateOnly: .date
        case .timeOnly: .time
        case .dateAndTime: .dateTime
        }
    }
}
