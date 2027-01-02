//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathParser
import Foundation
import GroveQuestionnaire


// MARK: Result Mapping

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRQuestionnaireExpressionEngine {
    /// Maps an evaluation result onto the response value shape of the task's kind.
    static func responseValue(
        from result: [FHIRPathValue],
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> QuestionnaireResponses.Response.Value? {
        guard let first = result.first else {
            return QuestionnaireResponses.Response.Value.none
        }
        let value: QuestionnaireResponses.Response.Value? = switch task.kind.variant {
        case .boolean:
            boolValue(from: first)
        case .numeric:
            numberValue(from: first)
        case .freeText:
            stringValue(from: first)
        case .dateTime(let config):
            dateValue(from: first, as: config.style.temporalKind)
        case .choice(let config):
            try choiceValue(from: result, options: config.options)
        case .instructional, .fileAttachment, .custom:
            nil
        }
        guard let value else {
            throw FHIRPathEvaluationError.typeMismatch("Cannot express \(first) as a response for task '\(task.id)'")
        }
        return value
    }

    private static func boolValue(from value: FHIRPathValue) -> QuestionnaireResponses.Response.Value? {
        guard case .boolean(let value) = value else {
            return nil
        }
        return .bool(value)
    }

    private static func numberValue(from value: FHIRPathValue) -> QuestionnaireResponses.Response.Value? {
        switch value {
        case .integer(let value):
            return .number(Double(value))
        case .decimal(let value), .quantity(let value, _):
            return .number(value.doubleValue)
        default:
            return nil
        }
    }

    private static func stringValue(from value: FHIRPathValue) -> QuestionnaireResponses.Response.Value? {
        switch value {
        case .string(let value):
            return .string(value)
        case .integer(let value):
            return .string(String(value))
        case .decimal(let value):
            return .string("\(value)")
        default:
            return nil
        }
    }

    private static func dateValue(from value: FHIRPathValue, as kind: EnablementTemporal.Kind) -> QuestionnaireResponses.Response.Value? {
        switch value {
        case .date(let components), .dateTime(let components), .time(let components):
            return .date(components)
        case .string(let string):
            // A FHIR dateTime (with `T`), time (with `:`) or date, read as answers are, keeps its offset and the digits of
            // its fraction; other text is no date. A time answers only a time question, and only a time does.
            let isTime = !string.contains("T") && string.contains(":")
            guard isTime == (kind == .time) else {
                return nil
            }
            let type: GroveQuestionnaire.Questionnaire.Condition.TemporalType =
                string.contains("T") ? .dateTime : isTime ? .time : .date
            return GroveQuestionnaire.Questionnaire.Condition.Temporal(fhir: string, type: type)
                .map { .date($0.components, secondFraction: $0.secondFraction) }
        default:
            return nil
        }
    }

    /// Codings select the options they match, and a code string selects the option with that code, preferring one without
    /// a system.
    private static func choiceValue(
        from result: [FHIRPathValue],
        options: [GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option]
    ) throws -> QuestionnaireResponses.Response.Value? {
        var selected: Set<String> = []
        let codings = ChoiceOptionResolver.Codings(options)
        for value in result {
            switch value {
            case .object(let node):
                guard let code = node.stringMember("code") else {
                    continue
                }
                let system = node.stringMember("system").flatMap(URL.init(string:))
                if node.stringMember("system") != nil, system == nil {
                    throw FHIRPathEvaluationError.typeMismatch("Coding.system is not an absolute URI")
                }
                if let match = try codings.option(system: system, code: code) {
                    selected.insert(match.id)
                }
            case .string(let string):
                // A string is a code, as a coding without a system states it, and not a stored option id: the id of an
                // imported option writes its code percent-encoded, so `50%25` is the code of one option and the id of
                // another.
                if let match = try codings.option(expressionCode: string) {
                    selected.insert(match.id)
                }
            default:
                continue
            }
        }
        guard !selected.isEmpty else {
            return nil
        }
        return .choice(.init(selectedOptions: selected))
    }
}
