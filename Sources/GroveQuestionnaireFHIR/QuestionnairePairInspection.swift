//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

package import Foundation
package import GroveFHIRContract
import ModelsR4


/// Two scoped resource outcomes and the existing pair issues, attached to explicitly supplied context.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct QuestionnairePairInspection {
    package enum PairCheck: Equatable {
        case unsupportedResource
        case modelUnavailable
        case issues([ValidationIssue])
    }

    package let questionnaire: QuestionnaireResourceInspection
    package let response: QuestionnaireResourceInspection
    package let pair: PairCheck

    /// The caller resolves the exact published instrument bytes, ValueSets and expression context.
    /// Pair inspection retains the existing typed PairValidator behavior and remains separate from resource scope.
    package static func inspect(
        questionnaire: Data,
        response: Data,
        valueSets: [Data] = [],
        validator: PairValidator = .init()
    ) throws -> QuestionnairePairInspection {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let instrument = try LosslessJSONValue(parsing: questionnaire)
        let answers = try LosslessJSONValue(parsing: response)
        let instrumentInspection = try QuestionnaireProfileInspection.inspect(instrument, expectedType: "Questionnaire")
        let responseInspection = try QuestionnaireProfileInspection.inspect(answers, expectedType: "QuestionnaireResponse")
        let check: PairCheck
        if instrumentInspection.selected, responseInspection.selected {
            check = try inspectPair(questionnaire: questionnaire, response: response, valueSets: valueSets, validator: validator)
        } else {
            check = .unsupportedResource
        }
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return .init(questionnaire: instrumentInspection, response: responseInspection, pair: check)
    }

    private static func inspectPair(
        questionnaire: Data, response: Data, valueSets: [Data], validator: PairValidator
    ) throws -> PairCheck {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let decoder = JSONDecoder()
        let instrument: ModelsR4.Questionnaire
        let answers: ModelsR4.QuestionnaireResponse
        let terminology: [ModelsR4.ValueSet]
        do {
            instrument = try decoder.decode(ModelsR4.Questionnaire.self, from: questionnaire)
            answers = try decoder.decode(ModelsR4.QuestionnaireResponse.self, from: response)
            terminology = try valueSets.map { bytes in
                try _Concurrency.Task<Never, Never>.checkCancellation()
                let written = try LosslessJSONValue(parsing: bytes)
                guard case .object(let root) = written, case .string("ValueSet")? = root["resourceType"] else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected a ValueSet resourceType"))
                }
                return try decoder.decode(ModelsR4.ValueSet.self, from: bytes)
            }
        } catch {
            try _Concurrency.Task<Never, Never>.checkCancellation()
            return .modelUnavailable
        }
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let issues = validator.issues(questionnaire: instrument, response: answers, valueSets: terminology)
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return .issues(issues)
    }
}
