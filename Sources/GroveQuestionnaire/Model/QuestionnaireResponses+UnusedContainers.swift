//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// What removing the unused responses changed.
    struct UnusedRemoval {
        /// Whether anything was removed.
        var isChanged = false
        /// Whether a container was removed, or left empty, so that sanitizing takes it away.
        var removesContainer = false
        /// Whether removing the answer of a display left a container empty, which can move the occurrences in it.
        var emptiesContainer = false
    }

    /// Whether `path` names a container, not the outermost answers, that holds no answer and no container.
    private static func isEmptyContainer(at path: ResponsesPath, in responses: Responses) -> Bool {
        !path.isEmpty && responses[path].allSatisfy { $0.value.value == .none && $0.value.nestedResponses.isEmpty }
    }

    /// Removes what no task asks for: the response of a display, and the follow-up responses of an option that is not
    /// selected or of a task without follow-up tasks. The containers still to visit are kept in an array, so that deep
    /// follow-ups cannot overflow the stack.
    static func removeUnusedContainers(
        in responses: inout Responses,
        of questionnaire: Questionnaire
    ) -> UnusedRemoval {
        var removal = UnusedRemoval()
        var pending: [(path: ResponsesPath, tasks: [Questionnaire.Task])] = [(.init(), questionnaire.sections.flatMap(\.tasks))]
        while let (path, tasks) = pending.popLast() {
            for task in tasks {
                let response = responses[path][task.id]
                if case .instructional = task.kind.variant, response.value != .none {
                    responses[path.appending(taskId: task.id)] = .init(value: .none)
                    removal.isChanged = true
                    // A container that holds nothing more goes when the answers are sanitized.
                    let isEmptied = Self.isEmptyContainer(at: path, in: responses)
                    removal.removesContainer = removal.removesContainer || isEmptied
                    removal.emptiesContainer = removal.emptiesContainer || isEmptied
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
                        removal.isChanged = true
                        removal.removesContainer = true
                    }
                }
            }
        }
        return removal
    }
}
