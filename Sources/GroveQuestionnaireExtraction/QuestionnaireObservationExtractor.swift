//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
public import GroveFHIRContract
import ModelsR4


/// Why a response produced no exchange record: its extraction, an identity it needs, or the graph's validation failed.
///
/// Every refusal names the exact defect: a projection that guesses is worse than none, so an
/// instrument or response that leaves the extractor guessing does not project.
public enum ObservationExtractionError: Error, Equatable, Sendable {
    case responseNotCompleted(status: String)
    case responseAuthoredMissing
    case responseIdentifierMissing
    case versionedQuestionnaireCanonicalMissing
    case subjectMissing
    /// The response names an author other than its subject; Grove re-attributes nothing.
    case authorIsNotTheSubject
    /// The response names a source other than its subject; author and source are independent facts.
    case sourceIsNotTheSubject
    case contradictoryExtractionMarking(linkID: String)
    case itemCodeMissing(linkID: String)
    /// A marked item's answer carries no value, such as a quantity that states only its unit.
    ///
    /// An unanswered item is not a refusal: it states no reading, so it extracts nothing.
    case answerMissing(linkID: String)
    /// A repeating item carried several answers; projecting one of them would lose the rest.
    case multipleAnswers(linkID: String)
    /// The response answers one measurement a second time, at `linkID`: in another occurrence of a repeating group, or at
    /// another item with the same code. A record states each measurement once, so keeping either reading would lose the other.
    case repeatedMeasurement(linkID: String, measurement: String)
    case unitMissing(linkID: String)
    case unitMismatch(linkID: String, expected: String, answered: String)
    case measurementNotInCatalog(linkID: String, system: String, code: String)
    /// The measurement is only ever effective over a Period, and a response states one authored
    /// instant; stating that instant as the effective time would invent a duration the answer never gave.
    case measurementRequiresEffectivePeriod(linkID: String, measurement: String)
    case componentNotInMeasurement(linkID: String, code: String)
    /// The measurement needs every declared component, and one is missing: the instrument marks no
    /// item for it, or the response answers some of the panel's components but not this one.
    case componentIncomplete(measurement: String, missing: String)
    case unsupportedAnswer(linkID: String)
    case unsupportedRelationship(linkID: String, relationship: String)
    case answerNotInMeasurement(linkID: String, code: String)
    /// The answered number is outside the values the measurement can take, such as an oxygen saturation of 150 %.
    case valueOutsideDomain(linkID: String)
    case incompleteWriterContext
    case writerContextMissing
    /// The instrument marks nothing for extraction, or the response answers none of the marked
    /// items, so there is no record to state.
    case noExtractableMeasurements
    /// An identity could not be minted, such as the response's source-record identity.
    case exchangeIdentity(ExchangeIdentityError)
    /// The projected record does not satisfy the exchange contract.
    case exchangeGraph(ExchangeGraphError)
    /// A dependency raised a failure this domain does not model, named by type.
    ///
    /// Only the type is carried: a failing FHIR date describes itself with the exact instant it
    /// could not convert, and that instant identifies a participant.
    case unexpectedConversionFailure(String)
}


/// One value extracted from an answered item, before identity and envelope are added.
enum ExtractedValue: Equatable {
    case quantity(Quantity)
    case components([Component])
    case codeableConcept(CodeableConcept)
    case boolean(Bool)

    /// One component's fixed code and the value answered for it.
    struct Component: Equatable {
        let code: CodingContract
        let value: Quantity
    }

    var observationContent: QuestionnaireObservationPreview.Content {
        switch self {
        case .quantity(let quantity):
            .scalar(.quantity(quantity))
        case .boolean(let flag):
            .scalar(.boolean(FHIRPrimitive(FHIRBool(flag))))
        case .codeableConcept(let concept):
            .scalar(.codeableConcept(concept))
        case .components(let components):
            .panel(components.map { component in
                ObservationComponent(
                    code: GraphFrame.codeableConcept(component.code),
                    value: .quantity(component.value)
                )
            })
        }
    }
}


/// One measurement the pair extracts to, bound to its catalog contract.
struct ExtractedMeasurement {
    let contract: MeasurementContract
    let value: ExtractedValue
    let categories: [CodeableConcept]
}


/// Walks a Questionnaire and its Response and extracts every marked measurement.
///
/// The walk is driven entirely by what the instrument declares: `observationExtract` markings,
/// `item.code`, unit declarations, and `definitionExtractValue` bindings. Nothing is inferred
/// from answer shapes alone, so an unmarked item never projects.
///
/// A marked item the participant left unanswered states no reading and extracts nothing, even when the
/// instrument declares it `required`: a required item can be legitimately absent while `enableWhen`
/// disables it, and enforcing required answers is the pair validator's job. A panel is all-or-nothing: no component answered
/// extracts nothing, some answered refuses, because the panel's profile requires every component
/// and dropping the answered ones would silently discard what the participant stated.
///
/// The walk follows every occurrence of a repeating group, and the follow-ups beneath an answer. A record states each
/// measurement once, so a second reading of one refuses.
struct QuestionnaireObservationExtractor {
    let questionnaire: ModelsR4.Questionnaire

    private static func measurement(system: String, code: String) -> MeasurementContract? {
        (MeasurementCatalog.all + HealthKitMeasurementCatalog.all).first {
            $0.code.system == system && $0.code.code == code
        }
    }

    /// The one answer the item's occurrences state, or nil when they state none.
    ///
    /// A repeating item's further answers have no projection yet, and keeping only the first would
    /// silently drop what the participant answered.
    private static func singleAnswer(
        of occurrences: [QuestionnaireResponseItem],
        linkID: String
    ) throws -> QuestionnaireResponseItemAnswer? {
        let answers = occurrences.flatMap { $0.answer ?? [] }
        guard answers.count <= 1 else {
            throw ObservationExtractionError.multipleAnswers(linkID: linkID)
        }
        return answers.first
    }

    /// Every occurrence of the item among `items`: a repeating group states one response item per repetition.
    private static func occurrences(
        of item: ModelsR4.QuestionnaireItem,
        in items: [QuestionnaireResponseItem]
    ) -> [QuestionnaireResponseItem] {
        guard let linkID = item.linkId.value?.string else {
            return []
        }
        return items.filter { $0.linkId.value?.string == linkID }
    }

    func extractMeasurements(from responseItems: [QuestionnaireResponseItem]) throws -> [ExtractedMeasurement] {
        var extracted: [ExtractedMeasurement] = []
        for item in questionnaire.item ?? [] {
            try appendExtractions(from: item, answeredIn: responseItems, into: &extracted)
        }
        return extracted
    }

    // MARK: Item Walk

    /// Appends the measurements of `item` and its children, answered among `responseItems`.
    private func appendExtractions(
        from item: ModelsR4.QuestionnaireItem,
        answeredIn responseItems: [QuestionnaireResponseItem],
        into extracted: inout [ExtractedMeasurement]
    ) throws {
        let linkID = item.linkId.value?.string ?? ""
        let occurrences = Self.occurrences(of: item, in: responseItems)
        let marking = try item.extractionMarking()
        switch marking {
        case .standalone, .independent:
            // An item the response omits is still checked, so an instrument that cannot extract refuses whatever is answered.
            let answered: [QuestionnaireResponseItem?] = occurrences.isEmpty ? [nil] : occurrences
            for answers in answered {
                guard let measurement = try measurement(for: item, answers: answers, linkID: linkID) else {
                    continue
                }
                guard !extracted.contains(where: { $0.contract.id == measurement.contract.id }) else {
                    throw ObservationExtractionError.repeatedMeasurement(linkID: linkID, measurement: measurement.contract.id)
                }
                extracted.append(measurement)
            }
        case .member, .derived:
            // SDC links these to a parent Observation; emitting them unlinked would misstate
            // the relationship, so they refuse until the linkage is implemented.
            throw ObservationExtractionError.unsupportedRelationship(
                linkID: linkID,
                relationship: marking == .member ? "member" : "derived"
            )
        case .component, nil:
            // A bare component marking has no parent Observation here; it is consumed by the
            // parent's walk below, so at this level only recursion remains.
            let children = occurrences.flatMap(\.nestedItems)
            for child in item.item ?? [] {
                try appendExtractions(from: child, answeredIn: children, into: &extracted)
            }
        }
    }

    /// The item's measurement, or nil when the participant left an optional item unanswered.
    private func measurement(
        for item: ModelsR4.QuestionnaireItem,
        answers: ModelsR4.QuestionnaireResponseItem?,
        linkID: String
    ) throws -> ExtractedMeasurement? {
        guard let coding = item.code?.first,
              let system = coding.system?.value?.url.absoluteString,
              let code = coding.code?.value?.string else {
            throw ObservationExtractionError.itemCodeMissing(linkID: linkID)
        }
        guard let contract = Self.measurement(system: system, code: code) else {
            throw ObservationExtractionError.measurementNotInCatalog(linkID: linkID, system: system, code: code)
        }
        guard contract.effective != .period else {
            throw ObservationExtractionError.measurementRequiresEffectivePeriod(linkID: linkID, measurement: contract.id)
        }
        let value: ExtractedValue?
        if contract.components.isEmpty {
            value = try scalarValue(for: item, answers: answers, contract: contract, linkID: linkID)
        } else {
            value = try componentValue(for: item, answers: answers, contract: contract)
        }
        guard let value else {
            // An unanswered item states no reading. Whether it had to be answered depends on
            // enablement, which only the pair validator evaluates, so extraction never refuses here.
            return nil
        }
        return ExtractedMeasurement(
            contract: contract,
            value: value,
            categories: item.extractionCategories
        )
    }

    // MARK: Values

    /// The item's value, or nil when it has no answer.
    private func scalarValue(
        for item: ModelsR4.QuestionnaireItem,
        answers: ModelsR4.QuestionnaireResponseItem?,
        contract: MeasurementContract,
        linkID: String
    ) throws -> ExtractedValue? {
        guard let answers, let answer = try Self.singleAnswer(of: [answers], linkID: linkID) else {
            return nil
        }
        if let quantity = try numericQuantity(answer, item: item, declared: contract.quantity, linkID: linkID) {
            return .quantity(quantity)
        }
        switch answer.value {
        case .coding(let coding):
            return try codedValue(coding, contract: contract, linkID: linkID)
        case .boolean(let flag):
            guard let value = flag.value?.bool else {
                throw ObservationExtractionError.answerMissing(linkID: linkID)
            }
            return .boolean(value)
        default:
            throw ObservationExtractionError.unsupportedAnswer(linkID: linkID)
        }
    }

    // A coded result must be one the measurement admits, or the projection would
    // smuggle an unmodeled concept under a modeled code.
    private func codedValue(
        _ coding: Coding,
        contract: MeasurementContract,
        linkID: String
    ) throws -> ExtractedValue {
        if contract.resultCodeSystem != nil || !contract.additionalResultBindings.isEmpty {
            let answered = coding.code?.value?.string ?? ""
            guard let system = coding.system?.value?.url.absoluteString,
                  contract.admitsResult(code: answered, system: system) else {
                throw ObservationExtractionError.answerNotInMeasurement(linkID: linkID, code: answered)
            }
        }
        return .codeableConcept(CodeableConcept(coding: [coding]))
    }

    /// The panel's components, or nil when none of them is answered.
    private func componentValue(
        for item: ModelsR4.QuestionnaireItem,
        answers: ModelsR4.QuestionnaireResponseItem?,
        contract: MeasurementContract
    ) throws -> ExtractedValue? {
        var components: [ExtractedValue.Component] = []
        var unanswered: Set<CodingContract> = []
        for child in item.item ?? [] {
            guard try child.extractionMarking() == .component else {
                continue
            }
            let childLinkID = child.linkId.value?.string ?? ""
            guard let coding = child.code?.first,
                  let system = coding.system?.value?.url.absoluteString,
                  let code = coding.code?.value?.string else {
                throw ObservationExtractionError.itemCodeMissing(linkID: childLinkID)
            }
            guard let component = contract.components.first(where: { $0.system == system && $0.code == code }) else {
                throw ObservationExtractionError.componentNotInMeasurement(linkID: childLinkID, code: code)
            }
            let componentCode = CodingContract(system: component.system, code: component.code)
            let answered = Self.occurrences(of: child, in: answers?.nestedItems ?? [])
            guard let answer = try Self.singleAnswer(of: answered, linkID: childLinkID) else {
                unanswered.insert(componentCode)
                continue
            }
            guard let quantity = try numericQuantity(answer, item: child, declared: component.quantity, linkID: childLinkID) else {
                throw ObservationExtractionError.unsupportedAnswer(linkID: childLinkID)
            }
            components.append(ExtractedValue.Component(code: componentCode, value: quantity))
        }
        // The measurement's own completeness rule: every declared component or nothing. A panel
        // left entirely unanswered states no reading, but only if the instrument marks every component.
        for declared in contract.components {
            let declaredCode = CodingContract(system: declared.system, code: declared.code)
            guard !components.contains(where: { $0.code == declaredCode }) else {
                continue
            }
            guard components.isEmpty, unanswered.contains(declaredCode) else {
                throw ObservationExtractionError.componentIncomplete(
                    measurement: contract.id,
                    missing: declared.code
                )
            }
        }
        return components.isEmpty ? nil : .components(components)
    }

    /// The quantity as the measurement states it: a number the contract's domain admits, in the contract's unit.
    private func validated(
        _ quantity: Quantity,
        against declared: QuantityContract?,
        linkID: String
    ) throws -> Quantity {
        guard let value = quantity.value?.value?.decimal, !value.isNaN else {
            throw ObservationExtractionError.answerMissing(linkID: linkID)
        }
        guard let declared else {
            return quantity
        }
        let answeredCode = quantity.code?.value?.string ?? ""
        guard answeredCode == declared.code,
              quantity.system?.value?.url.absoluteString == declared.system else {
            throw ObservationExtractionError.unitMismatch(
                linkID: linkID,
                expected: declared.code,
                answered: answeredCode
            )
        }
        guard declared.valueDomain?.contains(value) ?? true else {
            throw ObservationExtractionError.valueOutsideDomain(linkID: linkID)
        }
        // An answer may spell the display as the UCUM code; the catalog owns the emitted display.
        var normalized = quantity
        normalized.unit = declared.unit.asFHIRStringPrimitive()
        return normalized
    }

    /// The answer as a quantity in the declared unit, or nil when the answer is not numeric.
    ///
    /// A quantity answer carries its own unit; an integer or decimal answer takes the item's one
    /// fixed `questionnaire-unit`. This holds for a standalone item and a panel component alike.
    private func numericQuantity(
        _ answer: QuestionnaireResponseItemAnswer,
        item: ModelsR4.QuestionnaireItem,
        declared: QuantityContract?,
        linkID: String
    ) throws -> Quantity? {
        switch answer.value {
        case .quantity(let quantity):
            return try validated(quantity, against: declared, linkID: linkID)
        case .integer(let integer):
            guard let value = integer.value?.integer else {
                throw ObservationExtractionError.answerMissing(linkID: linkID)
            }
            return try fixedUnitQuantity(decimal: Decimal(value), item: item, declared: declared, linkID: linkID)
        case .decimal(let decimal):
            guard let value = decimal.value?.decimal else {
                throw ObservationExtractionError.answerMissing(linkID: linkID)
            }
            return try fixedUnitQuantity(decimal: value, item: item, declared: declared, linkID: linkID)
        default:
            return nil
        }
    }

    private func fixedUnitQuantity(
        decimal: Decimal,
        item: ModelsR4.QuestionnaireItem,
        declared: QuantityContract?,
        linkID: String
    ) throws -> Quantity {
        guard let unit = item.fixedUnit,
              let code = unit.code?.value?.string,
              let system = unit.system?.value?.url.absoluteString else {
            throw ObservationExtractionError.unitMissing(linkID: linkID)
        }
        let quantity = Quantity(
            code: code.asFHIRStringPrimitive(),
            system: FHIRPrimitive(FHIRURI(stringLiteral: system)),
            unit: unit.display?.value?.string.asFHIRStringPrimitive() ?? code.asFHIRStringPrimitive(),
            value: FHIRPrimitive(FHIRDecimal(decimal))
        )
        return try validated(quantity, against: declared, linkID: linkID)
    }
}


extension QuestionnaireObservationExtractor {
    func extract(response: ModelsR4.QuestionnaireResponse) throws -> [ExtractedMeasurement] {
        let status = response.status.value?.rawValue ?? ""
        guard status == "completed" || status == "amended" else {
            throw ObservationExtractionError.responseNotCompleted(status: status)
        }
        guard response.subject != nil else {
            throw ObservationExtractionError.subjectMissing
        }
        return try extractMeasurements(from: response.item ?? [])
    }
}


extension QuestionnaireResponseItem {
    /// The items beneath this one: a group's children, and a question's follow-ups, which FHIR nests in the answer they follow.
    fileprivate var nestedItems: [QuestionnaireResponseItem] {
        (item ?? []) + (answer ?? []).flatMap { $0.item ?? [] }
    }
}
