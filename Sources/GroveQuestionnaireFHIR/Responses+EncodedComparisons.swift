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
    /// The item whose condition compares a stored answer of a question kind with its own FHIR encoding, and that question.
    /// The form compares the kind's Swift values, and the encoded answer can compare otherwise, or not at all, for the pair.
    static func comparedCustomAnswer(in responses: GroveQuestionnaire.QuestionnaireResponses) -> (owner: String, taskId: String)? {
        let tasks = responses.questionnaire.allTasks
        // Stored answers are found by the ids of their questions as the responses hold them, and references name questions by
        // their exact characters, as the form reads them.
        let encoded = Dictionary(tasks.lazy.filter(\.hasOwnFHIREncoding).map { ($0.id, $0.id) }) { first, _ in first }
        guard !encoded.isEmpty else {
            return nil
        }
        let answered = answeredTasks(among: encoded, in: responses.responses)
        // The conditions as the form compiles them and the export writes them, sections included.
        for (owner, condition) in responses.questionnaire.ownedConditions(among: tasks) {
            if let taskId = condition.firstReference(where: { taskId, isComparison in isComparison && answered.contains(ExactText(taskId)) }) {
                return (owner, taskId)
            }
        }
        return nil
    }

    /// The declared ids of the tasks among `ids`, keyed as the responses hold them, that have an answer in `responses` or in
    /// a container beneath it.
    private static func answeredTasks(
        among ids: [String: String],
        in responses: GroveQuestionnaire.QuestionnaireResponses.Responses
    ) -> Set<ExactText> {
        var answered: Set<ExactText> = []
        var containers = [responses]
        while let container = containers.popLast() {
            for (taskId, response) in container {
                if let declared = ids[taskId], response.value != .none {
                    answered.insert(ExactText(declared))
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
