//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// How a removal, or storing the answers of one, ended.
private enum OneChangeOutcome {
    /// Every answer of a disabled question is removed.
    case complete
    /// The answers changed while they were evaluated, so nothing was removed.
    case interrupted
    /// A calculated answer changed with the removal, which can disable more questions.
    case recalculated
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// The occurrence of a custom kind in an evaluation of the answers.
    private struct Owner {
        let enablement: FormEnablement
        let occurrence: Int
    }

    /// The rules of the questionnaire, compiled once for the root.
    ///
    /// The compilation reads the follow-up tasks the questionnaire read when it was checked, and runs no code of a custom
    /// kind.
    var enablementRules: FormEnablementRules {
        let root = root
        if let form = root.enablementCache.form {
            return form
        }
        let form = FormEnablementRules(root.questionnaire)
        root.enablementCache.form = form
        return form
    }

    /// Evaluates the answers once, with the questionnaire's engine or `expression`.
    ///
    /// - parameter answers: Answers to evaluate instead of the stored ones, in a form without expressions.
    func evaluateEnablement(
        answers: Responses? = nil,
        expression: ((String, String) -> EnablementExpressionResult)? = nil
    ) -> FormEnablement {
        let root = root
        root.enablementCache.evaluationCount += 1
        let evaluation = FormEnablement(form: enablementRules, responses: answers ?? root.responses, expression: root.expression(expression))
        root.describeExpressionFailures()
        return evaluation
    }

    /// Evaluates `answers`, or the stored answers with `expression`, as ``keptEnablement(observing:)`` does, without keeping
    /// the result: `nil` while another evaluation is being made, or if the answers changed meanwhile.
    private func guardedEnablement(
        answers: Responses? = nil,
        expression: ((String, String) -> EnablementExpressionResult)? = nil
    ) -> FormEnablement? {
        let root = root
        let revision = root.revision
        guard !root.enablementCache.isEvaluating else {
            return nil
        }
        root.enablementCache.isEvaluating = true
        let evaluation = root.evaluateEnablement(answers: answers, expression: expression)
        root.enablementCache.isEvaluating = false
        return root.revision == revision ? evaluation : nil
    }

    /// The result of an expression of the item with the id in the container at the path: from `expression`, or from the
    /// questionnaire's engine, which records a failure.
    private func expression(
        _ expression: ((String, String) -> EnablementExpressionResult)?
    ) -> (String, String, ResponsesPath) -> EnablementExpressionResult {
        { [root] text, itemId, scope in
            if let expression {
                return expression(text, itemId)
            }
            guard let engine = root.questionnaire.expressionEngine else {
                return .unavailable
            }
            let view = scope.isEmpty ? root : root.view(appending: scope)
            do {
                return try engine.evaluateEnablement(text, scope: .item(itemId), in: view).map { .value($0) } ?? .empty
            } catch {
                // The failure is described after the evaluation; the outcome is all the evaluation reads.
                view.recordExpressionFailure(text, for: itemId, error: error)
                return .failed(reason: nil)
            }
        }
    }

    /// The evaluation for the current answers, made once for each revision, or of the container at `observed` extending it;
    /// `nil` while one is being made, or if the answers changed meanwhile, which leaves the enablement unknown.
    private func keptEnablement(observing observed: (path: ResponsesPath, owner: Owner)? = nil) -> FormEnablement? {
        let root = root
        // Reading the responses lets an observing view re-render on any answer, also when the evaluation is kept.
        _ = root.responses
        let revision = root.revision
        if root.enablementCache.revision != revision {
            root.enablementCache.evaluation = nil
            root.enablementCache.observed = [:]
            root.enablementCache.revision = revision
        }
        // A lookup while an evaluation is being made is answered by none.
        guard !root.enablementCache.isEvaluating else {
            return nil
        }
        let kept = if let observed { root.enablementCache.observed[observed.path] } else { root.enablementCache.evaluation }
        if let kept {
            return kept
        }
        root.enablementCache.isEvaluating = true
        root.enablementCache.evaluationCount += observed == nil ? 0 : 1
        let evaluation = if let observed {
            FormEnablement(
                extending: observed.owner.enablement,
                beneath: observed.owner.occurrence,
                observing: observed.path,
                form: enablementRules,
                expression: root.expression(nil)
            )
        } else {
            root.evaluateEnablement()
        }
        root.enablementCache.isEvaluating = false
        guard root.revision == revision else {
            return nil
        }
        if let observed {
            root.enablementCache.observed[observed.path] = evaluation
        } else {
            root.enablementCache.evaluation = evaluation
        }
        return evaluation
    }

    /// The evaluation that holds the task in this container and its occurrence there.
    ///
    /// The items in a container of a custom kind that holds nothing yet are evaluated as a scope of their own, reading what
    /// the evaluation of the answers decided for every other item, with limits of their own, and kept for the revision. The
    /// items outside it read nothing in it, and it takes no part in completion. Any other container the answers do not
    /// hold, such as that of an option that is not selected, holds no occurrence.
    private func occurrence(of task: Questionnaire.Task) -> (FormEnablement, Int?)? {
        guard let enablement = keptEnablement() else {
            return nil
        }
        let key = FormAnswers.Key(path: pathFromRoot, taskId: task.id)
        if let occurrence = enablement.lookup[key] {
            return (enablement, occurrence)
        }
        let path = pathFromRoot
        guard !enablement.isBeyondLimit, let container = path.container, case .task(let ownerId)? = container.response.last,
              let owner = enablement.lookup[.init(path: container.response.container, taskId: ownerId)],
              case .task(let ownerTask) = enablementRules.items[enablement.items[owner]], case .custom = ownerTask.kind.variant else {
            return (enablement, nil)
        }
        guard let observed = keptEnablement(observing: (path, Owner(enablement: enablement, occurrence: owner))) else {
            return nil
        }
        return (observed, observed.lookup[key])
    }

    /// Determines whether the task is enabled in this container, by its ``Questionnaire/Task/enabledCondition``, the
    /// conditions of the items enclosing it, and the answer of the question it is nested beneath.
    ///
    /// A task whose enablement is unknown is not enabled, and neither is a task that does not occur in this container.
    package func shouldEnable(task: Questionnaire.Task) -> Bool {
        guard let found = occurrence(of: task), let occurrence = found.1 else {
            return false
        }
        return found.0.states[occurrence] == .enabled
    }

    /// Whether the task's enablement is settled for the answers given so far.
    ///
    /// A condition over an unanswered question, or an expression with nothing to evaluate over, is
    /// unsettled: the task may yet be asked. Everything else is settled, one way or the other.
    package func isEnablementSettled(for task: Questionnaire.Task) -> Bool {
        guard let found = occurrence(of: task), !found.0.isBeyondLimit else {
            return false
        }
        return found.1.map { found.0.settled[$0] } ?? true
    }

    /// The first item, in document order, whose enablement is unknown; the first item of the questionnaire when the
    /// evaluation exceeds a limit. The responses cannot be submitted while there is one.
    ///
    /// - parameter expression: Evaluates the expressions instead of the questionnaire's engine, such as over the exported
    ///   response.
    package func firstUndecidedItem(
        evaluatingExpressionsWith expression: ((String, String) -> EnablementExpressionResult)? = nil
    ) -> (id: String, title: Questionnaire.LocalizedText)? {
        // While an evaluation is being made, the first task stands for every item.
        guard !root.enablementCache.isEvaluating else {
            return root.enablementCache.firstTask
        }
        let form = enablementRules
        let enablement = if let expression { root.guardedEnablement(expression: expression) } else { keptEnablement() }
        guard let enablement else {
            return form.items.first.map { ($0.id, $0.title) }
        }
        if enablement.isBeyondLimit {
            return form.items.first.map { ($0.id, $0.title) }
        }
        return enablement.firstUnknown.map { form.items[enablement.items[$0]] }.map { ($0.id, $0.title) }
    }

    /// Removes the answers of the tasks that are disabled, and the containers of options that are no longer selected.
    ///
    /// When collecting responses to a questionnaire, whether a task `Y` is enabled or disabled can change even after a response has already been collected for that task,
    /// if the user goes back to a previous task `X` and changes the response there, since `Y`'s ``Questionnaire/Task/enabledCondition`` might depend on the `X`'s response.
    ///
    /// While answering a questionnaire, the ``QuestionnaireResponses`` will keep the response collected for task `Y`, even if a change to `X` would mean that `Y` is no longer enabled;
    /// this ensures that the user doesn't have to re-enter potentially large amounts of data if they (accidentally) change an earlier task's response.
    ///
    /// An answer of a disabled question counts as absent for every condition, so one evaluation decides all removals, which
    /// are made together with the unused containers. Removing a container of a custom kind that holds nothing more moves the
    /// items that read it to another container, so the removals stop at such a container and the changed answers are
    /// evaluated again until nothing more is removed, and the answers change once. An expression and a calculation read the stored answers, so in a form with either the
    /// answers are removed one at a time: the questions are visited in document order, each removal is followed by a new evaluation and the
    /// visit continues after the removed answer, and the visits repeat until one removes nothing. A removed container,
    /// also one that the removed answer leaves empty, and a calculated answer that changes with a removal start the visit
    /// again. In this removal one at a time, each answer path is removed at most once, also a calculated one that comes
    /// back, and a removal of only containers that finds containers to remove again stops, so it takes at most twice as
    /// many evaluations as there are answers and containers to remove, and one more. Each evaluation costs up to the whole
    /// form, so the removal in one change is kept for the forms whose enablement no removal can change otherwise.
    /// Nothing is removed while the evaluation exceeds a limit.
    ///
    /// - returns: `false` if the removal stopped because the answers changed while they were evaluated or recalculated, or
    ///   because a calculation made the removed containers again; answers of disabled questions may then remain and the
    ///   responses must not be submitted.
    @discardableResult
    package func purgeResponsesToDisabledTasks() -> Bool {
        let root = root
        guard !root.enablementCache.isEvaluating, !root.enablementCache.isRemoving else {
            return false
        }
        root.enablementCache.isRemoving = true
        defer {
            root.enablementCache.isRemoving = false
        }
        let form = root.enablementRules
        // An expression or a calculation can read a removed answer and change what is enabled; then the answers are removed
        // one at a time.
        guard form.hasExpressions || form.hasCalculations else {
            return root.purgeInOneChange(form: form) == .complete
        }
        return root.purgeOneAtATime(form: form)
    }

    /// Removes the answers of the disabled tasks one at a time, as ``purgeResponsesToDisabledTasks()`` describes for a form
    /// with an expression.
    private func purgeOneAtATime(form: FormEnablementRules) -> Bool {
        let root = self
        // A calculated answer can come back once it is removed; it is not removed twice.
        var removed: Set<ResponsePath> = []
        var position = 0
        var removesInThisVisit = false
        // Removing the unused containers without an answer leaves none; one that is back by the next such removal was
        // made again, by a calculation, and removing it again would not end.
        var removesOnlyContainers = false
        while true {
            guard let enablement = root.keptEnablement() else {
                return false
            }
            guard !enablement.isBeyondLimit else {
                return true
            }
            let revision = root.revision
            let removals = Self.disabledAnswers(in: enablement, form: form, responses: root.responses, from: position)
                .filter { !removed.contains($0.path) }
            if removals.isEmpty, removesInThisVisit {
                // The visit ends; the next one starts from the beginning with the evaluation already made.
                position = 0
                removesInThisVisit = false
                continue
            }
            let removal = removals.first
            if let removal {
                removed.insert(removal.path)
            }
            guard let (updated, removesContainer) = Self.removing(removal?.path, from: root.responses, of: root.questionnaire) else {
                return true
            }
            guard removal != nil || !removesOnlyContainers else {
                return false
            }
            removesOnlyContainers = removal == nil
            let outcome = root.assign(updated, at: revision)
            guard outcome != .interrupted else {
                return false
            }
            // Removing an answer keeps the positions of the occurrences before it, so the visit continues there, and the next
            // visit looks at their enablement again; a removed container can move occurrences anywhere, and a calculated
            // answer that changed with the removal can move every occurrence after it, so then the visit starts again.
            let continuesVisit = outcome == .complete && !removesContainer
                && removal.map { !Self.removesItsContainer($0.path, from: updated) } ?? false
            position = continuesVisit ? removal?.occurrence ?? 0 : 0
            removesInThisVisit = continuesVisit
        }
    }

    /// Stores `updated`, made from the answers at `before`, as the answers, which recalculates the calculated answers;
    /// nothing is stored if the answers changed since.
    private func assign(_ updated: Responses, at before: Revision) -> OneChangeOutcome {
        guard revision == before else {
            return .interrupted
        }
        let interruptions = interruptedRecalculations
        responses = updated
        guard interruptedRecalculations == interruptions else {
            return .interrupted
        }
        return revision.isSuccessor(of: before) ? .complete : .recalculated
    }

    /// Removes the answers of the disabled tasks of a form without expressions and calculations, and the unused containers,
    /// in one change. The last evaluation of the result is kept for it.
    private func purgeInOneChange(form: FormEnablementRules) -> OneChangeOutcome {
        let start = revision
        guard let (updated, evaluated) = removalsInOneChange(form: form), revision == start else {
            return .interrupted
        }
        guard let updated else {
            return .complete
        }
        let outcome = assign(updated, at: start)
        guard outcome == .complete else {
            return outcome
        }
        if let evaluated {
            enablementCache.evaluation = evaluated
            enablementCache.observed = [:]
            enablementCache.revision = revision
        }
        return .complete
    }

    /// The answers without those of the disabled tasks and without the unused containers, `nil` if nothing is removed, and
    /// the evaluation of the result if one was made; `nil` if the answers changed while they were evaluated.
    ///
    /// A container that disappears, because it is unused, because it goes with a removed answer or because it holds nothing
    /// once an answer is removed, can move the occurrences that later conditions read; the removals stop after it, and the
    /// result is evaluated again before the next ones. Each further evaluation takes a container away, so there are at
    /// most as many as there are containers, and one more.
    private func removalsInOneChange(form: FormEnablementRules) -> (updated: Responses?, evaluated: FormEnablement?)? {
        var updated: Responses?
        var evaluated: FormEnablement?
        while true {
            guard let enablement = evaluated ?? keptEnablement() else {
                return nil
            }
            guard !enablement.isBeyondLimit else {
                return (updated, evaluated)
            }
            var next = updated ?? responses
            // In document order, up to a removal that takes a container away, with its own answer or by leaving the one
            // that holds it empty: that can move the occurrences a later question reads, so the rest waits for the next
            // evaluation.
            var removesContainer = false
            var removed = 0
            for removal in Self.disabledAnswers(in: enablement, form: form, responses: next, from: 0) {
                removesContainer = !next[removal.path].nestedResponses.isEmpty
                next[removal.path] = .init(value: .none)
                removed += 1
                removesContainer = removesContainer || Self.leavesItsContainerEmpty(removal.path, in: next)
                if removesContainer {
                    break
                }
            }
            let cleanup = Self.removeUnusedContainers(in: &next, of: questionnaire)
            guard removed > 0 || cleanup.isChanged else {
                return (updated, evaluated)
            }
            updated = next.sanitized().responses
            guard let sanitized = updated, removesContainer || cleanup.removesContainer else {
                return (updated, nil)
            }
            guard let evaluation = guardedEnablement(answers: sanitized) else {
                return nil
            }
            evaluated = evaluation
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// The sanitized `responses` without the answer at `path` and without the unused containers, and whether a container
    /// was removed; `nil` if nothing is removed. What changed is recorded as it changes, since comparing the trees would
    /// follow their depth.
    private static func removing(
        _ path: ResponsePath?,
        from responses: Responses,
        of questionnaire: Questionnaire
    ) -> (responses: Responses, removesContainer: Bool)? {
        var updated = responses
        // The containers of the removed answer go with it.
        var removesContainer = false
        if let path {
            removesContainer = !updated[path].nestedResponses.isEmpty
            updated[path] = .init(value: .none)
        }
        let cleanup = removeUnusedContainers(in: &updated, of: questionnaire)
        guard path != nil || cleanup.isChanged else {
            return nil
        }
        return (updated.sanitized().responses, removesContainer || cleanup.removesContainer)
    }

    /// Whether the container that holds the answer at `path` holds no answer and no container, so sanitizing takes it away.
    private static func leavesItsContainerEmpty(_ path: ResponsePath, in responses: Responses) -> Bool {
        guard let container = path.container.container,
              let answers = responses[container.response].nestedResponses[.choiceOption(container.optionId)] else {
            return false
        }
        return answers.allSatisfy { $0.value.value == .none && $0.value.nestedResponses.isEmpty }
    }

    /// Whether the container that holds the answer at `path` is gone from `responses`, which are sanitized.
    private static func removesItsContainer(_ path: ResponsePath, from responses: Responses) -> Bool {
        path.container.container.map { responses[$0.response].nestedResponses[.choiceOption($0.optionId)] == nil } ?? false
    }

    /// The stored answers of the disabled tasks from the occurrence `position` on, in document order.
    private static func disabledAnswers(
        in enablement: FormEnablement,
        form: FormEnablementRules,
        responses: Responses,
        from position: Int
    ) -> [(occurrence: Int, path: ResponsePath)] {
        enablement.items.indices[min(position, enablement.items.count)...].compactMap { occurrence in
            guard enablement.states[occurrence] == .disabled, let path = enablement.storage[occurrence],
                  case .task(let task) = form.items[enablement.items[occurrence]] else {
                return nil
            }
            let response = responses[path][task.id]
            return response.value != .none || !response.nestedResponses.isEmpty ? (occurrence, path.appending(taskId: task.id)) : nil
        }
    }

    /// Removes what no task asks for: the response of a display, and the follow-up responses of an option that is not
    /// selected or of a task without follow-up tasks. The containers still to visit are kept in an array, so that deep
    /// follow-ups cannot overflow the stack. Returns whether anything was removed, and whether a container was.
    private static func removeUnusedContainers(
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
