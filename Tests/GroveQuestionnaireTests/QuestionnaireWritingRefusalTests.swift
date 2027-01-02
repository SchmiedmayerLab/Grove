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

/// An extension with `levels` extensions nested in it, itself included.
private func nestedExtension(_ levels: Int) -> Extension {
    var innermost = Extension(url: "https://example.org/fhir/StructureDefinition/level", value: .string("innermost"))
    for _ in 1..<max(levels, 1) {
        innermost = Extension(extension: [innermost], url: "https://example.org/fhir/StructureDefinition/level")
    }
    return innermost
}

/// A kind whose questionnaire item carries `DeepExtensionKind.extensions`.
private struct DeepExtensionKind: QuestionKindDefinitionWithFHIREncodingSupport {
    nonisolated(unsafe) static var extensions: [Extension] = []

    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }

    static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> QuestionnaireItemType {
        .string
    }

    static func fhirItemExtensions(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [Extension] {
        extensions
    }

    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [QuestionnaireResponseItemAnswer] {
        [.init(value: .string("entry"))]
    }
}

/// A business identifier assigned by a reference whose identifier is assigned in turn, `levels` identifiers deep.
private func nestedIdentifier(_ levels: Int) -> Identifier {
    var identifier = Identifier(value: "innermost".asFHIRStringPrimitive())
    for _ in 1..<max(levels, 1) {
        identifier = Identifier(assigner: Reference(identifier: identifier))
    }
    return Identifier(assigner: identifier.assigner, system: "urn:responses".asFHIRURIPrimitive(), value: "response-1".asFHIRStringPrimitive())
}

/// `value` written as JSON on a worker thread's stack, as the completed export writes it, and read again with FHIRModels'
/// default decoder, which reads 64 coding-path components deep. The decoder is the test's own check and runs on a larger
/// stack.
private func readAgain<Value: Codable>(_ value: Value) throws -> Value {
    let json = try onThread { try JSONEncoder().encode(value) }
    return try onThread(withStack: 8192) { try JSONDecoder().decode(Value.self, from: json) }
}

/// A custom value that writes `answers`.
private struct WrittenAnswers: QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport, @unchecked Sendable {
    var answers: [QuestionnaireResponseItemAnswer] = []

    var isEmpty: Bool {
        answers.isEmpty
    }

    init() {}

    init(_ answers: [QuestionnaireResponseItemAnswer]) {
        self.answers = answers
    }

    func toFHIR(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [QuestionnaireResponseItemAnswer] {
        answers
    }
}

/// A custom value that writes `answers` and, while it writes them, replaces its own stored answer in `target` with a string.
private struct ReplacedWhileWritten: QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport, @unchecked Sendable {
    nonisolated(unsafe) static weak var target: QuestionnaireResponses?
    var answers: [QuestionnaireResponseItemAnswer] = []

    var isEmpty: Bool {
        answers.isEmpty
    }

    init() {}

    init(_ answers: [QuestionnaireResponseItemAnswer]) {
        self.answers = answers
    }

    func toFHIR(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [QuestionnaireResponseItemAnswer] {
        Self.target?.responses[task.id] = .init(value: .string("Changed"))
        return answers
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
    @Test(.serialized, arguments: [false, true])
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

    /// The extensions a custom kind writes on its item may nest eight elements deep: a chain of eight extensions is written
    /// and read again whole, and a completed response checks it on a worker thread's stack; a chain of nine is refused,
    /// naming the item.
    @Test
    func extensionsOfAnItemNestAtMostEightElements() throws {
        defer {
            DeepExtensionKind.extensions = []
        }
        let extended = Self.questionnaire([.init(id: "deep", title: "Deep", kind: .custom(DeepExtensionKind.self, config: .init()))])
        DeepExtensionKind.extensions = [nestedExtension(8)]
        let written = try readAgain(ModelsR4.Questionnaire(extended))
        let item = try #require(written.item?.first)
        #expect(item.linkId.value?.string == "deep")
        #expect((item.extension ?? []).filter { $0.url.value?.url.absoluteString == "https://example.org/fhir/StructureDefinition/level" } == [nestedExtension(8)])
        let responses = QuestionnaireResponses(questionnaire: extended)
        responses.responses["deep"] = .init(value: .string("entry"))
        #expect(try onThread { try Self.export(responses, status: .completed) }.item?.count == 1)
        DeepExtensionKind.extensions = [nestedExtension(9)]
        let error = #expect(throws: ExportError.self) {
            try ModelsR4.Questionnaire(extended)
        }
        #expect(error?.errorDescription == "The elements of item 'deep' nest more than 8 elements within each other")
    }

    /// An answer custom code writes may nest eight elements deep, counting each element and each primitive with
    /// extensions, but not items and answers. A value at the limit is written, in progress, encoded on a worker thread's
    /// stack and read again whole; one an element deeper is refused, also completed, naming the item.
    ///
    /// - coding: the Coding and seven extensions; eight are refused.
    /// - reference: the Reference, its Identifier and six extensions; seven are refused.
    /// - primitive: the string with extensions and seven extensions; eight are refused.
    /// - built-in: as primitive, written by a custom value stored for a free-text question, with no subject, author,
    ///   source or identifier.
    /// - items: eleven items nested beneath the answer make the question 12 items deep, the most a response holds, and the
    ///   innermost answer holds eight extensions, whose innermost lies at coding-path component 64 (48 for the answer, two
    ///   for each extension), the deepest FHIRModels reads; nine are refused.
    @Test(.serialized, arguments: ["coding", "reference", "primitive", "built-in", "items"])
    func answersNestAtMostEightElements(shape: String) throws {
        func answer(_ levels: Int) -> QuestionnaireResponseItemAnswer {
            switch shape {
            case "coding":
                var coding = Coding(code: "deep".asFHIRStringPrimitive(), system: "urn:deep".asFHIRURIPrimitive())
                coding.extension = [nestedExtension(levels)]
                return QuestionnaireResponseItemAnswer(value: .coding(coding))
            case "reference":
                let identifier = Identifier(extension: [nestedExtension(levels)], value: "deep".asFHIRStringPrimitive())
                return QuestionnaireResponseItemAnswer(value: .reference(Reference(identifier: identifier)))
            case "primitive", "built-in":
                var string = FHIRPrimitive(FHIRString("deep"))
                string.extension = [nestedExtension(levels)]
                return QuestionnaireResponseItemAnswer(value: .string(string))
            default:
                // Each item lies beneath the answer of the one before.
                var innermost = QuestionnaireResponseItemAnswer(value: .string("deepest"))
                innermost.extension = [nestedExtension(levels)]
                var item = QuestionnaireResponseItem(answer: [innermost], linkId: "level-10".asFHIRStringPrimitive())
                for level in (0..<10).reversed() {
                    var answer = QuestionnaireResponseItemAnswer(value: .string("entry"))
                    answer.item = [item]
                    item = QuestionnaireResponseItem(answer: [answer], linkId: "level-\(level)".asFHIRStringPrimitive())
                }
                var answer = QuestionnaireResponseItemAnswer(value: .string("entry"))
                answer.item = [item]
                return answer
            }
        }
        let accepted = ["coding": 7, "reference": 6, "primitive": 7, "built-in": 7, "items": 8][shape] ?? 0
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "coded", title: "Coded", kind: shape == "built-in" ? .freeText(.init()) : .custom(PlainKind.self, config: .init()))
        ]))
        responses.responses["coded"] = .init(value: .custom(WrittenAnswers([answer(accepted)])))
        let written = try readAgain(onThread { try Self.export(responses, status: .inProgress) })
        let item = try #require(written.item?.first)
        #expect(item.answer?.count == 1)
        #expect(try item.answer?.first == readAgain(answer(accepted)))
        responses.responses["coded"] = .init(value: .custom(WrittenAnswers([answer(accepted + 1)])))
        let innermost = shape == "items" ? "level-10" : "coded"
        for status in [QuestionnaireResponseStatus.inProgress, .completed] {
            let refusal = #expect(throws: FHIRResponseConversionError.self) {
                _ = try onThread { try Self.export(responses, status: status) }
            }
            #expect(refusal?.errorDescription == "The elements of item '\(innermost)' nest more than 8 elements within each other")
        }
    }

    /// An answer whose writer replaces its stored value with a string while it writes is walked as written: on a
    /// free-text question with no subject, author, source or identifier, a string with eight elements is written in
    /// progress and in the snapshot expressions read, and one with nine is refused in both.
    @Test
    func answersReplacedWhileWrittenAreWalkedAsWritten() throws {
        func answer(_ levels: Int) -> QuestionnaireResponseItemAnswer {
            var string = FHIRPrimitive(FHIRString("deep"))
            string.extension = [nestedExtension(levels)]
            return QuestionnaireResponseItemAnswer(value: .string(string))
        }
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "coded", title: "Coded", kind: .freeText(.init()))
        ]))
        ReplacedWhileWritten.target = responses
        responses.responses["coded"] = .init(value: .custom(ReplacedWhileWritten([answer(7)])))
        let written = try onThread { try Self.export(responses, status: .inProgress) }
        #expect(written.item?.first?.answer == [answer(7)])
        #expect(responses.responses["coded"].value == .string("Changed"))
        responses.responses["coded"] = .init(value: .custom(ReplacedWhileWritten([answer(7)])))
        let snapshot = try onThread { try ModelsR4.QuestionnaireResponse(evaluating: responses) }
        #expect(snapshot.item?.first?.answer == [answer(7)])
        #expect(responses.responses["coded"].value == .string("Changed"))
        let reason = "The elements of item 'coded' nest more than 8 elements within each other"
        responses.responses["coded"] = .init(value: .custom(ReplacedWhileWritten([answer(8)])))
        let refusal = #expect(throws: FHIRResponseConversionError.self) {
            _ = try onThread { try Self.export(responses, status: .inProgress) }
        }
        #expect(refusal?.errorDescription == reason)
        responses.responses["coded"] = .init(value: .custom(ReplacedWhileWritten([answer(8)])))
        let snapshotRefusal = #expect(throws: FHIRResponseConversionError.self) {
            _ = try onThread { try ModelsR4.QuestionnaireResponse(evaluating: responses) }
        }
        #expect(snapshotRefusal?.errorDescription == reason)
    }

    /// An answer writer whose items fan out is refused at the first item beyond the response's 12 levels, counting the
    /// question, before its elements are walked: twelve generated levels, each holding the level before it ten times, would
    /// be more than a hundred billion items walked in full.
    @Test(.timeLimit(.minutes(1)))
    func answersThatFanOutBeyondTheLimitAreRefusedEarly() throws {
        var level = QuestionnaireResponseItem(linkId: "leaf".asFHIRStringPrimitive())
        for _ in 0..<11 {
            var next = QuestionnaireResponseItem(linkId: "level".asFHIRStringPrimitive())
            next.item = Array(repeating: level, count: 10)
            level = next
        }
        var answer = QuestionnaireResponseItemAnswer(value: .string("entry"))
        answer.item = [level]
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "wide", title: "Wide", kind: .custom(PlainKind.self, config: .init()))
        ]))
        responses.responses["wide"] = .init(value: .custom(WrittenAnswers([answer])))
        let error = #expect(throws: FHIRResponseConversionError.self) {
            _ = try Self.export(responses, status: .inProgress)
        }
        #expect(error?.errorDescription == "The answers of section 'entry' nest items deeper than 12 levels")
    }

    /// Items beyond the 12th level are refused without listing the items around them: 100,000 answers share one list of
    /// 100,000 items, ten billion items if they were listed. With the shared answers on the 12th level, each item in the
    /// list is a 13th; on the 11th, each item in the list holds a 13th.
    @Test(.timeLimit(.minutes(1)), arguments: [12, 11])
    func itemsBeyondTheDeepestLevelAreRefusedEarly(sharedLevel: Int) throws {
        var child = QuestionnaireResponseItem(linkId: "level-13".asFHIRStringPrimitive())
        if sharedLevel == 11 {
            child = QuestionnaireResponseItem(item: [child], linkId: "level-12".asFHIRStringPrimitive())
        }
        var answer = QuestionnaireResponseItemAnswer(value: .string("shared"))
        answer.item = Array(repeating: child, count: 100_000)
        var item = QuestionnaireResponseItem(
            answer: Array(repeating: answer, count: 100_000),
            linkId: "level-\(sharedLevel)".asFHIRStringPrimitive()
        )
        for level in (2..<sharedLevel).reversed() {
            var enclosing = QuestionnaireResponseItemAnswer(value: .string("entry"))
            enclosing.item = [item]
            item = QuestionnaireResponseItem(answer: [enclosing], linkId: "level-\(level)".asFHIRStringPrimitive())
        }
        var top = QuestionnaireResponseItemAnswer(value: .string("entry"))
        top.item = [item]
        let responses = QuestionnaireResponses(questionnaire: Self.questionnaire([
            .init(id: "wide", title: "Wide", kind: .custom(PlainKind.self, config: .init()))
        ]))
        responses.responses["wide"] = .init(value: .custom(WrittenAnswers([top])))
        let error = #expect(throws: FHIRResponseConversionError.self) {
            _ = try Self.export(responses, status: .inProgress)
        }
        #expect(error?.errorDescription == "The answers of section 'entry' nest items deeper than 12 levels")
    }

    /// The subject, author, source and identifier a caller states may nest eight elements deep too, with or without an
    /// expression engine: a subject with seven nested extensions is written and read again whole, one with eight is refused
    /// before the response is encoded, and so is an identifier whose assigners nest without bound.
    @Test(arguments: [false, true])
    func callerElementsNestedTooDeeplyAreRefused(hasEngine: Bool) throws {
        var questionnaire = Self.questionnaire([.init(id: "flag", title: "Flag", kind: .boolean)])
        if hasEngine {
            questionnaire = try questionnaire.withExpressionEngine(clock: questionnaireResponseTestClock)
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["flag"] = .init(value: .bool(true))
        func export(subject: Reference? = nil, identifier: Identifier? = nil, status: QuestionnaireResponseStatus) throws
            -> ModelsR4.QuestionnaireResponse {
            try onThread {
                try ModelsR4.QuestionnaireResponse(
                    responses,
                    subject: subject,
                    status: status,
                    identifier: identifier,
                    repositoryID: nil,
                    renderedIn: questionnaireResponseTestLocale,
                    authored: questionnaireResponseTestAuthoredAt,
                    authoredTimeZone: questionnaireResponseTestTimeZone,
                    writerContext: nil
                )
            }
        }
        let written = try readAgain(export(subject: Reference(extension: [nestedExtension(7)], reference: "Patient/1"), status: .completed))
        #expect(written.subject == Reference(extension: [nestedExtension(7)], reference: "Patient/1"))
        _ = try export(identifier: nestedIdentifier(3), status: .completed)
        let subject = Reference(extension: [nestedExtension(8)], reference: "Patient/1")
        let reason = "The elements of the response outside its items nest more than 8 elements within each other"
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            let error = #expect(throws: FHIRResponseConversionError.self) {
                try export(subject: subject, status: status)
            }
            #expect(error?.errorDescription == reason)
            let chained = #expect(throws: FHIRResponseConversionError.self) {
                try export(identifier: nestedIdentifier(40), status: status)
            }
            #expect(chained?.errorDescription == reason)
        }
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
