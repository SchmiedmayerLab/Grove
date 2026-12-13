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


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireItem {
    private static func enableWhen(
        from condition: GroveQuestionnaire.Questionnaire.Condition
    ) throws -> QuestionnaireItemEnableWhen {
        switch condition {
        case .hasResponse(let taskId):
            return QuestionnaireItemEnableWhen(
                answer: .boolean(FHIRPrimitive(FHIRBool(true))),
                operator: FHIRPrimitive(QuestionnaireItemOperator.exists),
                question: taskId.asFHIRStringPrimitive()
            )
        case .not(.hasResponse(let taskId)):
            return QuestionnaireItemEnableWhen(
                answer: .boolean(FHIRPrimitive(FHIRBool(false))),
                operator: FHIRPrimitive(QuestionnaireItemOperator.exists),
                question: taskId.asFHIRStringPrimitive()
            )
        case let .responseValueComparison(taskId, comparison, value):
            return QuestionnaireItemEnableWhen(
                answer: try enableWhenAnswer(for: value),
                operator: FHIRPrimitive(enableWhenOperator(for: comparison)),
                question: taskId.asFHIRStringPrimitive()
            )
        default:
            throw ExportError("Condition \(condition) is not representable as FHIR enableWhen; use enabledWhen with a FHIRPath expression instead")
        }
    }

    private static func enableWhenOperator(
        for comparison: GroveQuestionnaire.Questionnaire.Condition.ComparisonOperator
    ) -> QuestionnaireItemOperator {
        switch comparison {
        case .equal: .equal
        case .notEqual: .notEqual
        case .lessThan: .lessThan
        case .greaterThan: .greaterThan
        case .lessThanOrEqual: .lessThanOrEqual
        case .greaterThanOrEqual: .greaterThanOrEqual
        }
    }

    private static func enableWhenAnswer(
        for value: GroveQuestionnaire.Questionnaire.Condition.Value
    ) throws -> QuestionnaireItemEnableWhen.AnswerX {
        switch value {
        case .bool(let bool):
            return .boolean(FHIRPrimitive(FHIRBool(bool)))
        case .integer(let integer):
            return .integer(FHIRPrimitive(FHIRInteger(Int32(clamping: integer))))
        case .decimal(let decimal):
            return .decimal(FHIRPrimitive(FHIRDecimal(decimal)))
        case .unrepresentableNumber:
            throw ExportError("An enableWhen numeric threshold cannot be represented as a FHIR decimal")
        case .string(let string):
            return .string(string.asFHIRStringPrimitive())
        case let .quantity(quantity, system, code, text):
            return .quantity(Quantity(
                code: code?.asFHIRStringPrimitive(),
                system: system?.asFHIRURIPrimitive(),
                unit: text?.asFHIRStringPrimitive(),
                value: FHIRPrimitive(FHIRDecimal(quantity))
            ))
        case .date(let components):
            return try enableWhenAnswer(forDate: components)
        case let .temporal(kind, text):
            return try enableWhenAnswer(forTemporal: kind, text: text)
        case .SCMCOption(let optionId):
            return enableWhenAnswer(forOption: optionId)
        }
    }

    private static func enableWhenAnswer(
        forTemporal kind: GroveQuestionnaire.Questionnaire.Condition.TemporalKind,
        text: String
    ) throws -> QuestionnaireItemEnableWhen.AnswerX {
        switch kind {
        case .date: .date(FHIRPrimitive(try FHIRDate(text)))
        case .dateTime: .dateTime(FHIRPrimitive(try DateTime(text)))
        case .time: .time(FHIRPrimitive(try FHIRTime(text)))
        }
    }

    private static func enableWhenAnswer(forDate components: DateComponents) throws -> QuestionnaireItemEnableWhen.AnswerX {
        let time = FHIRTime(timeOf: components)
        guard let year = components.year else {
            return .time(FHIRPrimitive(time))
        }
        let date = FHIRDate(
            year: year,
            month: components.month.map { UInt8(clamping: $0) },
            day: components.day.map { UInt8(clamping: $0) }
        )
        guard components.hasDateTimeClock else {
            return .date(FHIRPrimitive(date))
        }
        guard let text = ConditionAnswer.dateTimeText(components, timeZone: components.timeZone) else {
            throw ExportError("A dateTime enableWhen condition with a time of day needs a time zone")
        }
        return .dateTime(FHIRPrimitive(try DateTime(text)))
    }

    /// Option tokens are `system|code` (or a bare code).
    private static func enableWhenAnswer(forOption optionId: String) -> QuestionnaireItemEnableWhen.AnswerX {
        guard let separator = optionId.firstIndex(of: "|") else {
            return .coding(Coding(code: optionId.asFHIRStringPrimitive()))
        }
        return .coding(Coding(
            code: String(optionId[optionId.index(after: separator)...]).asFHIRStringPrimitive(),
            system: FHIRPrimitive(FHIRURI(stringLiteral: String(optionId[..<separator])))
        ))
    }

    /// Writes a condition as `enableWhen` comparisons, or as an SDC `enableWhenExpression`
    /// when it is authored as a FHIRPath expression.
    mutating func applyCondition(
        _ condition: GroveQuestionnaire.Questionnaire.Condition,
        extensions: inout [Extension]
    ) throws {
        var condition = condition.simplified()
        // Single-element conjunctions/disjunctions carry no combinator semantics.
        while true {
            if case .all(let set) = condition, set.count == 1, let inner = set.first {
                condition = inner
            } else if case .any(let set) = condition, set.count == 1, let inner = set.first {
                condition = inner
            } else {
                break
            }
        }
        switch condition {
        case true:
            return
        case .expression(let expression):
            extensions.append(Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
                value: .expression(Expression(
                    expression: expression.asFHIRStringPrimitive(),
                    language: FHIRPrimitive(ModelsR4.FHIRString("text/fhirpath"))
                ))
            ))
        case .all(let conditions):
            self.enableWhen = try conditions.map { try Self.enableWhen(from: $0) }
            self.enableBehavior = FHIRPrimitive(EnableWhenBehavior.all)
        case .any(let conditions):
            self.enableWhen = try conditions.map { try Self.enableWhen(from: $0) }
            self.enableBehavior = FHIRPrimitive(EnableWhenBehavior.any)
        case let leaf:
            self.enableWhen = [try Self.enableWhen(from: leaf)]
        }
    }
}
