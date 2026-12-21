//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import ModelsR4


/// The measurement fields that Observation-based extraction would emit for synthetic answers.
///
/// This value carries no resource identity, profile, participant, status, or timestamps.
public struct QuestionnaireObservationPreview: Equatable, Sendable {
    /// A standalone value or the components of a panel.
    public enum Content: Equatable, Sendable {
        case scalar(Observation.ValueX)
        case panel([ObservationComponent])
    }

    /// A response layout that the preview cannot project without losing answers.
    public enum LayoutError: Error, Equatable, Sendable {
        case repeatedResponseItem(linkID: String)
        case answerNestedResponseItems(linkID: String)
    }

    public let code: CodeableConcept
    public let categories: [CodeableConcept]
    public let content: Content

    /// Projects answered, extraction-marked measurements in questionnaire order.
    ///
    /// Supply synthetic response items with unique sibling link IDs and children under `item`.
    /// Repeated item occurrences and children under `answer.item` are refused because the extraction
    /// walk cannot represent them. Unanswered measurements are omitted. A partly answered panel or
    /// a supplied quantity without a numeric magnitude throws.
    /// The result contains displayable terminology and value fields. FHIR element IDs and extensions
    /// are omitted. Pair validation and exchange admission are separate.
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
        QuestionnaireObservationPreview(
            code: GraphFrame.codeableConcept(contract.code),
            categories: categories.map(previewConcept),
            content: try value.previewValue(linkID: linkID).observationContent
        )
    }
}


extension ExtractedValue {
    /// Rebuilds only the fields shown in authoring previews before assembling the native content.
    fileprivate func previewValue(linkID: String) throws -> Self {
        switch self {
        case .quantity(let quantity):
            .quantity(try previewQuantity(quantity, linkID: linkID))
        case .boolean:
            self
        case .codeableConcept(let concept):
            .codeableConcept(previewConcept(concept))
        case .components(let components):
            .components(try components.map { component in
                Component(
                    linkID: component.linkID,
                    code: component.code,
                    value: try previewQuantity(component.value, linkID: component.linkID)
                )
            })
        }
    }
}


private func previewConcept(_ concept: CodeableConcept) -> CodeableConcept {
    CodeableConcept(
        coding: concept.coding?.map { coding in
            Coding(
                code: primitivePayload(coding.code),
                display: primitivePayload(coding.display),
                system: primitivePayload(coding.system),
                version: primitivePayload(coding.version)
            )
        },
        text: primitivePayload(concept.text)
    )
}


private func previewQuantity(_ quantity: Quantity, linkID: String) throws -> Quantity {
    guard let value = quantity.value?.value, !value.decimal.isNaN else {
        throw ObservationExtractionError.answerMissing(linkID: linkID)
    }
    return Quantity(
        code: primitivePayload(quantity.code),
        comparator: primitivePayload(quantity.comparator),
        system: primitivePayload(quantity.system),
        unit: primitivePayload(quantity.unit),
        value: FHIRPrimitive(value)
    )
}


private func primitivePayload<Value>(_ primitive: FHIRPrimitive<Value>?) -> FHIRPrimitive<Value>? {
    primitive?.value.map { FHIRPrimitive($0) }
}
