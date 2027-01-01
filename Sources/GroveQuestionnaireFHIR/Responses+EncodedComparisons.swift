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
    /// Refuses a response with an answer written with its own FHIR encoding where the form reads something else: items
    /// nested beneath it, or a condition comparing it.
    static func refuseEncodedAnswersTheFormDoesNotRead(
        in responses: GroveQuestionnaire.QuestionnaireResponses,
        status: QuestionnaireResponseStatus
    ) throws {
        if let taskId = Self.encodedAnswerWithNestedItems(in: responses) {
            throw FHIRResponseConversionError(
                "The answer of '\(taskId)' is written with its own FHIR encoding, beneath which the form cannot place the items "
                    + "nested under it, so the response cannot be \(status.rawValue)."
            )
        }
        if let (owner, taskId) = Self.comparedCustomAnswer(in: responses) {
            throw FHIRResponseConversionError(
                "The condition of '\(owner)' compares the answer of '\(taskId)', which is written with its own FHIR encoding "
                    + "that the form does not read, so the response cannot be \(status.rawValue)."
            )
        }
    }

    /// The item whose condition compares a stored answer that is written with its own FHIR encoding, and that question: an
    /// answer of a question kind that encodes its answers, or a custom answer value that encodes itself. The form compares
    /// the Swift values, and the encoded answer can compare otherwise, or not at all, for the pair.
    static func comparedCustomAnswer(in responses: GroveQuestionnaire.QuestionnaireResponses) -> (owner: String, taskId: String)? {
        let tasks = responses.questionnaire.allTasks
        // Stored answers are found by the ids of their questions as the responses hold them, and references name questions by
        // their exact characters, as the form reads them.
        let declared = Dictionary(tasks.lazy.map { ($0.id, $0) }) { first, _ in first }
        let answered = answeredTasks(among: declared, in: responses.responses)
        guard !answered.isEmpty else {
            return nil
        }
        // The conditions as the form compiles them and the export writes them, sections included.
        for (owner, condition) in responses.questionnaire.ownedConditions(among: tasks) {
            if let taskId = condition.firstReference(where: { taskId, isComparison in isComparison && answered.contains(ExactText(taskId)) }) {
                return (owner, taskId)
            }
        }
        return nil
    }

    /// A question with an answer written with its own FHIR encoding, and with items beneath it: follow-up tasks, or tasks
    /// nested under it. The encoding decides how many answers are written and which of them the nested answers go beneath,
    /// while the form places the items beneath its own reading of the answer, so the occurrences that conditions read can
    /// differ.
    static func encodedAnswerWithNestedItems(in responses: GroveQuestionnaire.QuestionnaireResponses) -> String? {
        let questionnaire = responses.questionnaire
        let tasks = questionnaire.allTasks
        let declared = Dictionary(tasks.lazy.map { ($0.id, $0) }) { first, _ in first }
        let answered = answeredTasks(among: declared, in: responses.responses)
        guard !answered.isEmpty else {
            return nil
        }
        let parents = Set(tasks.compactMap { $0.parentTaskId.map(ExactText.init) })
        return tasks.first { task in
            answered.contains(ExactText(task.id)) && (parents.contains(ExactText(task.id)) || !questionnaire.followUpTasks(of: task).isEmpty)
        }?.id
    }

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
