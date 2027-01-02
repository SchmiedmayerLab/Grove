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
    /// For each task among `tasks`, keyed as the responses hold them, that has an answer written with its own FHIR encoding in
    /// `responses` or in a container beneath it, the number of its answers there that the form counts.
    private static func answerCounts(
        among tasks: [String: GroveQuestionnaire.Questionnaire.Task],
        in responses: GroveQuestionnaire.QuestionnaireResponses.Responses
    ) -> [ExactText: Int] {
        var counts: [ExactText: Int] = [:]
        var encoded: Set<ExactText> = []
        var containers = [responses]
        while let container = containers.popLast() {
            for (taskId, response) in container {
                if let task = tasks[taskId], response.value != .none {
                    let id = ExactText(task.id)
                    counts[id, default: 0] += 1
                    if task.hasOwnFHIREncoding || response.value.encodesItself {
                        encoded.insert(id)
                    }
                }
                containers.append(contentsOf: response.nestedResponses.values)
            }
        }
        return counts.filter { encoded.contains($0.key) }
    }

    /// Refuses the response, as written, when an answer written with its own FHIR encoding is read otherwise by the form:
    /// when items are nested beneath it, when a condition compares it, or when a condition reads it and the written response
    /// does not hold an answer the question accepts for every answer the form counts.
    func refuseEncodedAnswersTheFormDoesNotRead(
        in responses: GroveQuestionnaire.QuestionnaireResponses,
        status: QuestionnaireResponseStatus
    ) throws {
        let questionnaire = responses.questionnaire
        let tasks = questionnaire.allTasks
        // Stored answers are found by the ids of their questions as the responses hold them, and references name questions by
        // their exact characters, as the form reads them.
        let declared = Dictionary(tasks.lazy.map { ($0.id, $0) }) { first, _ in first }
        let counts = Self.answerCounts(among: declared, in: responses.responses)
        guard !counts.isEmpty else {
            return
        }
        let parents = Set(tasks.compactMap { $0.parentTaskId.map(ExactText.init) })
        if let task = tasks.first(where: { task in
            counts[ExactText(task.id)] != nil && (parents.contains(ExactText(task.id)) || !questionnaire.followUpTasks(of: task).isEmpty)
        }) {
            throw FHIRResponseConversionError(
                "The answer of '\(task.id)' is written with its own FHIR encoding, beneath which the form cannot place the items "
                    + "nested under it, so the response cannot be \(status.rawValue)."
            )
        }
        // Every answer the form counts is written as one item at most, so the counts agree only when each is written with a
        // value its item accepts, as the written response counts answers.
        let accepted = Dictionary(
            tasks.lazy.filter { counts[ExactText($0.id)] != nil }.map { task in (ExactText(task.id), task.acceptedAnswerTypes) }
        ) { first, _ in first }
        let written = writtenAnswerCounts(accepting: accepted)
        // The conditions as the form compiles them and the export writes them, sections included.
        for (owner, condition) in questionnaire.ownedConditions(among: tasks) {
            if let taskId = condition.firstReference(where: { taskId, isComparison in isComparison && counts[ExactText(taskId)] != nil }) {
                throw FHIRResponseConversionError(
                    "The condition of '\(owner)' compares the answer of '\(taskId)', which is written with its own FHIR encoding "
                        + "that the form does not read, so the response cannot be \(status.rawValue)."
                )
            }
            if let taskId = condition.firstReference(where: { taskId, _ in
                counts[ExactText(taskId)].map { $0 != written[ExactText(taskId), default: 0] } ?? false
            }) {
                throw FHIRResponseConversionError(
                    "The condition of '\(owner)' reads the answer of '\(taskId)', whose own FHIR encoding does not write every answer "
                        + "with a value its question accepts, so the response cannot be \(status.rawValue)."
                )
            }
        }
    }

    /// For each linkId in `accepted`, the number of items of this response, at any depth, with an answer whose value is of a
    /// type the item accepts.
    private func writtenAnswerCounts(accepting accepted: [ExactText: Set<String>]) -> [ExactText: Int] {
        var written: [ExactText: Int] = [:]
        var pending = item ?? []
        while let next = pending.popLast() {
            if let linkId = next.linkId.value?.string, let types = accepted[ExactText(linkId)],
               (next.answer ?? []).contains(where: { $0.value?.writtenType.map(types.contains) ?? false }) {
                written[ExactText(linkId), default: 0] += 1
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

    /// The `value[x]` members an answer of the task's item accepts, as the written response counts answers: a choice accepts
    /// the types of its options, a Coding when it has none, and a string when it takes another answer.
    fileprivate var acceptedAnswerTypes: Set<String> {
        guard let type = try? ModelsR4.QuestionnaireItem.itemType(for: self).rawValue else {
            return []
        }
        guard case .choice(let config) = kind.variant, !config.options.isEmpty else {
            return PairRules.answerTypes[type] ?? []
        }
        var types = Set(config.options.map { option in
            switch option.answerValue {
            case .string: "valueString"
            case .integer: "valueInteger"
            case .date: "valueDate"
            case .time: "valueTime"
            case nil: "valueCoding"
            }
        })
        if config.hasFreeTextOtherOption {
            types.insert("valueString")
        }
        return types
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireResponseItemAnswer.ValueX {
    /// The `value[x]` member the answer is written as; none for a primitive that holds only extensions.
    fileprivate var writtenType: String? {
        switch self {
        case .attachment: "valueAttachment"
        case .boolean(let value): value.value == nil ? nil : "valueBoolean"
        case .coding: "valueCoding"
        case .date(let value): value.value == nil ? nil : "valueDate"
        case .dateTime(let value): value.value == nil ? nil : "valueDateTime"
        case .decimal(let value): value.value == nil ? nil : "valueDecimal"
        case .integer(let value): value.value == nil ? nil : "valueInteger"
        case .quantity: "valueQuantity"
        case .reference: "valueReference"
        case .string(let value): value.value == nil ? nil : "valueString"
        case .time(let value): value.value == nil ? nil : "valueTime"
        case .uri(let value): value.value == nil ? nil : "valueUri"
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
