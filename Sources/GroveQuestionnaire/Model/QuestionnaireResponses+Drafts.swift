//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// A serializable snapshot of partially collected responses, so an interrupted
    /// questionnaire can be resumed instead of losing all progress.
    ///
    /// Drafts contain participant health data: persist them encrypted at rest (e.g. a
    /// file protected with `FileProtectionType.complete`) and delete them when the
    /// participant withdraws or the response is submitted.
    ///
    /// Attachments are referenced by their temporary file URL and survive only as long
    /// as those files do; custom question kinds must have `Codable` response values.
    public struct Draft: Codable, Hashable, Sendable {
        /// The id of the responses instance the draft was taken from.
        public let responsesId: UUID
        /// The ``Questionnaire/Metadata/id`` of the questionnaire being answered.
        public let questionnaireId: String
        /// The questionnaire's business version at capture time; a resumed draft must
        /// match, so answers never silently attach to a different instrument revision.
        public let questionnaireVersion: String?
        /// When the draft was taken.
        public let savedAt: Date
        let responses: EncodedResponses
    }

    /// An error occurring while taking or restoring a ``Draft``.
    public enum DraftError: Error, Equatable {
        /// The draft belongs to a different questionnaire (or version).
        case questionnaireMismatch
        /// The draft contains a response that cannot be serialized.
        case unsupportedResponseValue(taskId: String)
        /// The draft nests responses deeper than ``Questionnaire/maximumItemNesting`` levels.
        case nestedTooDeeply
        /// The draft holds follow-up responses to one option under its id and under its code, and both answer the same
        /// question.
        case conflictingFollowUpResponses(optionId: String)
        /// The draft names a task with characters that are canonically equivalent to its id but not the same, which the
        /// responses could not hold apart from it.
        case differentlyWrittenTaskId(String)
        /// The draft holds two selected tokens, or follow-up responses under two keys, that are canonically equivalent but
        /// not the same once each is read as the option it names, which the responses could not hold apart.
        case differentlyWrittenOptionKey(String)
    }

    /// Restores previously collected responses from a draft.
    ///
    /// - Throws: ``DraftError/questionnaireMismatch`` when the draft was taken from a
    ///     different questionnaire or version, also one written in other characters, ``DraftError/nestedTooDeeply`` when its responses nest deeper than
    ///     any questionnaire can, and ``DraftError/conflictingFollowUpResponses(optionId:)`` when it holds follow-up
    ///     answers to the same question under an option's id and under its code,
    ///     ``DraftError/differentlyWrittenTaskId(_:)`` when it names a task in other characters than its id, and
    ///     ``DraftError/differentlyWrittenOptionKey(_:)`` when two selected tokens of a choice, or two keys of follow-up
    ///     responses, differ only in their Unicode normalization once read as options.
    public convenience init(questionnaire: Questionnaire, resuming draft: Draft) throws {
        // The id and the version as written: in other characters they name another questionnaire.
        guard FHIRComparison.isSameText(draft.questionnaireId, questionnaire.id),
              FHIRComparison.isSameText(draft.questionnaireVersion, questionnaire.metadata.version) else {
            throw DraftError.questionnaireMismatch
        }
        self.init(id: draft.responsesId, questionnaire: questionnaire)
        self.responses = try draft.responses.restored(level: 1, tasks: questionnaire.sections.flatMap(\.tasks), of: questionnaire)
    }

    /// Takes a serializable snapshot of the current responses.
    public func draft() throws -> Draft {
        Draft(
            responsesId: id,
            questionnaireId: questionnaire.id,
            questionnaireVersion: questionnaire.metadata.version,
            savedAt: Date(),
            responses: try EncodedResponses(responses)
        )
    }
}


// MARK: Serialization

@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    struct EncodedResponses: Codable, Hashable, Sendable {
        var entries: [String: EncodedResponse]

        init(_ responses: Responses) throws {
            entries = try responses.reduce(into: [:]) { result, entry in
                result[entry.key] = try EncodedResponse(entry.value, taskId: entry.key)
            }
        }

        /// The responses of `tasks` at `level`, the top level being the first.
        func restored(level: Int, tasks: [Questionnaire.Task], of questionnaire: Questionnaire) throws -> Responses {
            guard entries.isEmpty || level <= Questionnaire.maximumItemNesting else {
                throw DraftError.nestedTooDeeply
            }
            let tasks = Dictionary(tasks.map { ($0.id, $0) }) { first, _ in first }
            var responses = Responses()
            for (taskId, encoded) in entries {
                let task = tasks[taskId]
                // The responses are keyed by canonically equivalent ids, so a key written otherwise than its task's id is
                // refused, since it would name the task for some readers and not for others.
                if let task, !task.id.utf8.elementsEqual(taskId.utf8) {
                    throw DraftError.differentlyWrittenTaskId(taskId)
                }
                if let response = try encoded.restored(level: level, task: task, of: questionnaire) {
                    responses[taskId] = response
                }
            }
            return responses
        }
    }

    struct EncodedResponse: Codable, Hashable, Sendable {
        enum EncodedValue: Codable, Hashable, Sendable {
            case string(String)
            case bool(Bool)
            case date(DateComponents, secondFraction: String)
            case number(Double)
            case quantity(Double, unitCode: String)
            case choice(selectedOptions: [String], freeTextOtherResponse: String?)
            /// Attachments survive by their temporary file location.
            case attachments([URL])
        }

        var value: EncodedValue
        var nestedResponses: [String: EncodedResponses]

        /// `nil` for an unanswered response — there is nothing to carry into the draft.
        init?(_ response: Response, taskId: String) throws {
            switch response.value {
            case .none:
                return nil
            case .string(let string):
                value = .string(string)
            case .bool(let bool):
                value = .bool(bool)
            case let .date(components, secondFraction):
                value = .date(components, secondFraction: secondFraction)
            case .number(let number):
                value = .number(number)
            case let .quantity(number, unitCode):
                value = .quantity(number, unitCode: unitCode)
            case .choice(let choice):
                value = .choice(
                    selectedOptions: choice.selectedOptions.sorted(),
                    freeTextOtherResponse: choice.freeTextOtherResponse
                )
            case .attachments(let attachments):
                value = .attachments(attachments.map(\.url))
            case .custom:
                // Custom values would need their own Codable bridge; refuse rather than
                // silently dropping the participant's answer.
                throw DraftError.unsupportedResponseValue(taskId: taskId)
            }
            nestedResponses = try response.nestedResponses.reduce(into: [:]) { result, entry in
                switch entry.key {
                case .choiceOption(let optionId):
                    result[optionId] = try EncodedResponses(entry.value)
                }
            }
        }

        /// The selected tokens, each as the id of the option it names. The selection holds tokens by canonical equivalence, so
        /// two that read as tokens in other characters, which it would hold as one, are refused.
        private static func restoredSelection(_ tokens: [String], id: (String) -> String) throws -> Set<String> {
            var selected: [String: ExactText] = [:]
            for token in tokens {
                let optionId = id(token)
                if let earlier = selected[optionId] {
                    guard earlier == ExactText(optionId) else {
                        throw DraftError.differentlyWrittenOptionKey(optionId)
                    }
                } else {
                    selected[optionId] = ExactText(optionId)
                }
            }
            return Set(selected.keys)
        }

        /// The response of `task` at `level`, the top level being the first.
        ///
        /// A selected token that names exactly one option, such as its code, and a container keyed by one, are restored as
        /// that option's id, so everything that reads the selection by id finds it; containers under the option's id and
        /// under its code are combined. The nested responses are restored
        /// first, so a draft nested too deeply is refused also when a value in it cannot be restored.
        func restored(level: Int, task: Questionnaire.Task?, of questionnaire: Questionnaire) throws -> Response? {
            let tokens: ChoiceOptionTokens?
            let options: [Questionnaire.Task.Kind.ChoiceConfig.Option]
            if case .choice(let config) = task?.kind.variant {
                tokens = ChoiceOptionTokens(config.options)
                options = config.options
            } else {
                tokens = nil
                options = []
            }
            func id(of token: String) -> String {
                if case .option(let position) = tokens?.match(token) { options[position].id } else { token }
            }
            let nested = try restoredNestedResponses(level: level, task: task, of: questionnaire, id: id(of:))
            let restoredValue: Response.Value
            switch value {
            case .string(let string):
                restoredValue = .string(string)
            case .bool(let bool):
                restoredValue = .bool(bool)
            case let .date(components, secondFraction):
                restoredValue = .date(components, secondFraction: secondFraction)
            case .number(let number):
                restoredValue = .number(number)
            case let .quantity(number, unitCode):
                restoredValue = .quantity(number, unitCode: unitCode)
            case let .choice(selectedOptions, freeTextOtherResponse):
                restoredValue = .choice(.init(
                    selectedOptions: try Self.restoredSelection(selectedOptions, id: id(of:)),
                    freeTextOtherResponse: freeTextOtherResponse
                ))
            case .attachments(let urls):
                // An attachment whose backing file is gone cannot be restored; drop the
                // answer (the participant re-attaches) rather than failing the resume.
                let attachments = urls.compactMap { try? CollectedAttachment(url: $0) }
                guard !attachments.isEmpty else {
                    return nil
                }
                restoredValue = .attachments(attachments)
            }
            var response = Response(value: restoredValue)
            response.nestedResponses = nested
            return response
        }

        /// The nested responses of `task` at `level`, each under the id of the option its key names; containers under an
        /// option's id and under its code are combined, unless both answer a question. Keys are combined only when they are
        /// the same characters once read: the responses key containers by canonical equivalence.
        private func restoredNestedResponses(
            level: Int,
            task: Questionnaire.Task?,
            of questionnaire: Questionnaire,
            id: (String) -> String
        ) throws -> [Response.NestedResponseIdentifier: Responses] {
            var nested: [Response.NestedResponseIdentifier: Responses] = [:]
            var written: [Response.NestedResponseIdentifier: ExactText] = [:]
            for (token, responses) in nestedResponses {
                let optionId = id(token)
                let key = Response.NestedResponseIdentifier.choiceOption(optionId)
                let restored = try responses.restored(level: level + 1, tasks: task.map(questionnaire.followUpTasks(of:)) ?? [], of: questionnaire)
                guard var merged = nested[key] else {
                    nested[key] = restored
                    written[key] = ExactText(optionId)
                    continue
                }
                guard written[key] == ExactText(optionId) else {
                    throw DraftError.differentlyWrittenOptionKey(optionId)
                }
                for (taskId, response) in restored {
                    guard merged[taskId].value == .none, merged[taskId].nestedResponses.isEmpty else {
                        throw DraftError.conflictingFollowUpResponses(optionId: id(token))
                    }
                    merged[taskId] = response
                }
                nested[key] = merged
            }
            return nested
        }
    }
}
