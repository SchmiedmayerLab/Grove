//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// The answers beneath an answer, `levels` items deep, each one item beneath the one before.
private func nestedItems(_ levels: Int) -> [QuestionnaireResponseItem] {
    var items: [QuestionnaireResponseItem] = []
    for level in (0..<levels).reversed() {
        var item = QuestionnaireResponseItem(linkId: "level-\(level)".asFHIRStringPrimitive())
        item.item = items.isEmpty ? nil : items
        items = [item]
    }
    return items
}

/// A kind whose answer writer nests `NestingKind.levels` items beneath its answer.
private struct NestingKind: QuestionKindDefinitionWithFHIRSupport {
    nonisolated(unsafe) static var levels = 0

    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }

    static func parse(_ item: QuestionnaireItem) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> EmptyQuestionKindConfig? {
        nil
    }

    static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> QuestionnaireItemType {
        .string
    }

    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [QuestionnaireResponseItemAnswer] {
        var answer = QuestionnaireResponseItemAnswer(value: .string("entry"))
        answer.item = nestedItems(levels - 1)
        return [answer]
    }
}

/// A custom value that writes itself with `levels` items beneath its answer.
private struct NestingValue: QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport {
    var levels = 0

    var isEmpty: Bool {
        levels == 0
    }

    init() {}

    init(levels: Int) {
        self.levels = levels
    }

    func toFHIR(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [QuestionnaireResponseItemAnswer] {
        var answer = QuestionnaireResponseItemAnswer(value: .string("entry"))
        answer.item = nestedItems(levels - 1)
        return [answer]
    }
}

/// A kind that says nothing about FHIR; its answers are custom values that write themselves.
private struct PlainKind: QuestionKindDefinition {
    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }
}

/// A kind whose item type cannot be written, for a reason that names no item.
private struct UnwritableKind: QuestionKindDefinitionWithFHIREncodingSupport {
    struct Unwritable: LocalizedError {
        var errorDescription: String? {
            "The kind has no item type."
        }
    }

    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }

    static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> QuestionnaireItemType {
        throw Unwritable()
    }

    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [QuestionnaireResponseItemAnswer] {
        []
    }
}


/// Questionnaires and answers the completed export cannot write are refused with the reason, and the item it concerns.
@Suite
struct QuestionnaireWritingRefusalTests {
    private static func questionnaire(_ tasks: [GroveQuestionnaire.Questionnaire.Task]) -> GroveQuestionnaire.Questionnaire {
        GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/writing")!,
            version: "1.0.0",
            language: "en-US",
            title: "Writing"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: tasks)
        }
    }

    private static func export(_ responses: QuestionnaireResponses, status: QuestionnaireResponseStatus) throws -> ModelsR4.QuestionnaireResponse {
        try ModelsR4.QuestionnaireResponse(
            responses,
            status: status,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
    }

    /// An integer bound, slider step or initial value beyond what FHIR writes as an integer is refused, naming the question,
    /// when the questionnaire is written and when a completed or amended response is, also with answers that can be written.
    @Test(arguments: ["bound", "slider step", "initial value"])
    func anIntegerFHIRCannotWriteIsRefused(place: String) throws {
        let huge = 1e20
        let config = GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig(
            inputMode: place == "slider step" ? .slider(stepValue: huge) : .numberPad(.integer),
            maximum: place == "bound" ? huge : nil,
            valueKind: .integer
        )
        let questionnaire = Self.questionnaire([
            .init(id: "count", title: "Count", kind: .numeric(config), initialValue: place == "initial value" ? .number(huge) : nil)
        ])
        let reason = "The \(place) 1e+20 of 'count' is not an integer FHIR can write"
        let error = #expect(throws: ExportError.self) {
            try ModelsR4.Questionnaire(questionnaire)
        }
        #expect(error?.errorDescription == reason)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["count"] = .init(value: .number(3))
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            let refusal = #expect(throws: FHIRResponseConversionError.self) {
                _ = try Self.export(responses, status: status)
            }
            #expect(refusal?.errorDescription == "The questionnaire cannot be written as FHIR (\(reason)), so whether its items are enabled "
                + "cannot be decided and the response cannot be \(status.rawValue).")
        }
        #expect(try Self.export(responses, status: .inProgress).item?.first?.answer?.map(\.value) == [.integer(3)])
    }

    /// An answer writer, of a kind or of a custom value, may nest items beneath its answer; a response nesting items
    /// deeper than a questionnaire may is refused, in progress too, and one exactly as deep is written.
    @Test(arguments: [false, true])
    func answersNestedDeeperThanAQuestionnaireAreRefused(isCustomValue: Bool) throws {
        let kind: GroveQuestionnaire.Questionnaire.Task.Kind = isCustomValue
            ? .custom(PlainKind.self, config: .init())
            : .custom(NestingKind.self, config: .init())
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([.init(id: "nested", title: "Nested", kind: kind)]))
        defer {
            NestingKind.levels = 0
        }
        func write(levels: Int) throws -> ModelsR4.QuestionnaireResponse {
            NestingKind.levels = levels
            responses.responses["nested"] = .init(value: isCustomValue ? .custom(NestingValue(levels: levels)) : .string("entry"))
            return try Self.export(responses, status: .inProgress)
        }
        let maximum = GroveQuestionnaire.Questionnaire.maximumItemNesting
        // The question is the first level, and the items beneath its answer the levels after it.
        var level = try #require(write(levels: maximum).item?.first?.answer?.first?.item?.first)
        var depth = 2
        while let next = level.item?.first {
            level = next
            depth += 1
        }
        #expect(depth == maximum)
        let error = #expect(throws: FHIRResponseConversionError.self) {
            _ = try write(levels: maximum + 1)
        }
        #expect(error?.errorDescription == "The answers of section 'entry' nest items deeper than \(maximum) levels")
    }

    /// A condition the export cannot write is refused with the item whose condition it is, and so is an item type a kind
    /// cannot write for a reason that names no item.
    @Test
    func aDefinitionTheExportCannotWriteNamesItsItem() throws {
        let gated = Self.questionnaire([
            .init(id: "source", title: "Source", kind: .boolean, isOptional: true),
            .init(id: "gate", title: "Gate", kind: .boolean, enabledCondition: .isMissingResponse(taskId: "source"))
        ])
        let condition = #expect(throws: ExportError.self) {
            try ModelsR4.Questionnaire(gated)
        }
        #expect(condition?.errorDescription?.hasPrefix("The condition of 'gate' cannot be written: ") == true)
        let unwritable = Self.questionnaire([.init(id: "custom", title: "Custom", kind: .custom(UnwritableKind.self, config: .init()))])
        let itemType = #expect(throws: ExportError.self) {
            try ModelsR4.Questionnaire(unwritable)
        }
        #expect(itemType?.errorDescription == "Item 'custom' cannot be written: The kind has no item type.")
    }
}
