//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// Removes what no task asks for: the response of a display, and the follow-up responses of an option that is not
    /// selected or of a task without follow-up tasks. The containers still to visit are kept in an array, so that deep
    /// follow-ups cannot overflow the stack. Returns whether anything was removed, and whether a container was.
    static func removeUnusedContainers(
        in responses: inout Responses,
        of questionnaire: Questionnaire
    ) -> (isChanged: Bool, removesContainer: Bool) {
        var isChanged = false
        var removesContainer = false
        var pending: [(path: ResponsesPath, tasks: [Questionnaire.Task])] = [(.init(), questionnaire.sections.flatMap(\.tasks))]
        while let (path, tasks) = pending.popLast() {
            for task in tasks {
                let response = responses[path][task.id]
                if case .instructional = task.kind.variant, response.value != .none {
                    responses[path.appending(taskId: task.id)] = .init(value: .none)
                    isChanged = true
                    continue
                }
                guard !response.nestedResponses.isEmpty else {
                    continue
                }
                // A container is kept under the id of an option the answer selects, by its id or its code.
                let choice: (tokens: ChoiceOptionTokens, selected: Set<Int>)? = if case .choice(let config) = task.kind.variant {
                    ChoiceOptionTokens.selection(of: response.value, options: config.options)
                } else {
                    nil
                }
                let followUps = questionnaire.followUpTasks(of: task)
                for case .choiceOption(let optionId) in response.nestedResponses.keys {
                    let isKept = switch task.kind.variant {
                    case .choice: choice.map { $0.tokens.isSelected(optionId, among: $0.selected) } == true && !followUps.isEmpty
                    case .custom: !followUps.isEmpty
                    case .instructional, .boolean, .freeText, .dateTime, .numeric, .fileAttachment: false
                    }
                    if isKept {
                        pending.append((path.appending(taskId: task.id).appending(choiceOption: optionId), followUps))
                    } else {
                        responses[path.appending(taskId: task.id)].nestedResponses[.choiceOption(optionId)] = nil
                        isChanged = true
                        removesContainer = true
                    }
                }
            }
        }
        return (isChanged, removesContainer)
    }
}
