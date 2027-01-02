//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable type_name

public import GroveQuestionnaire
public import ModelsR4


/// A question kind with FHIR support.
@available(iOS 18, macOS 15, watchOS 11, *)
public typealias QuestionKindDefinitionWithFHIRSupport = QuestionKindDefinitionWithFHIRDecodingSupport & QuestionKindDefinitionWithFHIREncodingSupport


/// A question kind that can decode questions of its kind from a FHIR R4 `Questionnaire`.
@available(iOS 18, macOS 15, watchOS 11, *)
public protocol QuestionKindDefinitionWithFHIRDecodingSupport: QuestionKindDefinition {
    /// Parses a FHIR QuestionnaireItem into this question kind's `Config`, if applicable.
    ///
    /// - returns: `nil` if `item` doesn't match this question kind; otherwise a parsed `Config`
    /// - throws: If `item` matches this question kind but there was some error when processing it.
    static func parse(_ item: ModelsR4.QuestionnaireItem) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> Config?
}


/// A question kind that can write its questions into a FHIR R4 `Questionnaire`,
/// and its `GroveQuestionnaire` responses into FHIR R4 `QuestionnaireResponseItemAnswer`s.
///
/// A question of a custom kind is written as an item of one of FHIR's own types, carrying extensions that identify
/// the kind, typically a `questionnaire-itemControl` code. A consumer that knows the kind recognizes the item by them,
/// as ``QuestionKindDefinitionWithFHIRDecodingSupport/parse(_:)`` does; any other consumer, which SDC lets ignore an
/// unknown control, renders a plain question of the item's type.
@available(iOS 18, macOS 15, watchOS 11, *)
public protocol QuestionKindDefinitionWithFHIREncodingSupport: QuestionKindDefinition {
    /// The FHIR item type a question of this kind is written as, in a FHIR `Questionnaire`.
    ///
    /// It must fit the answers ``toFHIR(_:for:)`` writes: a kind answering with a `valueQuantity` is a `quantity` item.
    ///
    /// The default implementation throws, so exporting a questionnaire that asks a question of a kind without an item type fails.
    static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> ModelsR4.QuestionnaireItemType

    /// The extensions a question of this kind adds to its FHIR `Questionnaire` item, after those every question carries.
    ///
    /// Typically the `questionnaire-itemControl` extension the kind is recognized by, and for a `quantity` item the
    /// `questionnaire-unitOption` naming its unit. The default implementation adds none.
    ///
    /// The export refuses a questionnaire in which an element of the extensions lies deeper than the 64 coding-path
    /// components FHIRModels reads by default (`JSONDecoder.fhirModelsDefaultMaxDepth`), counted from the questionnaire.
    static func fhirItemExtensions(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [ModelsR4.Extension]

    /// Converts a response collected for a question of this question kind to a FHIR `QuestionnaireResponseItemAnswer`.
    ///
    /// The items beneath an answer nest no deeper than ``GroveQuestionnaire/Questionnaire/maximumItemNesting`` levels in
    /// the response, and no element lies deeper than the 64 coding-path components FHIRModels reads by default
    /// (`JSONDecoder.fhirModelsDefaultMaxDepth`), counted from the response; the export refuses a response with deeper ones,
    /// in any status.
    static func toFHIR(
        _ response: QuestionnaireResponses.Response,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [ModelsR4.QuestionnaireResponseItemAnswer]
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionKindDefinitionWithFHIREncodingSupport {
    /// Throws: the kind writes its responses, but not its questions.
    public static func fhirItemType(for task: GroveQuestionnaire.Questionnaire.Task) throws -> ModelsR4.QuestionnaireItemType {
        throw ExportError("The custom question kind states no FHIR item type")
    }

    /// No extensions beyond those every question carries.
    public static func fhirItemExtensions(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [ModelsR4.Extension] {
        []
    }
}
