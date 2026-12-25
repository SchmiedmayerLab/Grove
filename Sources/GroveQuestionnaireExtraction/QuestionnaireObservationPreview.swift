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

    public let code: CodeableConcept
    public let categories: [CodeableConcept]
    public let content: Content

    /// Projects answered, extraction-marked measurements in questionnaire order.
    ///
    /// Supply the synthetic answers as the `item` of a response to the questionnaire, laid out as FHIR nests them:
    /// a group's children in its `item`, and a question's follow-ups in the `item` of the answer they follow.
    ///
    /// Unanswered measurements are omitted. Extraction is the exporter's own, so answers it refuses throw the same
    /// ``ObservationExtractionError`` here, such as a partly answered panel or a second reading of one measurement.
    /// The result contains displayable terminology and value fields. FHIR element IDs and extensions
    /// are omitted. Pair validation and the facts a record needs beyond its measurements are separate.
    public static func project(
        questionnaire: ModelsR4.Questionnaire,
        responseItems: [QuestionnaireResponseItem]
    ) throws -> [Self] {
        let extractor = QuestionnaireObservationExtractor(questionnaire: questionnaire)
        return try extractor.measurements(of: extractor.markedItems(in: responseItems)).map { $0.preview() }
    }
}


extension ExtractedMeasurement {
    fileprivate func preview() -> QuestionnaireObservationPreview {
        QuestionnaireObservationPreview(
            code: GraphFrame.codeableConcept(contract.code),
            categories: categories.map(previewConcept),
            content: value.previewValue.observationContent
        )
    }
}


extension ExtractedValue {
    /// Rebuilds only the fields shown in authoring previews before assembling the native content.
    fileprivate var previewValue: Self {
        switch self {
        case .quantity(let quantity):
            .quantity(previewQuantity(quantity))
        case .boolean:
            self
        case .codeableConcept(let concept):
            .codeableConcept(previewConcept(concept))
        case .components(let components):
            .components(components.map { Component(code: $0.code, value: previewQuantity($0.value)) })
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


private func previewQuantity(_ quantity: Quantity) -> Quantity {
    Quantity(
        code: primitivePayload(quantity.code),
        comparator: primitivePayload(quantity.comparator),
        system: primitivePayload(quantity.system),
        unit: primitivePayload(quantity.unit),
        value: primitivePayload(quantity.value)
    )
}


private func primitivePayload<Value>(_ primitive: FHIRPrimitive<Value>?) -> FHIRPrimitive<Value>? {
    primitive?.value.map { FHIRPrimitive($0) }
}
