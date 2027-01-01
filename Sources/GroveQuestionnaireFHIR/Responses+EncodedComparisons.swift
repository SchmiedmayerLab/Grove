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
        var tasks: [GroveQuestionnaire.Questionnaire.Task] = []
        var pending = responses.questionnaire.sections.flatMap(\.tasks)
        while let task = pending.popLast() {
            tasks.append(task)
            pending.append(contentsOf: task.kind.followUpTasks)
        }
        let encoded = Set(tasks.lazy.filter(\.hasOwnFHIREncoding).map(\.id))
        guard !encoded.isEmpty else {
            return nil
        }
        let answered = answeredTasks(among: encoded, in: responses.responses)
        // The conditions as the form compiles them and the export writes them, sections included.
        for (owner, condition) in responses.questionnaire.ownedConditions(among: tasks) {
            if let taskId = condition.firstReference(where: { taskId, isComparison in isComparison && answered.contains(taskId) }) {
                return (owner, taskId)
            }
        }
        return nil
    }

    /// The tasks among `ids` that have an answer in `responses` or in a container beneath it.
    private static func answeredTasks(
        among ids: Set<String>,
        in responses: GroveQuestionnaire.QuestionnaireResponses.Responses
    ) -> Set<String> {
        var answered: Set<String> = []
        var containers = [responses]
        while let container = containers.popLast() {
            for (taskId, response) in container {
                if ids.contains(taskId), response.value != .none {
                    answered.insert(taskId)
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
