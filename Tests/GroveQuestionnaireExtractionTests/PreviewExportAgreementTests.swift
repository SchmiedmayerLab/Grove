//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveQuestionnaireExtraction
import ModelsR4
import Testing


/// An answer of a kind its measurement has no value for.
enum MismatchedAnswer: CaseIterable {
    case booleanForCodedResult
    case booleanForQuantity
    case codingForQuantity
    case integerForCodedResult
    case quantityForCodedResult

    var contract: MeasurementContract {
        switch self {
        case .booleanForCodedResult, .integerForCodedResult, .quantityForCodedResult: MeasurementCatalog.intermenstrualBleeding
        case .booleanForQuantity, .codingForQuantity: MeasurementCatalog.bodyWeight
        }
    }

    var value: QuestionnaireResponseItemAnswer.ValueX {
        switch self {
        case .booleanForCodedResult, .booleanForQuantity:
            .boolean(FHIRPrimitive(FHIRBool(true)))
        case .codingForQuantity:
            .coding(Coding(code: "heavy", system: "https://example.org/weight"))
        case .integerForCodedResult:
            .integer(FHIRPrimitive(FHIRInteger(2)))
        case .quantityForCodedResult:
            .quantity(Quantity(code: "mL", system: "http://unitsofmeasure.org", unit: "mL", value: FHIRPrimitive(FHIRDecimal(2))))
        }
    }

    var refusal: ObservationExtractionError {
        switch self {
        case .codingForQuantity: .answerNotInMeasurement(linkID: "mismatched", code: "heavy")
        default: .unsupportedAnswer(linkID: "mismatched")
        }
    }

    var itemType: QuestionnaireItemType {
        switch value {
        case .boolean: .boolean
        case .integer: .integer
        case .quantity: .quantity
        default: .choice
        }
    }
}


/// Where the guide's pair asks a heart rate beneath a marked item.
enum NestedPlacement: CaseIterable {
    case followUpOfAMeasurement
    case inAPanel
    case inAGroupOfAPanel
    case followUpOfAComponent
}


/// Holds the preview to what the exporter makes of the same answers: the same measurements, or the same refusal.
///
/// Every case varies the guide's Home Vitals pair, which answers a body weight and a blood pressure panel.
@Suite("Preview and export agreement")
struct PreviewExportAgreementTests {
    private static let weightCode = "29463-7"
    private static let bloodPressureCode = "85354-9"

    private var questionnaire: ModelsR4.Questionnaire
    private var response: ModelsR4.QuestionnaireResponse

    init() throws {
        let record = try QuestionnaireExportFixtures.guideRecord()
        questionnaire = record.questionnaire
        response = record.response
    }

    private static func question(
        _ linkID: String,
        _ type: QuestionnaireItemType,
        repeats: Bool = false,
        children: [QuestionnaireItem] = []
    ) -> QuestionnaireItem {
        var item = QuestionnaireItem(linkId: linkID.asFHIRStringPrimitive(), type: FHIRPrimitive(type))
        item.repeats = repeats ? FHIRPrimitive(FHIRBool(true)) : nil
        item.item = children.isEmpty ? nil : children
        return item
    }

    /// A question coded as `contract`'s measurement, marked by `marking` and fixing `unit` for a number without its own.
    private static func measurement(
        _ linkID: String,
        _ type: QuestionnaireItemType,
        _ contract: MeasurementContract,
        marking: Extension.ValueX = .boolean(FHIRPrimitive(FHIRBool(true))),
        unit: String? = nil,
        children: [QuestionnaireItem] = []
    ) -> QuestionnaireItem {
        var item = question(linkID, type, children: children)
        item.code = [Coding(code: contract.code.code.asFHIRStringPrimitive(), system: contract.code.system.asFHIRURIPrimitive())]
        item.extension = [Extension(url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)), value: marking)]
        if let unit {
            item.extension?.append(Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.questionnaireUnit)),
                value: .coding(Coding(code: unit.asFHIRStringPrimitive(), system: "http://unitsofmeasure.org"))
            ))
        }
        return item
    }

    private static func group(_ linkID: String, _ children: [QuestionnaireResponseItem]) -> QuestionnaireResponseItem {
        var item = QuestionnaireResponseItem(linkId: linkID.asFHIRStringPrimitive())
        item.item = children
        return item
    }

    private static func answer(
        _ linkID: String,
        _ value: QuestionnaireResponseItemAnswer.ValueX,
        followUps: [QuestionnaireResponseItem] = []
    ) -> QuestionnaireResponseItem {
        var answer = QuestionnaireResponseItemAnswer(value: value)
        answer.item = followUps.isEmpty ? nil : followUps
        var item = QuestionnaireResponseItem(linkId: linkID.asFHIRStringPrimitive())
        item.answer = [answer]
        return item
    }

    private static func removeMagnitude(from item: inout QuestionnaireResponseItem) throws {
        guard case .quantity(var quantity)? = item.answer?.first?.value else {
            Issue.record("The fixture answer has no quantity")
            return
        }
        quantity.value = nil
        item.answer?[0].value = .quantity(quantity)
    }

    private func definition(_ linkID: String) throws -> QuestionnaireItem {
        try #require(questionnaire.item?.first { $0.linkId.value?.string == linkID })
    }

    private func answered(_ linkID: String) throws -> QuestionnaireResponseItem {
        try #require(response.item?.first { $0.linkId.value?.string == linkID })
    }

    /// Changes the answered panel's `linkID` component.
    private mutating func changeComponent(_ linkID: String, _ change: (inout [QuestionnaireResponseItem], Int) throws -> Void) throws {
        let panel = try #require(response.item?.firstIndex { $0.linkId.value?.string == "blood-pressure" })
        var components = try #require(response.item?[panel].item)
        try change(&components, try #require(components.firstIndex { $0.linkId.value?.string == linkID }))
        response.item?[panel].item = components
    }

    /// Asks the panel as a repeating question whose answers each carry the components `answers` names.
    private mutating func askPanelPerAnswer(_ answers: [[QuestionnaireResponseItem]]) throws {
        var panel = try definition("blood-pressure")
        panel.type = FHIRPrimitive(.choice)
        panel.repeats = FHIRPrimitive(FHIRBool(true))
        questionnaire.item = [try definition("body-weight"), panel]
        var item = QuestionnaireResponseItem(linkId: "blood-pressure")
        item.answer = answers.enumerated().map { index, components in
            var answer = QuestionnaireResponseItemAnswer(value: .coding(Coding(code: "time-\(index)".asFHIRStringPrimitive())))
            answer.item = components.isEmpty ? nil : components
            return answer
        }
        response.item = [try answered("body-weight"), item]
    }

    private func expectMeasurements(_ codes: [String]) async throws {
        let previews = try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: response.item ?? [])
        let record = try await QuestionnaireExportFixtures.exported(.init(questionnaire: questionnaire, response: response))
        let observations = try record.observations
        #expect(previews.map { $0.code.coding?.first?.code?.value?.string } == codes)
        #expect(previews.map(\.code) == observations.map(\.code))
        #expect(previews.map(\.categories) == observations.map { $0.category ?? [] })
        for (preview, observation) in zip(previews, observations) {
            switch preview.content {
            case .scalar(let value):
                #expect(observation.value == value)
            case .panel(let components):
                #expect(observation.component == components)
            }
        }
    }

    private func expectRefusal(_ error: ObservationExtractionError) async throws {
        #expect(throws: error) {
            try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: response.item ?? [])
        }
        let exporter = try QuestionnaireExportFixtures.exporter(QuestionnaireExportFixtures.producer())
        let exports = try await QuestionnaireExportFixtures.collect(exporter, [.init(questionnaire: questionnaire, response: response)])
        guard case .refused(let refusal)? = exports.first?.outcome else {
            Issue.record("The export emitted a record")
            return
        }
        #expect(refusal == error)
    }

    // MARK: Layouts

    @Test("A measurement asked as a follow-up extracts from the answer it is nested in")
    mutating func followUpMeasurementExtracts() async throws {
        questionnaire.item = [
            try definition("body-weight"),
            Self.question("has-cuff", .boolean, children: [try definition("blood-pressure")])
        ]
        response.item = [
            try answered("body-weight"),
            Self.answer("has-cuff", .boolean(FHIRPrimitive(FHIRBool(true))), followUps: [try answered("blood-pressure")])
        ]
        try await expectMeasurements([Self.weightCode, Self.bloodPressureCode])
    }

    @Test("Follow-ups and repeated groups that measure nothing leave the measurements to extract")
    mutating func unmarkedLayoutsExtract() async throws {
        questionnaire.item? += [
            Self.question("slept-badly", .boolean, children: [Self.question("reason", .string)]),
            Self.question("medication", .group, repeats: true, children: [Self.question("name", .string)])
        ]
        response.item? += [
            Self.answer("slept-badly", .boolean(FHIRPrimitive(FHIRBool(true))), followUps: [Self.answer("reason", .string("Noise"))]),
            Self.group("medication", [Self.answer("name", .string("A"))]),
            Self.group("medication", [Self.answer("name", .string("B"))])
        ]
        try await expectMeasurements([Self.weightCode, Self.bloodPressureCode])
    }

    @Test("A repeating group answering a measurement in one occurrence extracts it, whichever occurrence that is")
    mutating func measurementInALaterOccurrenceExtracts() async throws {
        questionnaire.item = [
            Self.question("visit", .group, repeats: true, children: [Self.question("note", .string), try definition("blood-pressure")])
        ]
        response.item = [
            Self.group("visit", [Self.answer("note", .string("No cuff"))]),
            Self.group("visit", [try answered("blood-pressure")])
        ]
        try await expectMeasurements([Self.bloodPressureCode])
    }

    @Test("Answers of a panel's question that answer no component leave the other readings to extract")
    mutating func panelAnswersWithoutComponentsExtract() async throws {
        let components = try #require(try answered("blood-pressure").item)
        try askPanelPerAnswer([[], components])
        try await expectMeasurements([Self.weightCode, Self.bloodPressureCode])

        try askPanelPerAnswer([[], []])
        try await expectMeasurements([Self.weightCode])
    }

    // MARK: Refusals

    @Test("A second reading of a repeated panel refuses instead of being dropped", arguments: [false, true])
    mutating func repeatedPanelRefuses(inRepeatedGroup: Bool) async throws {
        let panel = try answered("blood-pressure")
        if inRepeatedGroup {
            questionnaire.item = [Self.question("visit", .group, repeats: true, children: [try definition("blood-pressure")])]
            response.item = [Self.group("visit", [panel]), Self.group("visit", [panel])]
        } else {
            response.item?.append(panel)
        }
        try await expectRefusal(.repeatedMeasurement(linkID: "blood-pressure", measurement: "blood-pressure"))
    }

    @Test("Two answered items with one measurement code refuse, naming the second")
    mutating func secondItemWithTheSameCodeRefuses() async throws {
        var definition = try definition("body-weight")
        definition.linkId = "evening-weight"
        questionnaire.item?.append(definition)
        // Answering only one of them states one reading.
        try await expectMeasurements([Self.weightCode, Self.bloodPressureCode])

        var evening = try answered("body-weight")
        evening.linkId = "evening-weight"
        response.item?.append(evening)
        try await expectRefusal(.repeatedMeasurement(linkID: "evening-weight", measurement: "body-weight"))
    }

    @Test("A panel component answered twice refuses instead of keeping the first answer")
    mutating func repeatedComponentRefuses() async throws {
        try changeComponent("systolic") { components, index in
            components.append(components[index])
        }
        try await expectRefusal(.multipleAnswers(linkID: "systolic"))
    }

    @Test("Components beneath separate answers refuse instead of forming one panel")
    mutating func componentsOfSeparateAnswersRefuse() async throws {
        let components = try #require(try answered("blood-pressure").item)
        try askPanelPerAnswer(components.map { [$0] })
        try await expectRefusal(.componentIncomplete(measurement: "blood-pressure", missing: "8462-4"))
    }

    @Test("A panel instrument missing a component refuses, even when the response leaves the panel unanswered")
    mutating func incompletePanelInstrumentRefuses() async throws {
        var panel = try definition("blood-pressure")
        panel.item = panel.item?.filter { $0.linkId.value?.string == "systolic" }
        questionnaire.item = [panel]
        response.item = nil
        try await expectRefusal(.componentIncomplete(measurement: "blood-pressure", missing: "8462-4"))
    }

    @Test("A quantity without a number refuses", arguments: ["body-weight", "systolic"])
    mutating func unitOnlyQuantityRefuses(linkID: String) async throws {
        if linkID == "body-weight" {
            let weight = try #require(response.item?.firstIndex { $0.linkId.value?.string == linkID })
            var item = try answered(linkID)
            try Self.removeMagnitude(from: &item)
            response.item?[weight] = item
        } else {
            try changeComponent(linkID) { components, index in
                try Self.removeMagnitude(from: &components[index])
            }
        }
        try await expectRefusal(.answerMissing(linkID: linkID))
    }

    @Test("An answer of a kind the measurement has no value for refuses", arguments: MismatchedAnswer.allCases)
    mutating func mismatchedAnswerRefuses(_ answer: MismatchedAnswer) async throws {
        questionnaire.item = [Self.measurement("mismatched", answer.itemType, answer.contract, unit: "mL")]
        response.item = [Self.answer("mismatched", answer.value)]
        try await expectRefusal(answer.refusal)
    }

    @Test("A number answering a component with coded results refuses")
    mutating func numberForACodedComponentRefuses() async throws {
        let contract = MeasurementCatalog.cervicalMucusQuality
        let sensation = try #require(contract.components.first)
        var component = Self.measurement("sensation", .integer, contract, marking: .code("component"), unit: "1")
        component.code = [Coding(code: sensation.code.asFHIRStringPrimitive(), system: sensation.system.asFHIRURIPrimitive())]
        questionnaire.item = [Self.measurement("mucus", .group, contract, children: [component])]
        response.item = [Self.group("mucus", [Self.answer("sensation", .integer(FHIRPrimitive(FHIRInteger(2))))])]
        try await expectRefusal(.unsupportedAnswer(linkID: "sensation"))
    }

    @Test("A value extracts only within the measurement's domain", arguments: [(-1, false), (0, true), (100, true), (150, false)])
    mutating func valueDomainIsHeld(percent: Decimal, admitted: Bool) async throws {
        let contract = MeasurementCatalog.oxygenSaturation
        var definition = try definition("body-weight")
        definition.linkId = "oxygen-saturation"
        definition.code = [Coding(code: contract.code.code.asFHIRStringPrimitive(), system: contract.code.system.asFHIRURIPrimitive())]
        questionnaire.item = [definition]
        response.item = [
            Self.answer("oxygen-saturation", .quantity(Quantity(
                code: "%",
                system: "http://unitsofmeasure.org",
                unit: "%",
                value: FHIRPrimitive(FHIRDecimal(percent))
            )))
        ]
        if admitted {
            try await expectMeasurements([contract.code.code])
        } else {
            try await expectRefusal(.valueOutsideDomain(linkID: "oxygen-saturation"))
        }
    }
}


// MARK: Nested Measurements

extension PreviewExportAgreementTests {
    private static let heartRateCode = "8867-4"

    private static func heartRate(marking: Extension.ValueX) -> QuestionnaireItem {
        var item = measurement("heart-rate", .integer, MeasurementCatalog.heartRate, marking: marking, unit: "/min")
        item.extension?.append(Extension(
            url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtractCategory)),
            value: .codeableConcept(CodeableConcept(coding: [
                Coding(code: "vital-signs", system: "http://terminology.hl7.org/CodeSystem/observation-category")
            ]))
        ))
        return item
    }

    private static func heartRateAnswer(_ rate: Int32 = 62) -> QuestionnaireResponseItem {
        answer("heart-rate", .integer(FHIRPrimitive(FHIRInteger(rate))))
    }

    /// Adds `item` beneath a marked item of the guide's instrument, and `answer` where the response nests it.
    private mutating func nest(_ item: QuestionnaireItem, answered answer: QuestionnaireResponseItem?, at placement: NestedPlacement) throws {
        let answers = answer.map { [$0] } ?? []
        switch placement {
        case .followUpOfAMeasurement:
            var weight = try definition("body-weight")
            weight.item = [item]
            questionnaire.item = [weight, try definition("blood-pressure")]
            var answered = try answered("body-weight")
            answered.answer?[0].item = answers.isEmpty ? nil : answers
            response.item = [answered, try self.answered("blood-pressure")]
        case .inAPanel, .inAGroupOfAPanel:
            let grouped = placement == .inAGroupOfAPanel
            var panel = try definition("blood-pressure")
            panel.item?.append(grouped ? Self.question("extra", .group, children: [item]) : item)
            questionnaire.item = [try definition("body-weight"), panel]
            var answered = try answered("blood-pressure")
            answered.item? += grouped && !answers.isEmpty ? [Self.group("extra", answers)] : answers
            response.item = [try self.answered("body-weight"), answered]
        case .followUpOfAComponent:
            var panel = try definition("blood-pressure")
            let systolic = try #require(panel.item?.firstIndex { $0.linkId.value?.string == "systolic" })
            panel.item?[systolic].item = [item]
            questionnaire.item = [try definition("body-weight"), panel]
            try changeComponent("systolic") { components, index in
                components[index].answer?[0].item = answers.isEmpty ? nil : answers
            }
        }
    }

    @Test("A measurement marked beneath another marked item extracts on its own", arguments: NestedPlacement.allCases, [
        Extension.ValueX.code("independent"), .boolean(FHIRPrimitive(FHIRBool(true)))
    ])
    mutating func nestedMeasurementExtracts(at placement: NestedPlacement, marking: Extension.ValueX) async throws {
        try nest(Self.heartRate(marking: marking), answered: Self.heartRateAnswer(), at: placement)
        try await expectMeasurements(
            placement == .followUpOfAMeasurement
                ? [Self.weightCode, Self.heartRateCode, Self.bloodPressureCode]
                : [Self.weightCode, Self.bloodPressureCode, Self.heartRateCode]
        )
    }

    @Test("A measurement left unanswered beneath another leaves that one to extract", arguments: NestedPlacement.allCases)
    mutating func unansweredNestedMeasurementExtractsNothing(at placement: NestedPlacement) async throws {
        try nest(Self.heartRate(marking: .code("independent")), answered: nil, at: placement)
        try await expectMeasurements([Self.weightCode, Self.bloodPressureCode])
    }

    @Test("A panel marked beneath a measurement extracts with its components")
    mutating func nestedPanelExtracts() async throws {
        var weight = try definition("body-weight")
        weight.item = [try definition("blood-pressure")]
        var answered = try answered("body-weight")
        answered.answer?[0].item = [try self.answered("blood-pressure")]
        questionnaire.item = [weight]
        response.item = [answered]
        try await expectMeasurements([Self.weightCode, Self.bloodPressureCode])
    }

    @Test("A relationship no Observation states refuses beneath a marked item, answered or not", arguments: NestedPlacement.allCases, [
        "member", "derived", "component"
    ])
    mutating func nestedRelationshipRefuses(at placement: NestedPlacement, relationship: String) async throws {
        // A component directly in the panel is held to the panel's own components instead.
        let refusal: ObservationExtractionError = placement == .inAPanel && relationship == "component"
            ? .componentNotInMeasurement(linkID: "heart-rate", code: Self.heartRateCode)
            : .unsupportedRelationship(linkID: "heart-rate", relationship: relationship)
        let item = Self.heartRate(marking: .code(relationship.asFHIRStringPrimitive()))
        let answered = response
        try nest(item, answered: Self.heartRateAnswer(), at: placement)
        try await expectRefusal(refusal)
        response = answered
        try await expectRefusal(refusal)
        response.item = nil
        try await expectRefusal(refusal)
    }

    @Test("The components of a group that isn't marked refuse, answered or not")
    mutating func componentsOfAnUnmarkedGroupRefuse() async throws {
        var group = try definition("blood-pressure")
        group.extension = nil
        questionnaire.item = [try definition("body-weight"), group]
        let refusal = ObservationExtractionError.unsupportedRelationship(linkID: "systolic", relationship: "component")
        try await expectRefusal(refusal)
        response.item = [try answered("body-weight")]
        try await expectRefusal(refusal)
    }

    @Test("A measurement HealthKit owns refuses once it is answered, naming the item", arguments: [false, true])
    mutating func healthKitMeasurementRefuses(nested: Bool) async throws {
        let contract = HealthKitMeasurementCatalog.bladderIncontinence
        let item = Self.measurement("incontinence", .choice, contract)
        let answer = Self.answer("incontinence", .coding(Coding(code: "mild", system: contract.resultCodeSystem?.asFHIRURIPrimitive())))
        let answered = response
        if nested {
            try nest(item, answered: nil, at: .followUpOfAMeasurement)
        } else {
            questionnaire.item?.append(item)
        }
        try await expectMeasurements([Self.weightCode, Self.bloodPressureCode])
        response = answered
        if nested {
            try nest(item, answered: answer, at: .followUpOfAMeasurement)
        } else {
            response.item?.append(answer)
        }
        try await expectRefusal(
            .measurementNotInCatalog(linkID: "incontinence", system: contract.code.system, code: contract.code.code)
        )
    }

    @Test("A second reading of a measurement beneath the first refuses")
    mutating func nestedSecondReadingRefuses() async throws {
        var evening = try definition("body-weight")
        evening.linkId = "evening-weight"
        var reading = try answered("body-weight")
        reading.linkId = "evening-weight"
        try nest(evening, answered: reading, at: .followUpOfAMeasurement)
        try await expectRefusal(.repeatedMeasurement(linkID: "evening-weight", measurement: "body-weight"))
    }
}
