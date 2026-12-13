//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveViews
import SwiftUI


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireSectionView {
    /// What closing the questionnaire right now would cost the participant.
    var exitStakes: QuestionnaireExitButton.Stakes {
        guard responses.hasAnyResponses(in: context.allSections) else {
            return .nothingToLose
        }
        switch context {
        case .answerNestedQuestions(parentTask: _, let selectedOptionTitle, sections: _):
            return .discardsFollowUps(optionTitle: selectedOptionTitle)
        case .regular:
            guard !responses.isCompleteFromHere(section, in: context.allSections) else {
                return .canSubmit
            }
            let progress = responses.answeredQuestions(in: context.allSections)
            return .losesAnswers(answered: progress.answered, total: progress.total)
        }
    }

    func proceed() async throws {
        if let nextSection = responses.nextRenderedSection(after: section, in: context.allSections) {
            navigationPath.append {
                QuestionnaireSectionView(
                    context: context,
                    section: nextSection,
                    completionStepConfig: completionStepConfig,
                    progress: progress,
                    completionAction: completionAction,
                    resultHandler: resultHandler,
                    header: header
                )
            }
            indicateBlockingTasks = false
        } else {
            switch context {
            case .regular:
                guard !reviewIncompleteAnswers() else {
                    return
                }
                switch completionStepConfig {
                case .disable:
                    try await resultHandler(.completed(responses))
                case .enable:
                    try responses.validateCompletionEnablement(in: language, locale: locale)
                    navigationPath.append {
                        CompletionPage(title: LocalizedStringResource("Questionnaire Complete", bundle: .module)) {
                            if !reviewIncompleteAnswers(fromCompletionPage: true) {
                                try await resultHandler(.completed(responses))
                            }
                        }
                    }
                }
            case .answerNestedQuestions:
                // we're done answering nested answers
                try await resultHandler(.completed(responses))
            }
        }
    }
    /// Returns to the first incomplete answer before a whole-questionnaire submission.
    private func reviewIncompleteAnswers(fromCompletionPage: Bool = false) -> Bool {
        guard case .regular = context,
              let blocker = responses.firstCompletionBlocker(in: context.allSections) else {
            return false
        }
        if fromCompletionPage {
            navigationPath.removeLast()
        }
        if blocker.section.id == section.id {
            indicateBlockingTasks = true
            focusedTask = blocker.task.id
            taskToRevisit = blocker.task.id
        } else {
            navigationPath.append {
                QuestionnaireSectionView(
                    context: context,
                    section: blocker.section,
                    completionStepConfig: completionStepConfig,
                    progress: progress,
                    completionAction: completionAction,
                    resultHandler: resultHandler,
                    header: header,
                    reviewTask: blocker.task.id
                )
            }
        }
        return true
    }

    /// Hands the result to the app from outside a button that could await it.
    ///
    /// A confirmation dialog is gone the instant its button is tapped, taking any task the button
    /// owned with it, so the page keeps the work and reports through its own state instead — the
    /// participant sees the page go quiet, and an error keeps them here with their answers intact.
    func handOff(_ result: QuestionnaireSheet.Result) {
        if case .completed = result, reviewIncompleteAnswers() {
            return
        }
        Task {
            viewState = .processing
            do {
                try await resultHandler(result)
                viewState = .idle
            } catch {
                viewState = .error(AnyLocalizedError(error: error))
            }
        }
    }
}
