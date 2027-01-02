//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing


// MARK: Exporting Custom Tasks


/// A height question, written into FHIR as a plain `quantity` item that a custom item control marks as this kind.
private struct FeetAndInchesQuestionKind: QuestionKindDefinitionWithFHIRSupport {
    static let itemControlSystem = "https://example.org/fhir/CodeSystem/item-control"
    static let itemControlCode = "feet-and-inches"

    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }

    static func parse(_ item: QuestionnaireItem) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> EmptyQuestionKindConfig? {
        let codings = item.extensions(for: "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl")
            .flatMap { $0.value?.codeableConceptValue?.coding ?? [] }
        let isFeetAndInches = codings.contains {
            $0.system?.value?.url.absoluteString == itemControlSystem && $0.code?.value?.string == itemControlCode
        }
        return isFeetAndInches ? .init() : nil
    }

    static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> QuestionnaireItemType {
        .quantity
    }

    static func fhirItemExtensions(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [Extension] {
        [
            Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl",
                value: .codeableConcept(CodeableConcept(coding: [
                    Coding(code: itemControlCode.asFHIRStringPrimitive(), system: itemControlSystem.asFHIRURIPrimitive())
                ]))
            ),
            Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption",
                value: .coding(Coding(
                    code: "[in_i]".asFHIRStringPrimitive(),
                    display: "in".asFHIRStringPrimitive(),
                    system: "http://unitsofmeasure.org".asFHIRURIPrimitive()
                ))
            )
        ]
    }

    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [QuestionnaireResponseItemAnswer] {
        if case .string(let text) = response.value {
            // A height entered as text is written as text, which a quantity item does not accept.
            return [.init(value: .string(text.asFHIRStringPrimitive()))]
        }
        guard case .number(let inches) = response.value else {
            return []
        }
        return [
            .init(value: .quantity(Quantity(
                code: "[in_i]".asFHIRStringPrimitive(),
                system: "http://unitsofmeasure.org".asFHIRURIPrimitive(),
                unit: "in".asFHIRStringPrimitive(),
                value: FHIRPrimitive(FHIRDecimal(Decimal(inches)))
            )))
        ]
    }
}

/// A kind that writes its responses into FHIR, but not its questions.
private struct AnswerOnlyQuestionKind: QuestionKindDefinitionWithFHIREncodingSupport {
    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }

    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [QuestionnaireResponseItemAnswer] {
        []
    }
}

/// A kind that says nothing about FHIR; its answers are custom values that write themselves.
private struct SelfEncodedQuestionKind: QuestionKindDefinition {
    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }
}

/// A weight below a bound, which writes itself as a FHIR quantity with a comparator.
private struct BoundedWeight: QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport {
    var kilograms: Int?

    var isEmpty: Bool {
        kilograms == nil
    }

    init() {}

    init(kilograms: Int) {
        self.kilograms = kilograms
    }

    func toFHIR(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [QuestionnaireResponseItemAnswer] {
        [
            .init(value: .quantity(Quantity(
                code: "kg".asFHIRStringPrimitive(),
                comparator: FHIRPrimitive(QuantityComparator.lessThan),
                system: "http://unitsofmeasure.org".asFHIRURIPrimitive(),
                unit: "kg".asFHIRStringPrimitive(),
                value: FHIRPrimitive(FHIRDecimal(Decimal(kilograms ?? 0)))
            )))
        ]
    }
}

/// Two files, written as two FHIR attachment answers.
private struct TwoFiles: QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport {
    var isEmpty = true

    init() {}

    init(isEmpty: Bool) {
        self.isEmpty = isEmpty
    }

    func toFHIR(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [QuestionnaireResponseItemAnswer] {
        ["a.pdf", "b.pdf"].map { name in
            .init(value: .attachment(Attachment(title: name.asFHIRStringPrimitive())))
        }
    }
}

/// A kind whose answer writer, once armed, changes an answer of `target` while the response is built.
private struct EditingAnswerQuestionKind: QuestionKindDefinitionWithFHIREncodingSupport {
    nonisolated(unsafe) static weak var target: QuestionnaireResponses?
    /// Whether the answer writer changes the answer of `note` the next time it runs.
    nonisolated(unsafe) static var isArmed = false
    /// Whether writing the question's item changes the answer of `note` the next time it runs.
    nonisolated(unsafe) static var isArmedInItem = false

    static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> QuestionnaireItemType {
        .string
    }

    static func fhirItemExtensions(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [Extension] {
        if isArmedInItem {
            isArmedInItem = false
            target?.responses["note"] = .init(value: .string("Changed"))
        }
        return []
    }

    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EmptyQuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }

    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [QuestionnaireResponseItemAnswer] {
        if isArmed {
            isArmed = false
            target?.responses["note"] = .init(value: .string("Changed"))
        }
        return [.init(value: .string("entry"))]
    }
}

private func questionnaire<Kind: QuestionKindDefinition>(
    asking kind: Kind.Type,
    initialValue: QuestionnaireResponses.Response.Value? = nil
) -> GroveQuestionnaire.Questionnaire where Kind.Config == EmptyQuestionKindConfig {
    GroveQuestionnaire.Questionnaire(
        url: URL(string: "https://example.org/fhir/Questionnaire/height")!,
        version: "1.0.0",
        language: "en-US",
        title: "Height"
    ) {
        GroveQuestionnaire.Questionnaire.Section(
            id: "entry",
            tasks: [.init(id: "height", title: "Height", kind: .custom(kind, config: .init()), initialValue: initialValue)]
        )
    }
}

private func item(_ linkId: String, in items: [QuestionnaireItem]) -> QuestionnaireItem? {
    for candidate in items {
        if candidate.linkId.value?.string == linkId {
            return candidate
        }
        if let nested = item(linkId, in: candidate.item ?? []) {
            return nested
        }
    }
    return nil
}

private func task(_ id: String, in questionnaire: GroveQuestionnaire.Questionnaire) -> GroveQuestionnaire.Questionnaire.Task? {
    questionnaire.sections.flatMap(\.tasks).first { $0.id == id }
}


@Suite
struct FHIRConversionCustomTasksTests {
    /// The quantity the height kind writes for `value` inches.
    private static func inches(_ value: Decimal) -> Quantity {
        Quantity(
            code: "[in_i]".asFHIRStringPrimitive(),
            system: "http://unitsofmeasure.org".asFHIRURIPrimitive(),
            unit: "in".asFHIRStringPrimitive(),
            value: FHIRPrimitive(FHIRDecimal(value))
        )
    }

    /// An answer value as the tests compare it: its type and what it states.
    private static func described(_ value: QuestionnaireResponseItemAnswer.ValueX?) -> String {
        switch value {
        case .quantity(let quantity):
            let unit = "\(quantity.system?.value?.url.absoluteString ?? "")|\(quantity.code?.value?.string ?? "")"
            let comparator = quantity.comparator?.value?.rawValue ?? "exactly"
            return "quantity \(comparator) \(quantity.value?.value?.decimal.description ?? "") \(unit) \(quantity.unit?.value?.string ?? "")"
        case .date(let date):
            return "date \(date.value?.description ?? "")"
        case .string(let text):
            return "string \(text.value?.string ?? "")"
        case .coding(let coding):
            return "coding \(coding.system?.value?.url.absoluteString ?? "")|\(coding.code?.value?.string ?? "")"
        case .boolean(let flag):
            return "boolean \(flag.value?.bool.description ?? "")"
        default:
            return "other \(String(describing: value))"
        }
    }

    @Test
    func simpleCustomTask() throws {
        struct Config: QuestionKindConfig {
            let options: [String]
        }
        struct RankChoicesTask: QuestionKindDefinition, QuestionKindDefinitionWithFHIRSupport {
            static func validate(
                response: QuestionnaireResponses.Response,
                for config: Config
            ) -> QuestionnaireResponses.ResponseValidationResult {
                .ok
            }
            
            static func parse(_ item: QuestionnaireItem) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> Config? {
                guard let itemControlExt = item.extensions(for: "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl").first,
                      let itemControlCoding = itemControlExt.value?.codeableConceptValue?.coding?.first,
                      itemControlCoding.system == "https://grovealliance.org/fhir/questionnaire/CodeSystem/test-custom-item-control",
                      itemControlCoding.code == "rank-options" else {
                    return nil
                }
                let options = (item.answerOption ?? []).compactMap { option in
                    switch option.value {
                    case .coding(let coding):
                        coding.display?.value?.string
                    default:
                        nil
                    }
                }
                return .init(options: options)
            }
            
            static func toFHIR(
                _ response: QuestionnaireResponses.Response,
                for task: GroveQuestionnaire.Questionnaire.Task
            ) throws -> [QuestionnaireResponseItemAnswer] {
                throw NSError(domain: "edu.stanford.Questionnaire", code: 0)
            }
        }
        let input = Data(
            """
            {
              "title": "Test",
              "resourceType": "Questionnaire",
              "id": "org.grovealliance.Grove.Questionnaire.test",
              "url": "https://example.org/fhir/Questionnaire/test-custom-task",
              "version": "1.0.0",
              "language": "en-US",
              "status": "draft",
              "meta": {
                "profile": [
                  "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire"
                ],
                "tag": [
                  {
                    "system": "urn:ietf:bcp:47",
                    "code": "en-US",
                    "display": "English"
                  }
                ]
              },
              "useContext": [
                {
                  "code": {
                    "system": "http://hl7.org/fhir/ValueSet/usage-context-type",
                    "code": "focus",
                    "display": "Clinical Focus"
                  },
                  "valueCodeableConcept": {
                    "coding": [
                      {
                        "system": "urn:oid:2.16.578.1.12.4.1.1.8655",
                        "display": "Test"
                      }
                    ]
                  }
                }
              ],
              "contact": [
                {}
              ],
              "subjectType": [
                "Patient"
              ],
              "item": [
                {
                  "linkId": "t0",
                  "type": "boolean",
                  "text": "Question 1",
                  "answerOption": [
                    {
                      "valueCoding": {
                        "id": "1eb9d6b5-dd4c-4293-e71e-cecba2d6bf38",
                        "code": "strawberry",
                        "system": "urn:uuid:a360d428-8b3a-416d-c0a2-31350e7a9fd3",
                        "display": "Strawberry"
                      }
                    },
                    {
                      "valueCoding": {
                        "id": "938d681e-d783-4115-9fa8-7b076cd45a84",
                        "code": "mango",
                        "system": "urn:uuid:a360d428-8b3a-416d-c0a2-31350e7a9fd3",
                        "display": "Mango"
                      }
                    },
                    {
                      "valueCoding": {
                        "id": "32438435-394e-4126-8af1-b9063d185443",
                        "code": "chocolate",
                        "system": "urn:uuid:a360d428-8b3a-416d-c0a2-31350e7a9fd3",
                        "display": "Chocolate"
                      }
                    }
                  ],
                  "extension": [
                    {
                      "url": "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl",
                      "valueCodeableConcept": {
                        "coding": [
                          {
                            "system": "https://grovealliance.org/fhir/questionnaire/CodeSystem/test-custom-item-control",
                            "code": "rank-options"
                          }
                        ]
                      }
                    }
                  ]
                }
              ]
            }
            """.utf8
        )
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: input),
            clock: questionnaireResponseTestClock,
            using: .init(
                extraQuestionKinds: [RankChoicesTask.self]
            )
        )
        #expect(questionnaire.sections.count == 1)
        #expect(questionnaire.sections[0].tasks.count == 1)
        let task = try #require(questionnaire.sections.first?.tasks.first)
        #expect(task == .init(
            id: "t0",
            title: "Question 1",
            kind: .custom(RankChoicesTask.self, config: .init(options: ["Strawberry", "Mango", "Chocolate"])),
            isOptional: true // no `required` in the fixture; FHIR defaults it to false
        ))
        #expect(task.id == "t0")
        #expect(task.title == "Question 1")
        switch task.kind.variant {
        case let .custom(questionKind, config):
            #expect(ObjectIdentifier(questionKind) == ObjectIdentifier(RankChoicesTask.self))
            let config = try #require(config as? Config)
            #expect(config == Config(options: ["Strawberry", "Mango", "Chocolate"]))
        default:
            Issue.record()
        }
        #expect(task.kind == .custom(RankChoicesTask.self, config: .init(options: ["Strawberry", "Mango", "Chocolate"])))
        #expect(task.kind.variant == .custom(
            questionKind: RankChoicesTask.self,
            config: RankChoicesTask.Config(options: ["Strawberry", "Mango", "Chocolate"])
        ))
    }


    @Test
    func customTaskExportsAsItemOfItsType() throws {
        let exported = try ModelsR4.Questionnaire(questionnaire(asking: FeetAndInchesQuestionKind.self))
        let heightItem = try #require(item("height", in: exported.item ?? []))
        #expect(heightItem.type.value == .quantity)
        #expect(heightItem.text?.value?.string == "Height")
        let itemControl = heightItem.extensions(for: "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl").first
        #expect(itemControl?.value?.codeableConceptValue?.coding?.first?.code?.value?.string == "feet-and-inches")
        // FHIR defaults `required` to false, so the export must state it for a mandatory question
        #expect(heightItem.required?.value?.bool == true)
    }

    @Test
    func exportedCustomTaskImportsAsItsKind() throws {
        let exported = try ModelsR4.Questionnaire(questionnaire(asking: FeetAndInchesQuestionKind.self))
        let reimported = try GroveQuestionnaire.Questionnaire(
            exported,
            clock: questionnaireResponseTestClock,
            using: .init(extraQuestionKinds: [FeetAndInchesQuestionKind.self])
        )
        let heightTask = try #require(task("height", in: reimported))
        #expect(heightTask.kind == .custom(FeetAndInchesQuestionKind.self, config: .init()))
    }

    /// A consumer that doesn't know the kind asks a plain quantity question instead, in the unit the item states.
    @Test
    func exportedCustomTaskImportsAsPlainQuestionWithoutItsKind() throws {
        let exported = try ModelsR4.Questionnaire(questionnaire(asking: FeetAndInchesQuestionKind.self))
        let reimported = try GroveQuestionnaire.Questionnaire(exported, clock: questionnaireResponseTestClock)
        let heightTask = try #require(task("height", in: reimported))
        guard case .numeric(let config) = heightTask.kind.variant else {
            Issue.record("Expected a numeric task, got \(heightTask.kind.variant)")
            return
        }
        #expect(config.valueKind == .quantity)
        #expect(config.unitCode == "[in_i]")
    }

    @Test
    func customTaskResponseBuildsPair() throws {
        let responses = QuestionnaireResponses(questionnaire: questionnaire(asking: FeetAndInchesQuestionKind.self))
        responses.responses["height"] = .init(value: .number(73))
        let pair = try ResourceBuilder().pair(
            from: responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let heightItem = try #require(item("height", in: pair.questionnaire.item ?? []))
        #expect(heightItem.type.value == .quantity)
        let answer = try #require(pair.response.item?.flatMap { [$0] + ($0.item ?? []) }.first { $0.linkId.value?.string == "height" }?.answer?.first)
        guard case .quantity(let quantity) = answer.value else {
            Issue.record("Expected a quantity answer, got \(String(describing: answer.value))")
            return
        }
        #expect(quantity.code?.value?.string == "[in_i]")
        #expect(quantity.value?.value?.decimal == 73)
    }

    /// An unanswered custom question has no response item, as an unanswered built-in question has none.
    @Test
    func unansweredCustomTaskHasNoResponseItem() throws {
        let responses = QuestionnaireResponses(questionnaire: questionnaire(asking: FeetAndInchesQuestionKind.self))
        let response = try ResourceBuilder().response(
            from: responses,
            status: .inProgress,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let items = (response.item ?? []).flatMap { [$0] + ($0.item ?? []) }
        #expect(!items.contains { $0.linkId.value?.string == "height" })
    }

    /// Grove can't tell how a custom question's initial value fits the item type the kind states.
    @Test(arguments: [QuestionnaireResponses.Response.Value.number(73), .string("")])
    func customTaskWithInitialValueFailsToExport(_ initialValue: QuestionnaireResponses.Response.Value) {
        #expect(throws: ExportError.self) {
            try ModelsR4.Questionnaire(questionnaire(asking: FeetAndInchesQuestionKind.self, initialValue: initialValue))
        }
    }

    /// A condition that compares the answer of a kind with its own FHIR encoding is decided by the kind's Swift comparison,
    /// which the exported answer need not agree with, so a completed response with such an answer is refused, also when a
    /// section's condition compares it; an unanswered question, which both read as absent, a response in progress, and a
    /// comparison that simplification leaves out of the condition are exported.
    @Test(arguments: ["task", "section", "discarded"])
    func aComparedAnswerOfAnEncodedKindRefusesTheCompletedResponse(owner: String) throws {
        typealias Condition = GroveQuestionnaire.Questionnaire.Condition
        let comparison = Condition.responseValueComparison(
            taskId: "height", operator: .equal, value: .quantity(value: 73, system: URL(string: "http://unitsofmeasure.org"), code: "[in_i]")
        )
        let tall: Condition = switch owner {
        case "task": comparison
        case "discarded": .any([true, comparison])
        default: .none
        }
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/height")!,
            version: "1.0.0",
            language: "en-US",
            title: "Height"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "height", title: "Height", kind: .custom(FeetAndInchesQuestionKind.self, config: .init())),
                .init(id: "tall", title: "Tall", kind: .boolean, enabledCondition: tall)
            ])
            GroveQuestionnaire.Questionnaire.Section(id: "more", enabledCondition: owner == "section" ? comparison : .none, tasks: [
                .init(id: "weight", title: "Weight", kind: .boolean)
            ])
        }
        func export(_ responses: QuestionnaireResponses, status: QuestionnaireResponseStatus = .completed) throws {
            _ = try ModelsR4.QuestionnaireResponse(
                responses,
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        try export(responses)
        responses.responses["height"] = .init(value: .number(73))
        if owner == "discarded" {
            try export(responses)
            try export(responses, status: .amended)
        } else {
            for status in [QuestionnaireResponseStatus.completed, .amended] {
                let error = #expect(throws: FHIRResponseConversionError.self) {
                    try export(responses, status: status)
                }
                #expect(error?.errorDescription?.hasPrefix(
                    "The condition of '\(owner == "task" ? "tall" : "more")' compares the answer of 'height'"
                ) == true)
            }
        }
        try export(responses, status: .inProgress)
    }

    /// A comparison names a question by its exact characters, as the form reads it: one with another normalization of an
    /// encoded kind's id is refused by the questionnaire's check. One with the exact id compares the stored answer, also
    /// when the responses hold it under another normalization, and the completed response is refused.
    @Test(arguments: [("e\u{301}", "\u{e9}"), ("\u{e9}", "e\u{301}")])
    func aComparisonInAnotherNormalizationComparesNoEncodedAnswer(reference: String, storageKey: String) throws {
        typealias Condition = GroveQuestionnaire.Questionnaire.Condition
        let comparison = Condition.responseValueComparison(
            taskId: reference, operator: .equal, value: .quantity(value: 73, system: URL(string: "http://unitsofmeasure.org"), code: "[in_i]")
        )
        let validated = {
            try GroveQuestionnaire.Questionnaire.validated(
                metadata: .init(
                    id: "https://example.org/fhir/Questionnaire/exact",
                    url: URL(string: "https://example.org/fhir/Questionnaire/exact"),
                    version: "1.0.0",
                    language: "en-US",
                    title: "Exact",
                    explainer: ""
                ),
                sections: [
                    .init(id: "entry", tasks: [
                        .init(id: "\u{e9}", title: "Height", kind: .custom(FeetAndInchesQuestionKind.self, config: .init())),
                        .init(id: "seen", title: "Seen", kind: .boolean),
                        .init(id: "tall", title: "Tall", kind: .boolean, isOptional: true, enabledCondition: .any([.hasResponse(taskId: "seen"), comparison]))
                    ])
                ]
            )
        }
        guard reference.utf8.elementsEqual("\u{e9}".utf8) else {
            let error = #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.self) { _ = try validated() }
            guard case let .differentlyWrittenReference(written, owner)? = error else {
                Issue.record("The reference is refused as written otherwise")
                return
            }
            #expect(written.utf8.elementsEqual(reference.utf8) && owner == "tall")
            return
        }
        let questionnaire = try validated()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses[storageKey] = .init(value: .number(73))
        responses.responses["seen"] = .init(value: .bool(true))
        #expect(responses.firstUndecidedItem() == nil)
        let export = {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: .completed,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        let error = #expect(throws: FHIRResponseConversionError.self) { try export() }
        #expect(error?.localizedDescription.contains("compares the answer of '\u{e9}'") == true)
    }

    /// Answers that an answer writer, or the writing of a question's item, changes while the response is built are not the
    /// answers the completed check reads, so a completed or amended response is refused, also when the FHIRPath engine
    /// settles the answers in a copy; one in progress is exported, and so is one whose answers stay as they are.
    @Test(.serialized, arguments: [("answer", false), ("answer", true), ("item", false), ("item", true)])
    func answersChangedWhileTheResponseIsBuiltRefuseTheCompletedResponse(place: String, hasEngine: Bool) throws {
        var questionnaire = GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/editing")!,
            version: "1.0.0",
            language: "en-US",
            title: "Editing"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "custom", title: "Custom", kind: .custom(EditingAnswerQuestionKind.self, config: .init())),
                .init(id: "note", title: "Note", kind: .freeText(.init()))
            ])
        }
        if hasEngine {
            questionnaire = try questionnaire.withExpressionEngine(clock: questionnaireResponseTestClock)
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["custom"] = .init(value: .string("entry"))
        responses.responses["note"] = .init(value: .string("Before"))
        EditingAnswerQuestionKind.target = responses
        defer {
            EditingAnswerQuestionKind.isArmed = false
            EditingAnswerQuestionKind.isArmedInItem = false
        }
        func export(status: QuestionnaireResponseStatus, armed: Bool = true) throws -> ModelsR4.QuestionnaireResponse {
            EditingAnswerQuestionKind.isArmed = armed && place == "answer"
            EditingAnswerQuestionKind.isArmedInItem = armed && place == "item"
            return try ModelsR4.QuestionnaireResponse(
                responses,
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        // Unchanged answers are exported.
        let unchanged = try export(status: .completed, armed: false)
        #expect(unchanged.item?.last?.answer?.map(\.value) == [.string("Before")])
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            responses.responses["note"] = .init(value: .string("Before"))
            let error = #expect(throws: FHIRResponseConversionError.self) {
                try export(status: status)
            }
            #expect(error?.errorDescription == "The answers changed while the response was built, so the response cannot be \(status.rawValue).")
            #expect(responses.responses["note"].value == .string("Changed"))
        }
        responses.responses["note"] = .init(value: .string("Before"))
        _ = try export(status: .inProgress)
    }

    /// A custom answer value that writes itself is written with its own encoding also for a kind that says nothing about
    /// FHIR, so a condition comparing it refuses the completed and the amended response, and one in progress is exported.
    @Test
    func aComparisonOfASelfEncodedAnswerRefusesTheCompletedResponse() throws {
        typealias Condition = GroveQuestionnaire.Questionnaire.Condition
        let comparison = Condition.responseValueComparison(
            taskId: "weight", operator: .equal, value: .quantity(value: 5, system: URL(string: "http://unitsofmeasure.org"), code: "kg")
        )
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/self-encoded")!,
            version: "1.0.0",
            language: "en-US",
            title: "Self-encoded"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "weight", title: "Weight", kind: .custom(SelfEncodedQuestionKind.self, config: .init())),
                .init(id: "light", title: "Light", kind: .boolean, isOptional: true, enabledCondition: comparison)
            ])
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["weight"] = .init(value: .custom(BoundedWeight(kilograms: 5)))
        func export(status: QuestionnaireResponseStatus) throws -> ModelsR4.QuestionnaireResponse {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            let error = #expect(throws: FHIRResponseConversionError.self) {
                _ = try export(status: status)
            }
            #expect(error?.errorDescription?.hasPrefix("The condition of 'light' compares the answer of 'weight'") == true)
        }
        let exported = try export(status: .inProgress)
        guard case .quantity(let quantity)? = exported.item?.first?.answer?.first?.value else {
            Issue.record("The answer is written as the value writes it")
            return
        }
        #expect(quantity.comparator?.value == .lessThan)
    }

    /// An answer that writes itself decides how many answers the nested items occur beneath, which the form does not read,
    /// so a completed or amended response with one is refused, and one in progress is exported.
    @Test
    func anAnswerThatWritesItselfWithNestedItemsRefusesTheCompletedResponse() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/nested-encoded")!,
            version: "1.0.0",
            language: "en-US",
            title: "Nested encoded"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "files", title: "Files", kind: .custom(SelfEncodedQuestionKind.self, config: .init())),
                .init(id: "caption", title: "Caption", kind: .freeText(.init()), isOptional: true, parentTaskId: "files"),
                .init(id: "uncaptioned", title: "Uncaptioned", kind: .boolean, isOptional: true, enabledCondition: .not(.hasResponse(taskId: "caption")))
            ])
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["files"] = .init(value: .custom(TwoFiles(isEmpty: false)))
        func export(status: QuestionnaireResponseStatus) throws -> ModelsR4.QuestionnaireResponse {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            let error = #expect(throws: FHIRResponseConversionError.self) {
                _ = try export(status: status)
            }
            #expect(error?.errorDescription?.hasPrefix("The answer of 'files' is written with its own FHIR encoding") == true)
        }
        #expect(try export(status: .inProgress).item?.first?.answer?.count == 2)
    }

    /// The completed export evaluates the response as written: an answer whose kind writes no FHIR answer for it, or one
    /// with a value its item does not accept, leaves the section gated on its absence enabled in the written response, where
    /// an expression nobody evaluates leaves an item undecided, so a completed or amended response is refused although the
    /// form counts the answer; one in progress is exported as the kind writes it.
    @Test(arguments: [false, true])
    func anAnswerWrittenWithoutAValueRefusesTheCompletedResponse(writesText: Bool) throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/unwritten")!,
            version: "1.0.0",
            language: "en-US",
            title: "Unwritten"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "height", title: "Height", kind: .custom(FeetAndInchesQuestionKind.self, config: .init()))
            ])
            GroveQuestionnaire.Questionnaire.Section(id: "unmeasured", enabledCondition: .not(.hasResponse(taskId: "height")), tasks: [
                .init(id: "note", title: "Note", kind: .boolean, isOptional: true, enabledCondition: .expression("true"))
            ])
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["height"] = .init(value: writesText ? .string("70") : .quantity(70, unitCode: "[in_i]"))
        // The form counts the answer: the section reading its absence is disabled, and no item is undecided.
        let height = try #require(questionnaire.sections.first?.tasks.first)
        let note = try #require(questionnaire.sections.last?.tasks.first)
        #expect(responses.shouldEnable(task: height))
        #expect(!responses.shouldEnable(task: note))
        #expect(responses.firstUndecidedItem() == nil)
        func export(status: QuestionnaireResponseStatus) throws -> ModelsR4.QuestionnaireResponse {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            let error = #expect(throws: FHIRResponseConversionError.self) {
                _ = try export(status: status)
            }
            #expect(error?.errorDescription == "Whether item 'note' is enabled cannot be decided, so the response cannot be \(status.rawValue).")
        }
        let inProgress = try export(status: .inProgress)
        #expect(inProgress.item?.map(\.linkId.value?.string) == ["height"])
        let written = try #require(inProgress.item?.first)
        if writesText {
            #expect(written.answer?.map(\.value) == [.string("70")])
        } else {
            #expect(written.answer?.isEmpty != false)
        }
        // Written with a value the item accepts, the section is disabled in the written response as well.
        responses.responses["height"] = .init(value: .number(70))
        let exported = try export(status: .completed)
        #expect(exported.item?.map(\.linkId.value?.string) == ["height"])
        #expect(exported.item?.first?.answer?.map(\.value) == [.quantity(Self.inches(70))])
    }

    /// Each answer is evaluated where it is written: an answer written with a value in one place does not stand in for one
    /// written without a value in another, in either order. Beneath each answer, `note` is enabled while the height is
    /// absent and a month is compared with a day of it, which has no outcome: the form counts both heights and disables it
    /// in both places, the written response leaves it undecided where the height has no value, and the completed response
    /// is refused.
    @Test(arguments: [false, true])
    func anAnswerWrittenWithoutAValueInOnePlaceRefusesTheCompletedResponse(isReversed: Bool) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        typealias Condition = GroveQuestionnaire.Questionnaire.Condition
        let day15 = try #require(Condition.Temporal(type: .date, components: DateComponents(year: 2026, month: 8, day: 15)))
        let monthBeforeDay = Condition.responseValueComparison(taskId: "day", operator: .lessThan, value: .temporal(day15))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/unwritten-places")!,
            version: "1.0.0",
            language: "en-US",
            title: "Unwritten places"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "sizes", title: "Sizes", kind: .choice(.init(
                    options: ["a", "b"].map { code in
                        Task.Kind.ChoiceConfig.Option(id: code, title: .init(code), fhirCoding: .init(system: URL(string: "urn:sizes"), code: code))
                    },
                    allowsMultipleSelection: true,
                    followUpTasks: [
                        .init(id: "height", title: "Height", kind: .custom(FeetAndInchesQuestionKind.self, config: .init())),
                        .init(id: "day", title: "Day", kind: .dateTime(.init(style: .dateOnly))),
                        .init(
                            id: "note",
                            title: "Note",
                            kind: .boolean,
                            isOptional: true,
                            enabledCondition: .all([.not(.hasResponse(taskId: "height")), monthBeforeDay])
                        )
                    ]
                )))
            ])
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["sizes"] = .init(value: .choice(.init(selectedOptions: ["a", "b"])))
        let heights: [QuestionnaireResponses.Response.Value] = [.number(70), .quantity(70, unitCode: "[in_i]")]
        let written = isReversed ? "b" : "a"
        let unwritten = isReversed ? "a" : "b"
        func view(_ option: String) -> QuestionnaireResponses {
            responses.view(appending: .init().appending(taskId: "sizes").appending(choiceOption: option))
        }
        for (option, height) in zip([written, unwritten], heights) {
            view(option).responses["height"] = .init(value: height)
            view(option).responses["day"] = .init(value: .date(DateComponents(year: 2026, month: 8)))
        }
        // The form counts both answers: in each place, the height is enabled and `note` is disabled.
        let sizes = try #require(questionnaire.sections.first?.tasks.first)
        let followUps = questionnaire.followUpTasks(of: sizes)
        let height = try #require(followUps.first)
        let note = try #require(followUps.last)
        for option in ["a", "b"] {
            #expect(view(option).shouldEnable(task: height))
            #expect(!view(option).shouldEnable(task: note))
        }
        #expect(responses.firstUndecidedItem() == nil)
        func export(status: QuestionnaireResponseStatus) throws -> ModelsR4.QuestionnaireResponse {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            let error = #expect(throws: FHIRResponseConversionError.self) {
                _ = try export(status: status)
            }
            #expect(error?.errorDescription == "Whether item 'note' is enabled cannot be decided, so the response cannot be \(status.rawValue).")
        }
        /// Each written answer of `sizes`, in order, as its coding's system and code, with each item beneath it and the
        /// values of that item's answers.
        func writtenAnswers(_ response: ModelsR4.QuestionnaireResponse) throws -> [String] {
            #expect(response.item?.map(\.linkId.value?.string) == ["sizes"])
            let sizes = try #require(response.item?.first)
            return (sizes.answer ?? []).map { answer in
                let coding = if case .coding(let coding)? = answer.value {
                    "\(coding.system?.value?.url.absoluteString ?? "none")|\(coding.code?.value?.string ?? "none")"
                } else {
                    "not a coding"
                }
                let items = (answer.item ?? []).map { item in
                    "\(item.linkId.value?.string ?? "none"): \((item.answer ?? []).map { Self.described($0.value) }.joined(separator: ", "))"
                }
                return "\(coding) \(items.joined(separator: "; "))"
            }
        }
        let month = "day: date 2026-08"
        let inches = "height: quantity exactly 70 http://unitsofmeasure.org|[in_i] in"
        let writtenHeights = [written: inches, unwritten: "height: "]
        #expect(try writtenAnswers(export(status: .inProgress)) == ["a", "b"].map { "urn:sizes|\($0) \(writtenHeights[$0] ?? ""); \(month)" })
        // Written with a value in both places, the response is exported with one quantity of 70 inches beneath each answer.
        view(unwritten).responses["height"] = .init(value: .number(70))
        #expect(try writtenAnswers(export(status: .completed)) == ["a", "b"].map { "urn:sizes|\($0) \(inches); \(month)" })
    }

    /// A questionnaire with a custom kind that states no FHIR item type cannot be written as FHIR, so whether its items are
    /// enabled cannot be decided for a completed or amended response, which is refused, naming the task; one in progress is
    /// exported.
    @Test
    func aKindWithoutAnItemTypeRefusesTheCompletedResponse() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: URL(string: "https://example.org/fhir/Questionnaire/answer-only")!,
            version: "1.0.0",
            language: "en-US",
            title: "Answer only"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "seen", title: "Seen", kind: .boolean),
                .init(id: "answer-only", title: "Answer only", kind: .custom(AnswerOnlyQuestionKind.self, config: .init()), isOptional: true)
            ])
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["seen"] = .init(value: .bool(true))
        func export(status: QuestionnaireResponseStatus) throws -> ModelsR4.QuestionnaireResponse {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        for status in [QuestionnaireResponseStatus.completed, .amended] {
            let error = #expect(throws: FHIRResponseConversionError.self) {
                _ = try export(status: status)
            }
            #expect(error?.errorDescription == "The questionnaire cannot be written as FHIR (Item 'answer-only' cannot be written: The custom "
                + "question kind states no FHIR item type), so whether its items are enabled cannot be decided and the response cannot be "
                + "\(status.rawValue).")
        }
        #expect(try export(status: .inProgress).item?.map(\.linkId.value?.string) == ["seen"])
    }

    /// A view of follow-up answers is written as the whole response it belongs to, which the completed check reads: the
    /// answered gate keeps the section with an expression nobody can evaluate disabled in the written response as well.
    @Test
    func aViewOfFollowUpAnswersIsWrittenAsTheWholeResponse() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/view",
                url: URL(string: "https://example.org/fhir/Questionnaire/view"),
                version: "1.0.0",
                language: "en-US",
                title: "View",
                explainer: ""
            ),
            sections: [
                .init(id: "entry", tasks: [
                    .init(id: "gate", title: "Gate", kind: .boolean),
                    .init(id: "rounds", title: "Rounds", kind: .choice(.init(
                        options: [.init(id: "a", title: "A", fhirCoding: .init(system: URL(string: "urn:rounds"), code: "a"))],
                        allowsMultipleSelection: false,
                        followUpTasks: [.init(id: "detail", title: "Detail", kind: .freeText(.init()))]
                    )))
                ]),
                .init(id: "later", enabledCondition: .not(.hasResponse(taskId: "gate")), tasks: [
                    .init(id: "computed", title: "Computed", kind: .boolean, isOptional: true, enabledCondition: .expression("true"))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["gate"] = .init(value: .bool(true))
        responses.responses["rounds"] = .init(value: .choice(.init(selectedOptions: ["a"])))
        let view = responses.view(appending: .init().appending(taskId: "rounds").appending(choiceOption: "a"))
        view.responses["detail"] = .init(value: .string("Detail"))
        let exported = try ModelsR4.QuestionnaireResponse(
            view,
            status: .completed,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let items = exported.item ?? []
        #expect(items.map(\.linkId.value?.string) == ["gate", "rounds"])
        #expect(items.first?.answer?.map(\.value) == [.boolean(true)])
        let rounds = try #require(items.last?.answer)
        #expect(rounds.count == 1)
        guard case .coding(let coding)? = rounds.first?.value else {
            Issue.record("The choice is written as its coding")
            return
        }
        #expect(coding.system?.value?.url.absoluteString == "urn:rounds" && coding.code?.value?.string == "a")
        let detail = try #require(rounds.first?.item)
        #expect(detail.map(\.linkId.value?.string) == ["detail"])
        #expect(detail.first?.answer?.map(\.value) == [.string("Detail")])
        // The whole response holds these items alone: the disabled question is written nowhere.
        var linkIds: [String] = []
        var pending = items
        while let item = pending.popLast() {
            linkIds.append(item.linkId.value?.string ?? "")
            pending += item.item ?? []
            pending += (item.answer ?? []).flatMap { $0.item ?? [] }
        }
        #expect(linkIds.sorted() == ["detail", "gate", "rounds"])
    }

    /// A kind that doesn't say how its questions are written into FHIR still can't be exported, as before.
    @Test
    func customTaskWithoutItemTypeFailsToExport() {
        #expect(throws: ExportError.self) {
            try ModelsR4.Questionnaire(questionnaire(asking: AnswerOnlyQuestionKind.self))
        }
    }
}
