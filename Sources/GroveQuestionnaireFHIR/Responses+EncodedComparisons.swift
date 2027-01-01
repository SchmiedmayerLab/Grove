//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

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
    /// when items are nested beneath it, when a condition compares it, or when a condition reads it and the encoding wrote
    /// no answer with a value, which the form counts as an answer.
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
        let written = writtenAnswers()
        // The conditions as the form compiles them and the export writes them, sections included.
        for (owner, condition) in questionnaire.ownedConditions(among: tasks) {
            if let taskId = condition.firstReference(where: { taskId, isComparison in isComparison && answered.contains(ExactText(taskId)) }) {
                throw FHIRResponseConversionError(
                    "The condition of '\(owner)' compares the answer of '\(taskId)', which is written with its own FHIR encoding "
                        + "that the form does not read, so the response cannot be \(status.rawValue)."
                )
            }
            if let taskId = condition.firstReference(where: { taskId, _ in
                answered.contains(ExactText(taskId)) && !written.contains(ExactText(taskId))
            }) {
                throw FHIRResponseConversionError(
                    "The condition of '\(owner)' reads the answer of '\(taskId)', whose own FHIR encoding writes no answer with a "
                        + "value, so the response cannot be \(status.rawValue)."
                )
            }
        }
    }

    /// The linkIds of the items of this response, at any depth, that have an answer with a value.
    private func writtenAnswers() -> Set<ExactText> {
        var written: Set<ExactText> = []
        var pending = item ?? []
        while let next = pending.popLast() {
            if let linkId = next.linkId.value?.string, (next.answer ?? []).contains(where: { $0.value != nil }) {
                written.insert(ExactText(linkId))
            }
            pending += next.item ?? []
            pending += (next.answer ?? []).flatMap { $0.item ?? [] }
        }
        return written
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
