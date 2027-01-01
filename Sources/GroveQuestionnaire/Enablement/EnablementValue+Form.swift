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
    /// The type of the value of a choice option; an option without a value is a coding.
    private enum OptionType {
        case string
        case integer
        case date
        case time
        case coding

        init(_ value: Questionnaire.Task.Kind.ChoiceConfig.Option.AnswerValue?) {
            self = switch value {
            case .string: .string
            case .integer: .integer
            case .date: .date
            case .time: .time
            case nil: .coding
            }
        }
    }

    /// The value a condition compares the answers of `task` with, as the exported condition records it; `nil` when it is of
    /// a type the task's answers never have.
    ///
    /// The types are those the pair rules compare with each item type; a choice compares with the types of its options, and
    /// with text if it takes free text. An option named by ``Questionnaire/Condition/Value/SCMCOption(id:)`` stands for its
    /// value, and naming no option leaves the comparison without a value. A custom kind compares its own.
    init?( // swiftlint:disable:this cyclomatic_complexity
        _ value: Questionnaire.Condition.Value,
        comparedWithAnswersOf task: Questionnaire.Task
    ) {
        switch (task.kind.variant, value) {
        case let (.boolean, .bool(value)):
            self = .boolean(value)
        case let (.freeText, .string(value)):
            self = .string(value)
        case let (.choice(config), .SCMCOption(id)):
            guard let option = config.options.first(where: { $0.id == id }) else {
                return nil
            }
            self = Self(option)
        case let (.choice(config), value):
            guard let expected = Self(value, ofOption: config) else {
                return nil
            }
            self = expected
        case let (.numeric(config), .integer(value)) where config.valueKind != .quantity:
            self = .number(Decimal(value))
        case let (.numeric(config), .decimal(value)) where config.valueKind != .quantity:
            self = .number(value)
        case let (.numeric(config), .quantity(value, system, code, text)) where config.valueKind == .quantity:
            self = .quantity(.init(value, unit: config.recordedUnit(ofConditionWith: system, code: code, text: text)))
        case let (.dateTime(config), .temporal(value)):
            self.init(value, ofKind: config.style.temporalKind)
        default:
            return nil
        }
    }

    /// A value compared with the answers of a choice, if one of its options or its free text has the value's type.
    private init?(_ value: Questionnaire.Condition.Value, ofOption config: Questionnaire.Task.Kind.ChoiceConfig) {
        let offered = Set(config.options.map { OptionType($0.answerValue) })
        switch value {
        case .string(let text) where config.hasFreeTextOtherOption || offered.contains(.string):
            self = .string(text)
        case .integer(let number) where offered.contains(.integer):
            self = .number(Decimal(number))
        case let .coding(system, code) where offered.contains(.coding):
            self = .coding(system: system, code: code)
        case .temporal(let temporal) where temporal.components.year == nil && offered.contains(.time):
            self.init(temporal, ofKind: .time)
        case .temporal(let temporal) where temporal.components.year != nil && offered.contains(.date):
            self.init(temporal, ofKind: .date)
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

    /// The value of a selected option, as the exported response states it.
    private init(_ option: Questionnaire.Task.Kind.ChoiceConfig.Option) {
        self = switch option.answerValue {
        case .string(let string): .string(string)
        case .integer(let integer): .number(Decimal(integer))
        case .date(let date): Self.temporal(date, .date)
        case let .time(time, secondFraction): Self.temporal(time, .time, secondFraction: secondFraction)
        case nil: .coding(system: option.fhirCoding?.system.absoluteString, code: option.fhirCoding?.code ?? option.id)
        }
    }

    private static func temporal(_ components: DateComponents, _ kind: EnablementTemporal.Kind, secondFraction: String = "") -> Self {
        EnablementTemporal(components, fraction: components.fractionDigits(writtenAs: secondFraction), kind: kind)
            .map { .temporal($0, kind: kind) } ?? .other
    }

    /// The answers the response holds for the task, in the order the exported response states them; a value that cannot
    /// be read counts as an answer no comparison decides.
    ///
    /// A choice states its selected options in the order of the options, then its free text. A display and a question
    /// whose answers no condition compares have one such answer while they have a response, so that it exists.
    static func answers( // swiftlint:disable:this cyclomatic_complexity
        of response: QuestionnaireResponses.Response.Value,
        for task: Questionnaire.Task
    ) -> [Self] {
        let answers: [Self]? // swiftlint:disable:this discouraged_optional_collection
        switch task.kind.variant {
        case .boolean:
            answers = response.boolValue.map { [.boolean($0)] }
        case .freeText:
            answers = response.stringValue.map { [.string($0)] }
        case .dateTime(let config):
            guard case let .date(components, secondFraction) = response else {
                answers = nil
                break
            }
            answers = [temporal(components, config.style.temporalKind, secondFraction: secondFraction)]
        case .numeric(let config):
            answers = response.numberValue.flatMap { Decimal(shortestDigitsOf: $0) }.map { number in
                guard config.valueKind == .quantity else {
                    return [.number(number)]
                }
                // A unit the participant chose (unitOption) takes precedence over the fixed unit.
                return [.quantity(.init(number, unit: config.recordedUnit(ofAnswerIn: response.quantityValue?.unitCode)))]
            }
        case .choice(let config):
            guard case .choice(let choice) = response else {
                answers = nil
                break
            }
            answers = config.options.filter { choice.selectedOptions.contains($0.id) }.map(Self.init)
                // The open-choice free-text answer.
                + (choice.freeTextOtherResponse.map { [.string($0)] } ?? [])
        case .instructional:
            return [.other]
        case .fileAttachment:
            answers = response.attachmentsValue.map { Array(repeating: .other, count: $0.count) }
        case .custom:
            answers = nil
        }
        if let answers {
            return answers
        }
        return response == .none ? [] : [.other]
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
