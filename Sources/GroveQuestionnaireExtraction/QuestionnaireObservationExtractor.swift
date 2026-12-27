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
    /// No measurement a response can state has the item's code: the catalog lacks it, or the response answers one that an
    /// adapter such as HealthKit owns, whose profile only that adapter's records can claim.
    case measurementNotInCatalog(linkID: String, system: String, code: String)
    /// The measurement is only ever effective over a Period, and a response states one authored
    /// instant; stating that instant as the effective time would invent a duration the answer never gave.
    case measurementRequiresEffectivePeriod(linkID: String, measurement: String)
    case componentNotInMeasurement(linkID: String, code: String)
    /// The measurement needs every declared component, and one is missing: the instrument marks no
    /// item for it, or the response answers some of the panel's components but not this one.
    case componentIncomplete(measurement: String, missing: String)
    /// The answer is of a kind the measurement has no value for, such as a Boolean, or a number where it takes a coded result.
    case unsupportedAnswer(linkID: String)
    /// The item's marking relates it to another Observation in a way the record can't state: `member` and `derived`, whose
    /// links aren't implemented, or a `component` that no marked panel above it takes up.
    case unsupportedRelationship(linkID: String, relationship: String)
    /// The answered code is not a result the measurement admits. A measurement without coded results admits none.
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

    /// One component's fixed code and the value answered for it.
    struct Component: Equatable {
        let code: CodingContract
        let value: Quantity
    }

    var observationContent: QuestionnaireObservationPreview.Content {
        switch self {
        case .quantity(let quantity):
            .scalar(.quantity(quantity))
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


/// One place the response can answer a marked item, bound to the contract the item's code names, before the answers are read.
struct MarkedItem {
    /// A panel's component item, bound to the component its code names.
    struct Component {
        let linkID: String
        let item: ModelsR4.QuestionnaireItem
        let contract: ComponentContract
    }

    let linkID: String
    let item: ModelsR4.QuestionnaireItem
    let contract: MeasurementContract
    /// Empty for a standalone measurement.
    let components: [Component]
    /// The item's own occurrence, or for a panel the items beneath it in one context. Empty when the response omits the item.
    let answers: [QuestionnaireResponseItem]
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
/// Extraction has two steps. ``markedItems(in:)`` holds the instrument to its declarations and finds every occurrence of its
/// marked items, in repeating groups, in the follow-ups beneath an answer and beneath other marked items.
/// ``measurements(of:)`` reads their answers and refuses what a record cannot state, such as a second reading of one
/// measurement. A withdrawal needs only the first.
struct QuestionnaireObservationExtractor {
    let questionnaire: ModelsR4.Questionnaire
    /// Whether a marking that earlier releases passed over is passed over again when it doesn't extract, instead of refusing
    /// the instrument: any marking beneath a marked item, and a `component` that no marked panel takes up.
    ///
    /// Only a withdrawal does so, because those releases may have exported the response.
    var passesOverUnextractableMarkings = false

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

    // MARK: Item Walk

    /// Every marked item in questionnaire order, once per occurrence among `responseItems`, or once without answers when
    /// the response omits it.
    func markedItems(in responseItems: [QuestionnaireResponseItem]) throws -> [MarkedItem] {
        var marked: [MarkedItem] = []
        for item in questionnaire.item ?? [] {
            try appendMarkedItems(from: item, beneath: nil, answeredIn: responseItems, into: &marked)
        }
        return marked
    }

    /// Appends the item if it is marked, and then the marked items beneath it.
    ///
    /// `ancestor` is the closest marked item above it, or nil without one.
    private func appendMarkedItems(
        from item: ModelsR4.QuestionnaireItem,
        beneath ancestor: MarkedItem?,
        answeredIn responseItems: [QuestionnaireResponseItem],
        into marked: inout [MarkedItem]
    ) throws {
        let linkID = item.linkId.value?.string ?? ""
        let occurrences = Self.occurrences(of: item, in: responseItems)
        var ancestor = ancestor
        let marking = try item.extractionMarking()
        switch marking {
        case .standalone, .independent:
            // `independent` relates the item to no other Observation, so it extracts like a standalone item wherever it is.
            let contract = try contract(of: item, linkID: linkID)
            let components = try contract.components.isEmpty ? [] : components(of: item, contract: contract)
            let answers = components.isEmpty ? occurrences.map { [$0] } : occurrences.flatMap(\.nestedContexts)
            marked += (answers.isEmpty ? [[]] : answers).map {
                MarkedItem(linkID: linkID, item: item, contract: contract, components: components, answers: $0)
            }
            ancestor = marked.last
        case .member, .derived:
            // SDC links these to a parent Observation; emitting them unlinked would misstate
            // the relationship, so they refuse until the linkage is implemented.
            throw ObservationExtractionError.unsupportedRelationship(
                linkID: linkID,
                relationship: marking == .member ? "member" : "derived"
            )
        case .component:
            // The marked panel above has taken up its own components. Any other one has no Observation to join, so its
            // answer would be lost, such as when the panel's group isn't marked.
            let isTakenUp = ancestor?.components.contains { $0.linkID == linkID } ?? false
            guard isTakenUp || passesOverUnextractableMarkings else {
                throw ObservationExtractionError.unsupportedRelationship(linkID: linkID, relationship: "component")
            }
        case nil:
            break
        }
        let children = occurrences.flatMap(\.nestedContexts).flatMap(\.self)
        for child in item.item ?? [] {
            do {
                try appendMarkedItems(from: child, beneath: ancestor, answeredIn: children, into: &marked)
            } catch where passesOverUnextractableMarkings && ancestor != nil {
                continue
            }
        }
    }

    /// The contract the item's code names, which must be one a response can state.
    private func contract(of item: ModelsR4.QuestionnaireItem, linkID: String) throws -> MeasurementContract {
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
        return contract
    }

    /// The panel's component items. The instrument must mark one for every component the measurement declares.
    private func components(of item: ModelsR4.QuestionnaireItem, contract: MeasurementContract) throws -> [MarkedItem.Component] {
        var components: [MarkedItem.Component] = []
        for child in item.item ?? [] where try child.extractionMarking() == .component {
            let linkID = child.linkId.value?.string ?? ""
            guard let coding = child.code?.first,
                  let system = coding.system?.value?.url.absoluteString,
                  let code = coding.code?.value?.string else {
                throw ObservationExtractionError.itemCodeMissing(linkID: linkID)
            }
            guard let component = contract.components.first(where: { $0.system == system && $0.code == code }) else {
                throw ObservationExtractionError.componentNotInMeasurement(linkID: linkID, code: code)
            }
            components.append(MarkedItem.Component(linkID: linkID, item: child, contract: component))
        }
        for declared in contract.components where !components.contains(where: { $0.contract.id == declared.id }) {
            throw ObservationExtractionError.componentIncomplete(measurement: contract.id, missing: declared.code)
        }
        return components
    }

    // MARK: Values

    /// The measurements the answered items state, in order.
    ///
    /// An unanswered item states no reading. Whether it had to be answered depends on enablement, which only the pair
    /// validator evaluates, so extraction never refuses for it.
    func measurements(of markedItems: [MarkedItem]) throws -> [ExtractedMeasurement] {
        var measurements: [ExtractedMeasurement] = []
        for marked in markedItems {
            let contract = marked.contract
            guard let value = try marked.components.isEmpty ? scalarValue(of: marked) : componentValue(of: marked) else {
                continue
            }
            guard MeasurementCatalog.all.contains(where: { $0.id == contract.id }) else {
                let code = contract.code
                throw ObservationExtractionError.measurementNotInCatalog(linkID: marked.linkID, system: code.system, code: code.code)
            }
            guard !measurements.contains(where: { $0.contract.id == contract.id }) else {
                throw ObservationExtractionError.repeatedMeasurement(linkID: marked.linkID, measurement: contract.id)
            }
            measurements.append(ExtractedMeasurement(contract: contract, value: value, categories: marked.item.extractionCategories))
        }
        return measurements
    }

    /// The item's value, or nil when it has no answer.
    private func scalarValue(of marked: MarkedItem) throws -> ExtractedValue? {
        let (item, contract, linkID) = (marked.item, marked.contract, marked.linkID)
        guard let answer = try Self.singleAnswer(of: marked.answers, linkID: linkID) else {
            return nil
        }
        if let quantity = try numericQuantity(answer, item: item, declared: contract.quantity, linkID: linkID) {
            return .quantity(quantity)
        }
        // No measurement in the catalog has a Boolean value, so a Boolean answer has nothing to extract to.
        guard case .coding(let coding) = answer.value else {
            throw ObservationExtractionError.unsupportedAnswer(linkID: linkID)
        }
        return try codedValue(coding, contract: contract, linkID: linkID)
    }

    // A coded result must be one the measurement admits, or the projection would
    // smuggle an unmodeled concept under a modeled code.
    private func codedValue(
        _ coding: Coding,
        contract: MeasurementContract,
        linkID: String
    ) throws -> ExtractedValue {
        let answered = coding.code?.value?.string ?? ""
        guard let system = coding.system?.value?.url.absoluteString,
              contract.admitsResult(code: answered, system: system) else {
            throw ObservationExtractionError.answerNotInMeasurement(linkID: linkID, code: answered)
        }
        return .codeableConcept(CodeableConcept(coding: [coding]))
    }

    /// The panel's components, or nil when none of them is answered. Once one is answered, every declared component must be.
    private func componentValue(of marked: MarkedItem) throws -> ExtractedValue? {
        var components: [ExtractedValue.Component] = []
        for component in marked.components {
            let answered = Self.occurrences(of: component.item, in: marked.answers)
            guard let answer = try Self.singleAnswer(of: answered, linkID: component.linkID) else {
                continue
            }
            guard let quantity = try numericQuantity(
                answer,
                item: component.item,
                declared: component.contract.quantity,
                linkID: component.linkID
            ) else {
                throw ObservationExtractionError.unsupportedAnswer(linkID: component.linkID)
            }
            let code = CodingContract(system: component.contract.system, code: component.contract.code)
            components.append(ExtractedValue.Component(code: code, value: quantity))
        }
        guard !components.isEmpty else {
            return nil
        }
        for declared in marked.contract.components
        where !components.contains(where: { $0.code == CodingContract(system: declared.system, code: declared.code) }) {
            throw ObservationExtractionError.componentIncomplete(measurement: marked.contract.id, missing: declared.code)
        }
        return .components(components)
    }

    /// The quantity as the measurement states it: a number the contract's domain admits, in the contract's unit.
    private func validated(
        _ quantity: Quantity,
        against declared: QuantityContract,
        linkID: String
    ) throws -> Quantity {
        guard let value = quantity.value?.value?.decimal, !value.isNaN else {
            throw ObservationExtractionError.answerMissing(linkID: linkID)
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

    /// The answer as a quantity in the declared unit, or nil when the answer is not numeric or the contract declares no quantity.
    ///
    /// A quantity answer carries its own unit; an integer or decimal answer takes the item's one
    /// fixed `questionnaire-unit`. This holds for a standalone item and a panel component alike.
    private func numericQuantity(
        _ answer: QuestionnaireResponseItemAnswer,
        item: ModelsR4.QuestionnaireItem,
        declared: QuantityContract?,
        linkID: String
    ) throws -> Quantity? {
        guard let declared else {
            return nil
        }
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
        declared: QuantityContract,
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
    /// The marked items of a submitted response, which must be completed and name its subject.
    func markedItems(of response: ModelsR4.QuestionnaireResponse) throws -> [MarkedItem] {
        let status = response.status.value?.rawValue ?? ""
        guard status == "completed" || status == "amended" else {
            throw ObservationExtractionError.responseNotCompleted(status: status)
        }
        guard response.subject != nil else {
            throw ObservationExtractionError.subjectMissing
        }
        return try markedItems(in: response.item ?? [])
    }

    /// Whether the response answers the marked item, or for a panel any of its components, whatever the answers state.
    func isAnswered(_ marked: MarkedItem) -> Bool {
        let answered = marked.components.isEmpty
            ? marked.answers
            : marked.components.flatMap { Self.occurrences(of: $0.item, in: marked.answers) }
        return answered.contains { $0.answer?.isEmpty == false }
    }
}


extension QuestionnaireResponseItem {
    /// The items beneath this one, by the context they are answered in: a group's children, and the follow-ups of each answer.
    fileprivate var nestedContexts: [[QuestionnaireResponseItem]] {
        [item ?? []] + (answer ?? []).map { $0.item ?? [] }
    }
}
