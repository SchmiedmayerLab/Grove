//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
private import GroveFoundation
public import GroveQuestionnaire
public import ModelsR4


/// Every question item of a response, including those nested beneath a parent question, keyed by `linkId`.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ResponseItemIndex {
    private var items: [String: QuestionnaireResponseItem] = [:]
    private let questionIDs: Set<String>
    private let groupIDs: Set<String>
    private let followUpIDs: Set<String>

    init(items: [QuestionnaireResponseItem], questionnaire: GroveQuestionnaire.Questionnaire) throws(QuestionnaireResponseImportError) {
        var questions: Set<String> = []
        var groups: Set<String> = []
        var followUps: Set<String> = []
        for section in questionnaire.sections {
            if let group = section.fhirGroupId {
                groups.insert(group)
            }
            for task in section.tasks {
                questions.insert(task.id)
                groups.formUnion(task.groupPath.map { $0.id })
                followUps.formUnion(task.kind.followUpTasks.map { $0.id })
            }
        }
        questionIDs = questions
        groupIDs = groups
        followUpIDs = followUps
        try collect(items)
    }

    func item(for linkId: String) -> QuestionnaireResponseItem? {
        items[linkId]
    }

    private mutating func collect(_ items: [QuestionnaireResponseItem]) throws(QuestionnaireResponseImportError) {
        for item in items {
            guard let linkId = item.linkId.value?.string else {
                throw .unknownLinkId("")
            }
            if groupIDs.contains(linkId) {
                try collect(item.item ?? [])
                for answer in item.answer ?? [] {
                    try collect(answer.item ?? [])
                }
                continue
            }
            // Follow-ups are read from the choice answer that carries them.
            if followUpIDs.contains(linkId) {
                continue
            }
            guard questionIDs.contains(linkId) else {
                throw .unknownLinkId(linkId)
            }
            guard self.items[linkId] == nil else {
                throw .duplicateLinkId(linkId)
            }
            self.items[linkId] = item
            try collect(item.item ?? [])
            for answer in item.answer ?? [] {
                try collect((answer.item ?? []).filter { child in
                    guard let childID = child.linkId.value?.string else {
                        return true
                    }
                    return !followUpIDs.contains(childID)
                })
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// Reads a FHIR R4 `QuestionnaireResponse` back into the answers Grove collected.
    ///
    /// The response must answer `questionnaire`: when both name a canonical, the response's
    /// `questionnaire` must be that questionnaire's `url|version`. Group wrappers, answers nested
    /// beneath a parent question, and follow-up answers nested beneath a selected choice are
    /// restored to the places export wrote them. An unanswered question stays unanswered; declared
    /// initial values are not reapplied, because the stored response is the record of what was answered.
    ///
    /// - Parameters:
    ///   - response: The response to read. Its items must use the questionnaire's `linkId`s.
    ///   - questionnaire: The questionnaire the response answers, already imported or authored in Grove.
    /// - Throws: ``QuestionnaireResponseImportError`` when the response does not fit the questionnaire
    ///     or carries an answer Grove cannot represent.
    public convenience init(
        importing response: ModelsR4.QuestionnaireResponse,
        for questionnaire: GroveQuestionnaire.Questionnaire
    ) throws(QuestionnaireResponseImportError) {
        try Self.checkCanonical(of: response, matches: questionnaire)
        try Self.rejectModifierExtensions(response.modifierExtension ?? [], at: "QuestionnaireResponse")
        let rawID = response.identifier?.value?.value?.string
        let id = rawID.flatMap(UUID.init(uuidString:)) ?? UUID()
        self.init(id: id, questionnaire: questionnaire)
        // The designated initializer seeds declared initial values. A stored response replaces them.
        self.responses = Responses()
        let index = try ResponseItemIndex(items: response.item ?? [], questionnaire: questionnaire)
        var restored = Responses()
        for section in questionnaire.sections {
            for task in section.tasks {
                guard let item = index.item(for: task.id) else {
                    continue
                }
                restored[task.id] = try Self.response(from: item, task: task, index: index)
            }
        }
        self.responses = restored
    }

    /// The response answers this questionnaire, or names no questionnaire at all.
    private static func checkCanonical(
        of response: ModelsR4.QuestionnaireResponse,
        matches questionnaire: GroveQuestionnaire.Questionnaire
    ) throws(QuestionnaireResponseImportError) {
        guard let url = questionnaire.metadata.url, let version = questionnaire.metadata.version else {
            return
        }
        let expected = "\(url.absoluteString)|\(version)"
        guard let actual = response.questionnaire?.value?.description else {
            return
        }
        guard actual == expected else {
            throw .questionnaireMismatch(expected: expected, actual: actual)
        }
    }

    private static func rejectModifierExtensions(
        _ extensions: [Extension],
        at path: String
    ) throws(QuestionnaireResponseImportError) {
        guard let modifier = extensions.first else {
            return
        }
        let url = modifier.url.value?.url.absoluteString ?? path
        throw .unsupportedModifierExtension("\(path): \(url)")
    }

    /// The Grove answer of one question, including follow-ups nested beneath a selected choice.
    private static func response(
        from item: QuestionnaireResponseItem,
        task: GroveQuestionnaire.Questionnaire.Task,
        index: ResponseItemIndex
    ) throws(QuestionnaireResponseImportError) -> Response {
        try rejectModifierExtensions(item.modifierExtension ?? [], at: task.id)
        let answers = item.answer ?? []
        for answer in answers {
            try rejectModifierExtensions(answer.modifierExtension ?? [], at: task.id)
        }
        return try decodedResponse(from: answers, task: task, index: index)
    }

    private static func decodedResponse(
        from answers: [QuestionnaireResponseItemAnswer],
        task: GroveQuestionnaire.Questionnaire.Task,
        index: ResponseItemIndex
    ) throws(QuestionnaireResponseImportError) -> Response {
        switch task.kind.variant {
        case .instructional:
            guard answers.isEmpty else {
                throw .answerMismatch(linkId: task.id, reason: "an instructional item carries no answer")
            }
            return Response(value: .none)
        case .boolean:
            let value = try onlyValue(in: answers, linkId: task.id)
            return Response(value: .bool(try boolValue(value, linkId: task.id)))
        case .freeText(let config):
            let value = try onlyValue(in: answers, linkId: task.id)
            return Response(value: .string(try textValue(value, expectsURL: config.expectsURL, linkId: task.id)))
        case .numeric(let config):
            return Response(value: try numericValue(answers, config: config, linkId: task.id))
        case .dateTime:
            let value = try onlyValue(in: answers, linkId: task.id)
            return Response(value: .date(try dateValue(value, linkId: task.id)))
        case .fileAttachment:
            var files: [CollectedAttachment] = []
            for answer in answers {
                files.append(try attachment(from: answer, linkId: task.id))
            }
            return Response(value: .attachments(files))
        case .choice(let config):
            return try choiceResponse(answers, config: config, task: task, index: index)
        case .custom:
            throw .customKindNotImportable(task.id)
        }
    }

    private static func onlyValue(
        in answers: [QuestionnaireResponseItemAnswer],
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> QuestionnaireResponseItemAnswer.ValueX {
        guard answers.count == 1, let value = answers[0].value else {
            throw .answerMismatch(linkId: linkId, reason: "expected exactly one answer")
        }
        return value
    }

    private static func boolValue(
        _ value: QuestionnaireResponseItemAnswer.ValueX,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> Bool {
        guard case .boolean(let flag) = value, let answer = flag.value?.bool else {
            throw .answerMismatch(linkId: linkId, reason: "expected a boolean")
        }
        return answer
    }

    private static func textValue(
        _ value: QuestionnaireResponseItemAnswer.ValueX,
        expectsURL: Bool,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> String {
        if expectsURL {
            guard case .uri(let uri) = value, let url = uri.value?.url else {
                throw .answerMismatch(linkId: linkId, reason: "expected a URI")
            }
            return url.absoluteString
        }
        guard case .string(let text) = value, let answer = text.value?.string else {
            throw .answerMismatch(linkId: linkId, reason: "expected text")
        }
        return answer
    }

    private static func numericValue(
        _ answers: [QuestionnaireResponseItemAnswer],
        config: GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> Response.Value {
        let value = try onlyValue(in: answers, linkId: linkId)
        switch (config.valueKind, value) {
        case let (.integer, .integer(number)):
            guard let integer = number.value?.integer else {
                throw .answerMismatch(linkId: linkId, reason: "expected an integer")
            }
            return .number(Double(integer))
        case let (.decimal, .decimal(number)):
            guard let decimal = number.value?.decimal else {
                throw .answerMismatch(linkId: linkId, reason: "expected a decimal")
            }
            return .number(decimal.doubleValue)
        case let (.quantity, .quantity(quantity)):
            return try quantityValue(quantity, config: config, linkId: linkId)
        default:
            throw .answerMismatch(linkId: linkId, reason: "the value type does not match the question")
        }
    }

    private static func quantityValue(
        _ quantity: Quantity,
        config: GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> Response.Value {
        guard let decimal = quantity.value?.value?.decimal else {
            throw .answerMismatch(linkId: linkId, reason: "expected a quantity")
        }
        let amount = decimal.doubleValue
        if config.unitOptions.isEmpty {
            return .number(amount)
        }
        guard let code = quantity.code?.value?.string else {
            throw .answerMismatch(linkId: linkId, reason: "the quantity names no unit")
        }
        return .quantity(amount, unitCode: code)
    }

    private static func dateValue(
        _ value: QuestionnaireResponseItemAnswer.ValueX,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> DateComponents {
        switch value {
        case .date(let date):
            guard let date = date.value else {
                throw .answerMismatch(linkId: linkId, reason: "expected a date")
            }
            return DateComponents(year: date.year, month: date.month.map(numericCast), day: date.day.map(numericCast))
        case .time(let time):
            guard let time = time.value else {
                throw .answerMismatch(linkId: linkId, reason: "expected a time")
            }
            return DateComponents(
                hour: numericCast(time.hour),
                minute: numericCast(time.minute),
                second: time.wholeSeconds,
                nanosecond: time.nanoseconds
            )
        case .dateTime(let dateTime):
            guard let dateTime = dateTime.value else {
                throw .answerMismatch(linkId: linkId, reason: "expected a date and time")
            }
            return DateComponents(
                timeZone: dateTime.time == nil ? nil : dateTime.timeZone,
                year: dateTime.date.year,
                month: dateTime.date.month.map(numericCast),
                day: dateTime.date.day.map(numericCast),
                hour: (dateTime.time?.hour).map(numericCast),
                minute: (dateTime.time?.minute).map(numericCast),
                second: dateTime.time?.wholeSeconds,
                nanosecond: dateTime.time?.nanoseconds
            )
        default:
            throw .answerMismatch(linkId: linkId, reason: "expected a date, time, or date and time")
        }
    }

    private static func attachment(
        from answer: QuestionnaireResponseItemAnswer,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> CollectedAttachment {
        guard case .attachment(let attachment) = answer.value,
              let base64 = attachment.data?.value?.dataString,
              let data = Data(base64Encoded: base64) else {
            throw .answerMismatch(linkId: linkId, reason: "expected an attachment with inline data")
        }
        let filename = attachment.title?.value?.string ?? "attachment"
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let file = directory.appending(path: filename)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file)
            let type: MIMEType?
            if let rawType = attachment.contentType?.value?.string {
                type = MIMEType(rawValue: rawType)
            } else {
                type = nil
            }
            return try CollectedAttachment(url: file, contentType: type)
        } catch {
            throw .answerMismatch(linkId: linkId, reason: "the attachment could not be stored")
        }
    }

    private static func choiceResponse(
        _ answers: [QuestionnaireResponseItemAnswer],
        config: GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig,
        task: GroveQuestionnaire.Questionnaire.Task,
        index: ResponseItemIndex
    ) throws(QuestionnaireResponseImportError) -> Response {
        var selected: Set<String> = []
        var other: String?
        var nested: [Response.NestedResponseIdentifier: Responses] = [:]
        for answer in answers {
            guard let value = answer.value else {
                throw .answerMismatch(linkId: task.id, reason: "a choice answer has no value")
            }
            if let option = try option(matching: value, in: config, linkId: task.id) {
                selected.insert(option.id)
                if let followUps = answer.item, !followUps.isEmpty {
                    nested[.choiceOption(option.id)] = try followUpResponses(followUps, of: task, index: index)
                }
            } else if config.hasFreeTextOtherOption, case .string(let text) = value, let written = text.value?.string {
                guard other == nil else {
                    throw .answerMismatch(linkId: task.id, reason: "more than one free-text answer")
                }
                other = written
            } else {
                throw .answerMismatch(linkId: task.id, reason: "the answer matches no option")
            }
        }
        guard !selected.isEmpty || other != nil else {
            throw .answerMismatch(linkId: task.id, reason: "a choice item carries no answer")
        }
        return Response(
            value: .choice(.init(selectedOptions: selected, freeTextOtherResponse: other)),
            nestedResponses: nested
        )
    }

    /// The option a choice answer names, or `nil` when the answer is not one of the options.
    private static func option(
        matching value: QuestionnaireResponseItemAnswer.ValueX,
        in config: GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option? {
        switch value {
        case .coding(let coding):
            guard let code = coding.code?.value?.string else {
                throw .answerMismatch(linkId: linkId, reason: "a coding answer names no code")
            }
            do {
                return try ChoiceOptionResolver.coding(system: coding.system?.value?.url, code: code, in: config.options)
            } catch {
                throw .answerMismatch(linkId: linkId, reason: "the coding matches more than one option")
            }
        case .string(let text):
            guard let written = text.value?.string else {
                return nil
            }
            return config.options.first { $0.answerValue == .string(written) }
        case .integer(let number):
            guard let written = number.value?.integer else {
                return nil
            }
            return config.options.first {
                $0.answerValue == GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option.AnswerValue.integer(Int(written))
            }
        case .date, .time:
            return try temporalOption(matching: value, in: config, linkId: linkId)
        default:
            return nil
        }
    }

    private static func temporalOption(
        matching value: QuestionnaireResponseItemAnswer.ValueX,
        in config: GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig,
        linkId: String
    ) throws(QuestionnaireResponseImportError) -> GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option? {
        let components = try dateValue(value, linkId: linkId)
        return config.options.first { option in
            switch option.answerValue {
            case .date(let date), .time(let date):
                date.year == components.year && date.month == components.month && date.day == components.day
                    && date.hour == components.hour && date.minute == components.minute
            case .string, .integer, nil:
                false
            }
        }
    }

    /// Follow-up answers nested beneath one selected option.
    private static func followUpResponses(
        _ items: [QuestionnaireResponseItem],
        of task: GroveQuestionnaire.Questionnaire.Task,
        index: ResponseItemIndex
    ) throws(QuestionnaireResponseImportError) -> Responses {
        var responses = Responses()
        let followUps = Dictionary(
            uniqueKeysWithValues: task.kind.followUpTasks.map { ($0.id, $0) }
        )
        for item in items {
            guard let linkId = item.linkId.value?.string else {
                throw .answerMismatch(linkId: task.id, reason: "a nested item has no linkId")
            }
            // A child question of this task is stored beside it, not as a follow-up of the choice.
            guard let followUp = followUps[linkId] else {
                continue
            }
            responses[followUp.id] = try response(from: item, task: followUp, index: index)
        }
        return responses
    }
}
