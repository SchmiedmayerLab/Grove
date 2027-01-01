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
        let owners = tasks.map { ($0.id, $0.enabledCondition) } + tasks.flatMap(\.groupPath).map { ($0.id, $0.condition) }
        for (owner, condition) in owners {
            if let taskId = comparedTask(in: condition, among: answered) {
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

    /// The first task among `ids` whose answer `condition` compares.
    private static func comparedTask(in condition: GroveQuestionnaire.Questionnaire.Condition, among ids: Set<String>) -> String? {
        var conditions = [condition]
        while let condition = conditions.popLast() {
            switch condition {
            case .not(let nested):
                conditions.append(nested)
            case .any(let nested), .all(let nested):
                conditions.append(contentsOf: nested)
            case let .responseValueComparison(taskId, _, _) where ids.contains(taskId):
                return taskId
            case .responseValueComparison, .hasResponse, .isMissingResponse, .expression:
                break
            }
        }
        return nil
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
