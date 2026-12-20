//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import ModelsR4


/// The measurement fields that Observation-based extraction would emit for synthetic answers.
///
/// This value carries no resource identity, profile, participant, status, or timestamps.
public struct QuestionnaireObservationPreview: Equatable, Sendable {
    /// A scalar value emitted by the questionnaire extractor.
    public enum Value: Equatable, Sendable {
        case quantity(Quantity)
        case boolean(Bool)
        case codeableConcept(Concept)
    }

    /// Displayable terminology fields, without FHIR element metadata.
    public struct Coding: Encodable, Equatable, Sendable {
        public let system: String?
        public let version: String?
        public let code: String?
        public let display: String?

        fileprivate init(_ coding: ModelsR4.Coding) {
            system = coding.system?.value?.url.absoluteString
            version = coding.version?.value?.string
            code = coding.code?.value?.string
            display = coding.display?.value?.string
        }
    }

    /// The codings and text of an Observation concept.
    public struct Concept: Encodable, Equatable, Sendable {
        public let coding: [Coding]
        public let text: String?

        fileprivate init(_ concept: CodeableConcept) {
            coding = (concept.coding ?? []).map(Coding.init)
            text = concept.text?.value?.string
        }
    }

    /// A numeric reading and its unit.
    public struct Quantity: Encodable, Equatable, Sendable {
        public let value: Decimal
        public let comparator: QuantityComparator?
        public let unit: String?
        public let system: String?
        public let code: String?

        fileprivate init(_ quantity: ModelsR4.Quantity, linkID: String) throws {
            guard let magnitude = quantity.value?.value?.decimal, !magnitude.isNaN else {
                throw ObservationExtractionError.answerMissing(linkID: linkID)
            }
            value = magnitude
            comparator = quantity.comparator?.value
            unit = quantity.unit?.value?.string
            system = quantity.system?.value?.url.absoluteString
            code = quantity.code?.value?.string
        }
    }

    /// One coded quantity in a panel.
    public struct Component: Equatable, Sendable {
        public let code: Concept
        public let value: Quantity
    }

    /// A response layout that the preview cannot project without losing answers.
    public enum LayoutError: Error, Equatable, Sendable {
        case repeatedResponseItem(linkID: String)
        case answerNestedResponseItems(linkID: String)
    }

    public let code: Concept
    public let categories: [Concept]
    public let value: Value?
    public let components: [Component]

    /// Projects answered, extraction-marked measurements in questionnaire order.
    ///
    /// Supply synthetic response items with unique sibling link IDs and children under `item`.
    /// Repeated item occurrences and children under `answer.item` are refused because the extraction
    /// walk cannot represent them. Unanswered measurements are omitted. A partly answered panel or
    /// a supplied quantity without a numeric magnitude throws.
    /// This checks extraction. Pair validation and exchange admission are separate.
    public static func project(
        questionnaire: ModelsR4.Questionnaire,
        responseItems: [QuestionnaireResponseItem]
    ) throws -> [Self] {
        try validateLayout(responseItems)
        return try QuestionnaireObservationExtractor(questionnaire: questionnaire)
            .extractMeasurements(from: responseItems).map { try $0.preview() }
    }

    private static func validateLayout(_ items: [QuestionnaireResponseItem]) throws {
        var linkIDs: Set<String> = []
        for item in items {
            let linkID = item.linkId.value?.string ?? ""
            guard linkIDs.insert(linkID).inserted else {
                throw LayoutError.repeatedResponseItem(linkID: linkID)
            }
            guard item.answer?.contains(where: { $0.item?.isEmpty == false }) != true else {
                throw LayoutError.answerNestedResponseItems(linkID: linkID)
            }
            try validateLayout(item.item ?? [])
        }
    }
}


extension ExtractedMeasurement {
    func preview() throws -> QuestionnaireObservationPreview {
        let scalar: QuestionnaireObservationPreview.Value?
        let components: [QuestionnaireObservationPreview.Component]
        switch value {
        case .quantity(let quantity):
            scalar = .quantity(try .init(quantity, linkID: linkID))
            components = []
        case .boolean(let flag):
            scalar = .boolean(flag)
            components = []
        case .codeableConcept(let concept):
            scalar = .codeableConcept(.init(concept))
            components = []
        case .components(let values):
            scalar = nil
            components = try values.map {
                QuestionnaireObservationPreview.Component(
                    code: .init(GraphFrame.codeableConcept($0.code)),
                    value: try .init($0.value, linkID: $0.linkID)
                )
            }
        }
        return QuestionnaireObservationPreview(
            code: .init(GraphFrame.codeableConcept(contract.code)),
            categories: categories.map(QuestionnaireObservationPreview.Concept.init),
            value: scalar,
            components: components
        )
    }
}
