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
        from condition: GroveQuestionnaire.Questionnaire.Condition,
        using context: FHIRExportContext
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
                answer: try enableWhenAnswer(for: value, forTaskWithId: taskId, using: context),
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
        for value: GroveQuestionnaire.Questionnaire.Condition.Value,
        forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID,
        using context: FHIRExportContext
    ) throws -> QuestionnaireItemEnableWhen.AnswerX {
        switch value {
        case .bool(let bool):
            return .boolean(FHIRPrimitive(FHIRBool(bool)))
        case .integer(let integer):
            return .integer(FHIRPrimitive(FHIRInteger(Int32(clamping: integer))))
        case .decimal(let decimal):
            return .decimal(FHIRPrimitive(FHIRDecimal(decimal)))
        case .string(let string):
            return .string(string.asFHIRStringPrimitive())
        case let .quantity(quantity, system, code, text):
            return .quantity(context.conditionQuantity(quantity, system: system, code: code, unit: text, forTaskWithId: taskId))
        case .temporal(let value):
            return try enableWhenAnswer(for: value, isDateTime: context.recordsDateTime(inTaskWithId: taskId))
        case .SCMCOption(let optionId):
            return try enableWhenAnswer(forOption: optionId, ofTaskWithId: taskId, using: context)
        case let .coding(system, code):
            // The system is written as stated; one that is no URI, or that a URI would write otherwise, names no other system.
            let uri = try system.map { system in
                guard let url = URL(string: system), url.absoluteString.utf8.elementsEqual(system.utf8) else {
                    throw ExportError("A condition on the answer of '\(taskId)' names the coding system '\(system)', which is not a URI as written")
                }
                return FHIRPrimitive(FHIRURI(url))
            }
            return .coding(Coding(code: code.asFHIRStringPrimitive(), system: uri))
        }
    }

    /// A value without a type takes that of the question's answers. `isDateTime` states whether those are FHIR
    /// `dateTime`s: a condition on them is one too, also when it names only a date.
    private static func enableWhenAnswer(
        for value: GroveQuestionnaire.Questionnaire.Condition.Temporal,
        isDateTime: Bool
    ) throws -> QuestionnaireItemEnableWhen.AnswerX {
        let components = value.components
        let isDateTime = value.type.map { $0 == .dateTime } ?? isDateTime
        // A condition the form reads as no value, such as a day the calendar does not have or a time without an hour, is
        // not written.
        let kind: EnablementTemporal.Kind = components.year == nil || value.type == .time
            ? .time
            : isDateTime || components.hour != nil ? .dateTime : .date
        guard kind != .time || components.hour != nil,
              EnablementTemporal(components, fraction: value.secondFraction, kind: kind) != nil else {
            throw ExportError("The date or time of an enableWhen condition is no value FHIR can write")
        }
        let time = try FHIRTime(timeOf: components, secondFraction: value.secondFraction)
        guard let year = components.year, value.type != .time else {
            return .time(FHIRPrimitive(time))
        }
        let date = FHIRDate(
            year: year,
            month: components.month.map { UInt8(clamping: $0) },
            day: components.day.map { UInt8(clamping: $0) }
        )
        guard components.hour != nil else {
            return isDateTime ? .dateTime(FHIRPrimitive(DateTime(date: date))) : .date(FHIRPrimitive(date))
        }
        // R4 gives a dateTime with a time an offset; without one, the instant the condition names is open.
        guard components.timeZone != nil else {
            throw ExportError("A dateTime enableWhen condition with a time of day needs a time zone")
        }
        return .dateTime(FHIRPrimitive(DateTime(date: date, time: time, timezone: components.fixedOffsetZone)))
    }

    /// The value of the option, as the exported response states it when the option is selected.
    private static func enableWhenAnswer(
        forOption optionId: String,
        ofTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID,
        using context: FHIRExportContext
    ) throws -> QuestionnaireItemEnableWhen.AnswerX {
        guard let option = context.option(optionId, ofTaskWithId: taskId) else {
            throw ExportError("The condition on question '\(taskId)' names option '\(optionId)', which the question does not offer")
        }
        switch try option.toFHIRAnswerValue(displayed: false) {
        case .string(let string): return .string(string)
        case .integer(let integer): return .integer(integer)
        case .date(let date): return .date(date)
        case .time(let time): return .time(time)
        case .coding(var coding):
            // The weight belongs to the answer, not to the condition.
            coding.extension = nil
            return .coding(coding)
        default:
            throw ExportError("Option '\(optionId)' of question '\(taskId)' has no value a condition states")
        }
    }

    /// Writes a condition as `enableWhen` comparisons, or as an SDC `enableWhenExpression`
    /// when it is authored as a FHIRPath expression.
    mutating func applyCondition(
        _ condition: GroveQuestionnaire.Questionnaire.Condition,
        using context: FHIRExportContext,
        extensions: inout [Extension]
    ) throws {
        let owner = linkId.value?.string ?? ""
        try ExportError.naming(owner, as: "The condition of") {
            try applySimplifiedCondition(condition.simplified(), using: context, extensions: &extensions)
        }
    }

    private mutating func applySimplifiedCondition(
        _ condition: GroveQuestionnaire.Questionnaire.Condition,
        using context: FHIRExportContext,
        extensions: inout [Extension]
    ) throws {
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
            self.enableWhen = try conditions.map { try Self.enableWhen(from: $0, using: context) }
            self.enableBehavior = FHIRPrimitive(EnableWhenBehavior.all)
        case .any(let conditions):
            self.enableWhen = try conditions.map { try Self.enableWhen(from: $0, using: context) }
            self.enableBehavior = FHIRPrimitive(EnableWhenBehavior.any)
        case let leaf:
            self.enableWhen = [try Self.enableWhen(from: leaf, using: context)]
        }
    }
}
