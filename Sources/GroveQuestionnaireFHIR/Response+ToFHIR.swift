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
extension QuestionnaireResponses.Response {
    struct FHIRConversionContext { // maybe also use this for the CustomResponseValue conversion?
        let task: GroveQuestionnaire.Questionnaire.Task
        /// The questionnaire, whose follow-up tasks were read once.
        let questionnaire: GroveQuestionnaire.Questionnaire
        /// Whether the response is rendered in the questionnaire's base language, the only one in which items carry
        /// their question text and codings their display.
        let inBaseLanguage: Bool
    }

    func toFHIR( // swiftlint:disable:this function_body_length cyclomatic_complexity
        using context: FHIRConversionContext
    ) throws -> QuestionnaireResponseItem? {
        // QUESTION do we need to place responses to tasks contained in a FHIR group in an empty QuestionnaireResponseItem?
        // (RKoF currently doesn't)
        let task = context.task
        let followUps = context.questionnaire.followUpTasks(of: task)
        if !nestedResponses.isEmpty, followUps.isEmpty {
            throw FHIRResponseConversionError("Unexpectedly found nested responses in task without nested tasks")
        }
        var responseItem = QuestionnaireResponseItem(
            linkId: context.task.id.asFHIRStringPrimitive()
        )
        if context.inBaseLanguage && !task.title.base.isEmpty {
            // Carry the question text so consumers can review answers without resolving the questionnaire.
            // It must equal the base text, so a response rendered in a translation leaves it out.
            responseItem.text = task.title.base.asFHIRStringPrimitive()
        }
        switch task.kind.variant {
        case let .custom(questionKind, config: _):
            if let questionKind = questionKind as? any QuestionKindDefinitionWithFHIREncodingSupport.Type {
                // An unanswered question has no item, as for the built-in kinds below: an item without answers
                // is invalid, and one for a disabled question fails the pair's validation.
                if case .none = self.value, nestedResponses.isEmpty {
                    return nil
                }
                // Swallowing an encoding error here would emit a contentless item for an
                // answered question — silent data loss. Let the conversion fail instead.
                let answers = try questionKind.toFHIR(self, for: task)
                try Self.refuseDeepElements(answers, for: task)
                responseItem.answer = answers
                return responseItem
            }
        default:
            break
        }
        // The index of a choice's options and the answer of each selected option, kept for the follow-up answers.
        var choice: (tokens: ChoiceOptionTokens, answerIndices: [Int: Int])?
        switch self.value {
        case .none:
            guard nestedResponses.isEmpty else {
                throw FHIRResponseConversionError("Found empty response with nested responses")
            }
            return nil
        case .string(let response):
            if case .freeText(let config) = task.kind.variant, config.expectsURL {
                // FHIR pairs item type `url` with valueUri.
                guard let url = URL(string: response) else {
                    throw FHIRResponseConversionError("Response to url item '\(task.id)' is not a valid URI")
                }
                responseItem.answer = [.init(value: .uri(FHIRPrimitive(ModelsR4.FHIRURI(url))))]
            } else {
                responseItem.answer = [
                    .init(value: .string(response.asFHIRStringPrimitive()))
                ]
            }
        case .bool(let response):
            responseItem.answer = [
                .init(value: .boolean(response.asPrimitive()))
            ]
        case .date(let response):
            let value = try dateAnswerValue(response, for: task)
            responseItem.answer = [.init(value: value)]
        case .number(let response):
            guard case .numeric(let config) = task.kind.variant else {
                throw FHIRResponseConversionError("Invalid Input")
            }
            let value: QuestionnaireResponseItemAnswer.ValueX
            switch config.valueKind {
            case .integer:
                // FHIR pairs item type `integer` with valueInteger.
                guard let integer = Int32(exactly: response) else {
                    throw FHIRResponseConversionError("Response to integer item '\(task.id)' is not an integer")
                }
                value = .integer(FHIRPrimitive(FHIRInteger(integer)))
            case .quantity:
                value = .quantity(Quantity(config.recordedUnit(ofAnswerIn: nil), value: response.shortestFHIRDecimal))
            case .decimal:
                value = .decimal(response.shortestFHIRDecimal)
            }
            responseItem.answer = [.init(value: value)]
        case let .quantity(response, unitCode):
            guard case .numeric(let config) = task.kind.variant else {
                throw FHIRResponseConversionError("Invalid Input")
            }
            // The participant chose the unit (questionnaire-unitOption).
            responseItem.answer = [
                .init(value: .quantity(Quantity(config.recordedUnit(ofAnswerIn: unitCode), value: response.shortestFHIRDecimal)))
            ]
        case .choice(let response):
            guard case .choice(let config) = task.kind.variant else {
                throw FHIRResponseConversionError("Invalid Input")
            }
            let tokens = ChoiceOptionTokens(config.options)
            let selected = try Set(response.selectedOptions.map { optionId in
                guard let position = try ChoiceOptionResolver.position(of: optionId, in: tokens, options: config.options) else {
                    throw FHIRResponseConversionError("Unable to find option for '\(optionId)'")
                }
                return position
            })
            // Answers follow the order of the options, which is the document order enableWhen reads them in.
            let positions = selected.sorted()
            choice = (tokens, Dictionary(uniqueKeysWithValues: positions.enumerated().map { ($1, $0) }))
            var answers = try positions.map { position in
                QuestionnaireResponseItemAnswer(value: try config.options[position].toFHIRAnswerValue(displayed: context.inBaseLanguage))
            }
            if let otherText = response.freeTextOtherResponse {
                answers.append(.init(value: .string(otherText.asFHIRStringPrimitive())))
            }
            responseItem.answer = answers
        case .attachments(let responses):
            responseItem.answer = try responses.map { attachment in
                try .init(attachment)
            }
        case .custom(let value):
            typealias CustomFHIRSupportingValue = any QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport
            guard let value = value as? CustomFHIRSupportingValue else {
                throw FHIRResponseConversionError(
                    """
                    Encountered custom response value of type '\(type(of: value))', which is missing FHIR support.
                    (Add FHIR support by conforming to '\(CustomFHIRSupportingValue.self)'.)
                    """
                )
            }
            if !value.isEmpty {
                let answers = try value.toFHIR(for: context.task)
                try Self.refuseDeepElements(answers, for: context.task)
                responseItem.answer = answers
            } else {
                responseItem.answer = nil
            }
        }
        guard !nestedResponses.isEmpty else {
            return responseItem
        }
        switch task.kind.variant {
        case .choice:
            // The answers follow the order of the selected options, so each option's answer is found by its position.
            guard let (tokens, answerIndices) = choice, var answers = responseItem.answer else {
                throw FHIRResponseConversionError("Unable to find answer for choice option")
            }
            for (nestingId, responses) in nestedResponses {
                switch nestingId {
                case .choiceOption(let optionId):
                    guard let position = tokens.position(ofId: optionId) else {
                        throw FHIRResponseConversionError("Unable to find choice option '\(optionId)'")
                    }
                    guard let answerIdx = answerIndices[position] else {
                        throw FHIRResponseConversionError("Found a nested answer for a choice option that isn't selected ('\(optionId)')")
                    }
                    // Only an answer that is a coding carries items beneath it.
                    guard case .coding = answers[answerIdx].value else {
                        throw FHIRResponseConversionError("Only an option with a coding holds follow-up answers ('\(optionId)')")
                    }
                    answers[answerIdx].item = try responses.toFHIR(
                        using: .init(allTasks: followUps, questionnaire: context.questionnaire, inBaseLanguage: context.inBaseLanguage)
                    )
                }
            }
            responseItem.answer = answers
        default:
            // Question: how to best handle this?
            throw FHIRResponseConversionError("Invalid Input")
        }
        return responseItem
    }

    /// The FHIR answer value for a date answer, typed to match the item's date/time style.
    private func dateAnswerValue(
        _ response: DateComponents,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> QuestionnaireResponseItemAnswer.ValueX {
        guard case .dateTime(let config) = task.kind.variant else {
            throw FHIRResponseConversionError("Invalid Input")
        }
        guard let value = config.style.fhirValue(of: response) else {
            throw FHIRResponseConversionError("Date answer is missing a year")
        }
        return value.answerValue
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses.Response {
    /// Refuses answers that custom code wrote for `task` with elements nested deeper than ``FHIRElementNesting/maximumDepth``.
    fileprivate static func refuseDeepElements(_ answers: [QuestionnaireResponseItemAnswer], for task: GroveQuestionnaire.Questionnaire.Task) throws {
        guard !FHIRElementNesting.isTooDeep(answers) else {
            throw FHIRResponseConversionError(
                "The answers written for '\(task.id)' nest elements deeper than \(FHIRElementNesting.maximumDepth) levels"
            )
        }
    }
}
