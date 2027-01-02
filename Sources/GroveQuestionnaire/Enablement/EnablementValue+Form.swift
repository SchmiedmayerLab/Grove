//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// The type of the value of a choice option; an option without a value is a coding.
@available(iOS 18, macOS 15, watchOS 11, *)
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


/// The options of a choice, compiled once for its item: how its tokens name them, the value each states in an exported
/// response, and the types of value they offer.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FormChoiceOptions {
    let tokens: ChoiceOptionTokens
    let values: [EnablementValue]
    fileprivate let offered: Set<OptionType>
    fileprivate let hasFreeText: Bool

    init(_ config: Questionnaire.Task.Kind.ChoiceConfig) {
        tokens = ChoiceOptionTokens(config.options)
        values = config.options.map { EnablementValue($0) }
        // A choice without options offers codings, as the pair rules read a choice without `answerOption`.
        offered = config.options.isEmpty ? [.coding] : Set(config.options.map { OptionType($0.answerValue) })
        hasFreeText = config.hasFreeTextOtherOption
    }

    /// The positions of the options the selection names, in their order, and their values; each token that names more
    /// than one option, or none, adds a value that compares as unknown, since the answer is there but cannot be read.
    func selection(of tokens: Set<Questionnaire.Task.Kind.ChoiceConfig.Option.ID>) -> (positions: [Int], values: [EnablementValue]) {
        var positions: Set<Int> = []
        var unreadable = 0
        for token in tokens {
            if case .option(let position) = self.tokens.match(token) {
                positions.insert(position)
            } else {
                unreadable += 1
            }
        }
        let sorted = positions.sorted()
        return (sorted, sorted.map { values[$0] } + Array(repeating: .other, count: unreadable))
    }
}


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
    /// a type the task's answers never have.
    ///
    /// The types are those the pair rules compare with each item type; a choice compares with the types of its options, and
    /// with text if it takes free text. An option named by ``Questionnaire/Condition/Value/SCMCOption(id:)`` stands for its
    /// value, and naming no option leaves the comparison without a value. A custom kind compares its own.
    ///
    /// - parameters:
    ///   - options: The compiled options of a choice.
    ///   - units: The first unit option with each code, as written, of a quantity question.
    init?( // swiftlint:disable:this cyclomatic_complexity
        _ value: Questionnaire.Condition.Value,
        comparedWithAnswersOf task: Questionnaire.Task,
        options: FormChoiceOptions?,
        units: [ExactText: Questionnaire.Task.Kind.NumericTaskConfig.UnitOption]
    ) {
        switch (task.kind.variant, value) {
        case let (.boolean, .bool(value)):
            self = .boolean(value)
        case let (.freeText(config), .string(value)) where !config.expectsURL:
            // A URL question is exported as `url`, whose answers the pair rules only test for existence.
            self = .string(value)
        case let (.choice, .SCMCOption(id)):
            guard let options, let position = options.tokens.position(ofId: id) else {
                return nil
            }
            self = options.values[position]
        case let (.choice, value):
            guard let options, let expected = Self(value, offeredBy: options) else {
                return nil
            }
            self = expected
        case let (.numeric(config), .integer(value)) where config.valueKind != .quantity:
            self = .number(Decimal(value))
        case let (.numeric(config), .decimal(value)) where config.valueKind != .quantity:
            self = .number(value)
        case let (.numeric(config), .quantity(value, system, code, text)) where config.valueKind == .quantity:
            let unit = config.recordedUnit(ofConditionWith: system, code: code, text: text, option: code.flatMap { units[ExactText($0)] })
            self = .quantity(.init(value, unit: unit))
        case let (.dateTime(config), .temporal(value)):
            self.init(value, ofKind: config.style.temporalKind)
        default:
            return nil
        }
    }

    /// A value compared with the answers of a choice, if one of its options or its free text has the value's type.
    private init?(_ value: Questionnaire.Condition.Value, offeredBy options: FormChoiceOptions) {
        let offered = options.offered
        switch value {
        case .string(let text) where options.hasFreeText || offered.contains(.string):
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
    fileprivate init(_ option: Questionnaire.Task.Kind.ChoiceConfig.Option) {
        self = switch option.answerValue {
        case .string(let string): .string(string)
        case .integer(let integer): .number(Decimal(integer))
        case .date(let date): Self.temporal(date, .date)
        case let .time(time, secondFraction): Self.temporal(time, .time, secondFraction: secondFraction)
        case nil: .coding(system: option.fhirCoding?.system?.absoluteString, code: option.fhirCoding?.code ?? option.id)
        }
    }

    private static func temporal(_ components: DateComponents, _ kind: EnablementTemporal.Kind, secondFraction: String = "") -> Self {
        guard components.admitsSecondFraction(secondFraction, as: kind) else {
            return .other
        }
        return EnablementTemporal(components, fraction: components.fractionDigits(writtenAs: secondFraction), kind: kind)
            .map { .temporal($0, kind: kind) } ?? .other
    }

    /// The answers the response holds for the task, in the order the exported response states them; a value that cannot
    /// be read counts as an answer no comparison decides.
    ///
    /// A choice states the values of its selected options, `selected`, in the order of the options, then its free text. A
    /// display and a question whose answers no condition compares have one such answer while they have a response, so that
    /// it exists. A quantity finds the unit option of its unit in `units`, the first unit option with each code.
    static func answers( // swiftlint:disable:this cyclomatic_complexity
        of response: QuestionnaireResponses.Response.Value,
        for task: Questionnaire.Task,
        selected: [Self],
        units: [ExactText: Questionnaire.Task.Kind.NumericTaskConfig.UnitOption]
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
                let code = response.quantityValue?.unitCode
                return [.quantity(.init(number, unit: config.recordedUnit(ofAnswerIn: code, option: code.flatMap { units[ExactText($0)] })))]
            }
        case .choice:
            guard case .choice(let choice) = response else {
                answers = nil
                break
            }
            // The open-choice free-text answer follows the options.
            answers = selected + (choice.freeTextOtherResponse.map { [.string($0)] } ?? [])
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
    /// The kind of value the answers of this style are.
    package var temporalKind: EnablementTemporal.Kind {
        switch self {
        case .dateOnly: .date
        case .timeOnly: .time
        case .dateAndTime: .dateTime
        }
    }
}
