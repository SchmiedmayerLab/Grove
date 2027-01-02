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
extension ModelsR4.QuestionnaireResponse {
    /// The declared ids of the tasks among `tasks`, keyed as the responses hold them, that have an answer written with its
    /// own FHIR encoding in `responses` or in a container beneath it.
    private static func answeredTasks(
        among tasks: [String: GroveQuestionnaire.Questionnaire.Task],
        in responses: GroveQuestionnaire.QuestionnaireResponses.Responses
    ) -> Set<ExactText> {
        var answered: Set<ExactText> = []
        var containers = [responses]
        while let container = containers.popLast() {
            for (taskId, response) in container {
                if let task = tasks[taskId], response.value != .none, task.hasOwnFHIREncoding || response.value.encodesItself {
                    answered.insert(ExactText(task.id))
                }
                containers.append(contentsOf: response.nestedResponses.values)
            }
        }
        return answered
    }

    /// Refuses the response, as written, when an answer written with its own FHIR encoding is read otherwise by the form:
    /// when items are nested beneath it, or when a condition compares it. The pair rules then decide on answers the form
    /// did not read, so the form may have kept or removed other answers otherwise. Whether an encoded answer is written
    /// with a value that counts is left to the pair rules, which evaluate the written response.
    func refuseEncodedAnswersTheFormDoesNotRead(
        in responses: GroveQuestionnaire.QuestionnaireResponses,
        status: QuestionnaireResponseStatus
    ) throws {
        let questionnaire = responses.questionnaire
        let tasks = questionnaire.allTasks
        // Stored answers are found by the ids of their questions as the responses hold them, and references name questions by
        // their exact characters, as the form reads them.
        let declared = Dictionary(tasks.lazy.map { ($0.id, $0) }) { first, _ in first }
        let answered = Self.answeredTasks(among: declared, in: responses.responses)
        guard !answered.isEmpty else {
            return
        }
        let parents = Set(tasks.compactMap { $0.parentTaskId.map(ExactText.init) })
        if let task = tasks.first(where: { task in
            answered.contains(ExactText(task.id)) && (parents.contains(ExactText(task.id)) || !questionnaire.followUpTasks(of: task).isEmpty)
        }) {
            throw FHIRResponseConversionError(
                "The answer of '\(task.id)' is written with its own FHIR encoding, beneath which the form cannot place the items "
                    + "nested under it, so the response cannot be \(status.rawValue)."
            )
        }
        // The conditions as the form compiles them and the export writes them, sections included.
        for (owner, condition) in questionnaire.ownedConditions(among: tasks) {
            if let taskId = condition.firstReference(where: { taskId, isComparison in isComparison && answered.contains(ExactText(taskId)) }) {
                throw FHIRResponseConversionError(
                    "The condition of '\(owner)' compares the answer of '\(taskId)', which is written with its own FHIR encoding "
                        + "that the form does not read, so the response cannot be \(status.rawValue)."
                )
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireResponse {
    /// Refuses the response while the enablement of an item is unknown in the pair it forms with the exported questionnaire.
    /// The pair rules evaluate exactly what is written: the questionnaire's JSON, and this response with its status,
    /// `authored` and everything else it states. Only the FHIRPath engine can read expressions, so with another engine, or
    /// none, every expression is unknown. A questionnaire that cannot be exported leaves the enablement unknown. An answer
    /// with its own FHIR encoding that the form reads otherwise is refused first.
    ///
    /// - parameter exported: The questionnaire written beside the response; without one, the questionnaire is written
    ///   without a repository id.
    func refuseUndecidedEnablement(
        of responses: GroveQuestionnaire.QuestionnaireResponses,
        in exported: ModelsR4.Questionnaire?,
        status: QuestionnaireResponseStatus
    ) throws {
        try refuseEncodedAnswersTheFormDoesNotRead(in: responses, status: status)
        let questionnaire: ModelsR4.Questionnaire
        do {
            questionnaire = try exported ?? ModelsR4.Questionnaire(responses.questionnaire)
        } catch {
            let reason = (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
            throw FHIRResponseConversionError(
                "The questionnaire cannot be written as FHIR (\(reason)), so whether its items are enabled cannot be decided "
                    + "and the response cannot be \(status.rawValue)."
            )
        }
        // The expressions read the exported questionnaire, as a receiver of the pair does.
        let evaluator = try (responses.questionnaire.expressionEngine as? FHIRQuestionnaireExpressionEngine)?
            .reading(questionnaire)
            .pairEvaluator(response: self)
            .undescribingErrors()
        let undecided = try PairRules.undecidedItems(questionnaire: questionnaire, response: self, expressionEvaluator: evaluator)
        guard !undecided.isBeyondLimit else {
            throw FHIRResponseConversionError(
                "Evaluating whether the items are enabled takes too much work, so the response cannot be \(status.rawValue)."
            )
        }
        if let linkId = undecided.linkIDs.first {
            throw FHIRResponseConversionError(
                "Whether item '\(linkId)' is enabled cannot be decided, so the response cannot be \(status.rawValue)."
            )
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task {
    /// Whether the task's kind writes its own FHIR answers.
    fileprivate var hasOwnFHIREncoding: Bool {
        if case let .custom(kind, config: _) = kind.variant {
            kind is any QuestionKindDefinitionWithFHIREncodingSupport.Type
        } else {
            false
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.QuestionnaireResponses.Response.Value {
    /// Whether the value is a custom answer that writes its own FHIR answers.
    fileprivate var encodesItself: Bool {
        if case .custom(let value) = self {
            value is any GroveQuestionnaire.QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport
        } else {
            false
        }
    }
}
