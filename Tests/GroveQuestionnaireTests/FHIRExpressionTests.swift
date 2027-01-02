//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// Covers the SDC expression features: enableWhenExpression, calculatedExpression,
/// variable, launchContext + initialExpression, and targetConstraint.
@Suite
struct FHIRExpressionTests {
    /// Temporal text an expression gives, the style of the question it answers, and the answer it gives there, if any.
    struct TemporalText: Sendable {
        let text: String
        let style: GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style
        let answer: DateComponents?
    }


    static let temporalTexts: [TemporalText] = {
        let clock = DateComponents(hour: 12, minute: 30, second: 0)
        let instant = DateComponents(timeZone: TimeZone(secondsFromGMT: 0), year: 2026, month: 12, day: 3, hour: 12, minute: 30, second: 0)
        return [
            TemporalText(text: "12:30:00.50", style: .timeOnly, answer: clock),
            TemporalText(text: "12:30:00.50", style: .dateOnly, answer: nil),
            TemporalText(text: "12:30:00.50", style: .dateAndTime, answer: nil),
            TemporalText(text: "2026-12-03T12:30:00.50Z", style: .timeOnly, answer: clock),
            TemporalText(text: "2026-12-03T12:30:00.50Z", style: .dateAndTime, answer: instant),
            TemporalText(text: "2026-12-03T12:30:00.50Z", style: .dateOnly, answer: nil),
            TemporalText(text: "2026-12-03T12:30:00Z", style: .dateOnly, answer: instant),
            TemporalText(text: "2026-12-03", style: .timeOnly, answer: nil)
        ]
    }()

    private func fhirPath(_ expression: String) -> ModelsR4.Expression {
        ModelsR4.Expression(
            expression: expression.asFHIRStringPrimitive(),
            language: FHIRPrimitive(ModelsR4.FHIRString("text/fhirpath"))
        )
    }

    private func makeQuestionnaire(items: [ModelsR4.QuestionnaireItem]) -> ModelsR4.Questionnaire {
        var questionnaire = ModelsR4.Questionnaire(status: FHIRPrimitive(PublicationStatus.active))
        questionnaire.language = "en-US"
        questionnaire.url = "https://example.org/fhir/Questionnaire/expressions".asFHIRURIPrimitive()
        questionnaire.version = "1.0.0".asFHIRStringPrimitive()
        questionnaire.item = items
        return questionnaire
    }

    private func weightedChoice(_ linkId: String) -> ModelsR4.QuestionnaireItem {
        func option(_ code: String, _ weight: Double) -> QuestionnaireItemAnswerOption {
            var coding = Coding(
                code: code.asFHIRStringPrimitive(),
                display: code.asFHIRStringPrimitive(),
                system: "https://example.org/scale".asFHIRURIPrimitive()
            )
            coding.extension = [
                Extension(
                url: "http://hl7.org/fhir/StructureDefinition/itemWeight",
                value: .decimal(FHIRPrimitive(FHIRDecimal(Decimal(weight))))
            )
            ]
            return QuestionnaireItemAnswerOption(value: .coding(coding))
        }
        var item = ModelsR4.QuestionnaireItem(linkId: linkId.asFHIRStringPrimitive(), type: .init(.choice))
        item.text = linkId.asFHIRStringPrimitive()
        item.answerOption = [option("not-at-all", 0), option("several-days", 1), option("nearly-every-day", 3)]
        return item
    }

    // MARK: enableWhenExpression

    @Test
    func enableWhenExpressionDrivesEnablement() throws {
        var age = ModelsR4.QuestionnaireItem(linkId: "age".asFHIRStringPrimitive(), type: .init(.integer))
        age.text = "age".asFHIRStringPrimitive()
        var followUp = ModelsR4.QuestionnaireItem(linkId: "adult-only".asFHIRStringPrimitive(), type: .init(.boolean))
        followUp.text = "adult-only".asFHIRStringPrimitive()
        followUp.extension = [
            Extension(
            url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
            value: .expression(fhirPath("%resource.item.where(linkId = 'age').answer.value.first() >= 18"))
        )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [age, followUp]), clock: questionnaireResponseTestClock)
        #expect(questionnaire.expressionEngine != nil)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let target = try #require(questionnaire.sections.flatMap(\.tasks).first { $0.id == "adult-only" })
        #expect(!responses.shouldEnable(task: target), "unanswered source must disable the item")
        responses.responses["age"] = .init(value: .number(21))
        #expect(responses.shouldEnable(task: target))
        responses.responses["age"] = .init(value: .number(15))
        #expect(!responses.shouldEnable(task: target))
    }

    @Test
    func enableWhenExpressionOnATopLevelGroupGatesItsItems() throws {
        var age = ModelsR4.QuestionnaireItem(linkId: "age".asFHIRStringPrimitive(), type: .init(.integer))
        age.text = "age".asFHIRStringPrimitive()
        var intake = ModelsR4.QuestionnaireItem(linkId: "intake".asFHIRStringPrimitive(), type: .init(.group))
        intake.text = "intake".asFHIRStringPrimitive()
        intake.item = [age]
        var consent = ModelsR4.QuestionnaireItem(linkId: "consent".asFHIRStringPrimitive(), type: .init(.boolean))
        consent.text = "consent".asFHIRStringPrimitive()
        var adults = ModelsR4.QuestionnaireItem(linkId: "adults".asFHIRStringPrimitive(), type: .init(.group))
        adults.text = "adults".asFHIRStringPrimitive()
        adults.item = [consent]
        adults.extension = [
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
                value: .expression(fhirPath("%resource.descendants().where(linkId = 'age').answer.value.first() >= 18"))
            )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [intake, adults]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let target = try #require(questionnaire.sections.flatMap(\.tasks).first { $0.id == "consent" })
        #expect(!responses.shouldEnable(task: target), "the group's expression gates the items it holds")
        responses.responses["age"] = .init(value: .number(21))
        #expect(responses.shouldEnable(task: target))
        responses.responses["age"] = .init(value: .number(15))
        #expect(!responses.shouldEnable(task: target))
    }

    /// An `enableWhenExpression` on a nested group gates the items beneath it, as on a top-level group.
    @Test(arguments: [true, false])
    func enableWhenExpressionOnANestedGroupGatesItsItems(outcome: Bool) throws {
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            makeQuestionnaire(items: [nestedGroup(enabledBy: "\(outcome)")]),
            clock: questionnaireResponseTestClock
        )
        let target = try #require(questionnaire.sections.flatMap(\.tasks).first { $0.id == "consent" })
        #expect(target.groupPath.map(\.condition) == [.expression("\(outcome)")])
        #expect(QuestionnaireResponses(questionnaire: questionnaire).shouldEnable(task: target) == outcome)
    }

    /// SDC allows an `enableWhenExpression` only in the absence of `enableWhen`.
    @Test
    func aNestedGroupWithBothKindsOfConditionIsRefused() throws {
        var group = nestedGroup(enabledBy: "true")
        group.item?[1].enableWhen = [
            QuestionnaireItemEnableWhen(
                answer: .boolean(FHIRPrimitive(FHIRBool(true))),
                operator: .init(.exists),
                question: "age".asFHIRStringPrimitive()
            )
        ]
        #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) {
            try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [group]), clock: questionnaireResponseTestClock)
        }
    }

    private func nestedGroup(enabledBy expression: String) -> ModelsR4.QuestionnaireItem {
        func item(_ linkId: String, _ type: QuestionnaireItemType, items: [ModelsR4.QuestionnaireItem] = []) -> ModelsR4.QuestionnaireItem {
            var item = ModelsR4.QuestionnaireItem(linkId: linkId.asFHIRStringPrimitive(), type: .init(type))
            item.text = linkId.asFHIRStringPrimitive()
            item.item = items.isEmpty ? nil : items
            return item
        }
        var adults = item("adults", .group, items: [item("consent", .boolean)])
        adults.extension = [
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
                value: .expression(fhirPath(expression))
            )
        ]
        return item("page", .group, items: [item("age", .integer), adults])
    }

    // MARK: calculatedExpression

    @Test
    func calculatedExpressionComputesScore() throws {
        var total = ModelsR4.QuestionnaireItem(linkId: "total".asFHIRStringPrimitive(), type: .init(.decimal))
        total.text = "total".asFHIRStringPrimitive()
        total.readOnly = FHIRPrimitive(FHIRBool(true))
        total.extension = [
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-calculatedExpression",
                value: .expression(fhirPath("%resource.item.answer.weight().sum()"))
            ),
            Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden",
                value: .boolean(FHIRPrimitive(FHIRBool(true)))
            )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [
            weightedChoice("q1"), weightedChoice("q2"), total
        ]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["q1"] = .init(value: .choice(.init(selectedOptions: ["https://example.org/scale|several-days"])))
        responses.responses["q2"] = .init(value: .choice(.init(selectedOptions: ["https://example.org/scale|nearly-every-day"])))
        #expect(responses.responses["total"].value == .number(4))
        // The hidden score item flows into the emitted response.
        let fhirResponse = try ModelsR4.QuestionnaireResponse(
            responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let totalItem = fhirResponse.item?.first { $0.linkId.value?.string == "total" }
        #expect(totalItem?.answer?.first?.value == .decimal(FHIRPrimitive(FHIRDecimal(4))))
    }

    /// A hidden quantity item can convert another quantity answer: the expression reads the participant's
    /// mmol/L value, and the result is emitted in the calculated item's own unit, which is what extraction reads.
    @Test
    func calculatedQuantityConvertsIntoItsOwnUnit() throws {
        func unitOption(_ code: String, _ display: String) -> Extension {
            Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption",
                value: .coding(Coding(
                    code: code.asFHIRStringPrimitive(),
                    display: display.asFHIRStringPrimitive(),
                    system: "http://unitsofmeasure.org".asFHIRURIPrimitive()
                ))
            )
        }
        var entered = ModelsR4.QuestionnaireItem(linkId: "glucose-entered".asFHIRStringPrimitive(), type: .init(.quantity))
        entered.text = "glucose-entered".asFHIRStringPrimitive()
        entered.extension = [unitOption("mmol/L", "millimole per litre")]
        var converted = ModelsR4.QuestionnaireItem(linkId: "glucose".asFHIRStringPrimitive(), type: .init(.quantity))
        converted.text = "glucose".asFHIRStringPrimitive()
        converted.readOnly = FHIRPrimitive(FHIRBool(true))
        converted.extension = [
            Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden",
                value: .boolean(FHIRPrimitive(FHIRBool(true)))
            ),
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-calculatedExpression",
                value: .expression(fhirPath("%resource.item.where(linkId = 'glucose-entered').answer.value.value * 18.0156"))
            ),
            unitOption("mg/dL", "milligram per deciliter")
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            makeQuestionnaire(items: [entered, converted]),
            clock: questionnaireResponseTestClock
        )
        let task = try #require(questionnaire.sections.flatMap(\.tasks).first { $0.id == "glucose" })
        #expect(task.isHidden)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["glucose-entered"] = .init(value: .number(5.5))
        guard case .number(let milligrams) = responses.responses["glucose"].value else {
            Issue.record("the calculated item must hold a number, got \(responses.responses["glucose"].value)")
            return
        }
        #expect(abs(milligrams - 99.0858) < 0.0001)

        let fhirResponse = try ModelsR4.QuestionnaireResponse(
            responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let enteredItem = fhirResponse.item?.first { $0.linkId.value?.string == "glucose-entered" }
        guard case .quantity(let enteredQuantity)? = enteredItem?.answer?.first?.value else {
            Issue.record("the participant's answer must be emitted as a Quantity")
            return
        }
        #expect(enteredQuantity.code?.value?.string == "mmol/L")
        let convertedItem = fhirResponse.item?.first { $0.linkId.value?.string == "glucose" }
        guard case .quantity(let quantity)? = convertedItem?.answer?.first?.value else {
            Issue.record("the hidden calculated item must be emitted as a Quantity")
            return
        }
        #expect(quantity.code?.value?.string == "mg/dL")
        #expect(quantity.system?.value?.url.absoluteString == "http://unitsofmeasure.org")
        let emitted = try #require(quantity.value?.value?.decimal)
        #expect((emitted - 99.0858).magnitude < 0.0001)

        // Withdrawing the participant's answer withdraws the value calculated from it.
        responses.responses["glucose-entered"] = .init(value: .none)
        #expect(responses.responses["glucose"].value == .none)
    }

    // MARK: variable

    @Test
    func variablesFeedExpressions() throws {
        var flagged = ModelsR4.QuestionnaireItem(linkId: "flagged".asFHIRStringPrimitive(), type: .init(.boolean))
        flagged.text = "flagged".asFHIRStringPrimitive()
        flagged.extension = [
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
                value: .expression(fhirPath("%score >= 2"))
            )
        ]
        var questionnaire = makeQuestionnaire(items: [weightedChoice("q1"), flagged])
        var scoreVariable = fhirPath("%resource.item.answer.weight().sum()")
        scoreVariable.name = FHIRPrimitive(ModelsR4.FHIRString("score"))
        questionnaire.extension = [
            Extension(
            url: "http://hl7.org/fhir/StructureDefinition/variable",
            value: .expression(scoreVariable)
        )
        ]
        let converted = try GroveQuestionnaire.Questionnaire(questionnaire, clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: converted)
        let target = try #require(converted.sections.flatMap(\.tasks).first { $0.id == "flagged" })
        responses.responses["q1"] = .init(value: .choice(.init(selectedOptions: ["https://example.org/scale|several-days"])))
        #expect(!responses.shouldEnable(task: target))
        responses.responses["q1"] = .init(value: .choice(.init(selectedOptions: ["https://example.org/scale|nearly-every-day"])))
        #expect(responses.shouldEnable(task: target))

        let exported = try ModelsR4.Questionnaire(converted)
        guard case .expression(let expression)? = exported.extensions(
            for: "http://hl7.org/fhir/StructureDefinition/variable"
        ).first?.value else {
            Issue.record("Expected the questionnaire variable to survive export")
            return
        }
        #expect(expression.name?.value?.string == "score")
        #expect(expression.expression?.value?.string == "%resource.item.answer.weight().sum()")
    }

    /// An item's variable is visible beneath it but reads the item it is declared on: `%qitem` is that item and
    /// `%context` its answers, not the descendant asking.
    @Test
    func inheritedVariablesReadTheDeclaringItem() throws {
        var first = ModelsR4.QuestionnaireItem(linkId: "g.a".asFHIRStringPrimitive(), type: .init(.boolean))
        first.text = "first".asFHIRStringPrimitive()
        var second = ModelsR4.QuestionnaireItem(linkId: "g.b".asFHIRStringPrimitive(), type: .init(.boolean))
        second.text = "second".asFHIRStringPrimitive()
        second.extension = [
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
                value: .expression(fhirPath("%declaring = 'g' and %firstAnswer"))
            )
        ]
        var group = ModelsR4.QuestionnaireItem(linkId: "g".asFHIRStringPrimitive(), type: .init(.group))
        group.text = "group".asFHIRStringPrimitive()
        group.item = [first, second]
        var declaring = fhirPath("%qitem.linkId")
        declaring.name = FHIRPrimitive(ModelsR4.FHIRString("declaring"))
        var firstAnswer = fhirPath("%context.item.where(linkId = 'g.a').answer.value")
        firstAnswer.name = FHIRPrimitive(ModelsR4.FHIRString("firstAnswer"))
        group.extension = [declaring, firstAnswer].map {
            Extension(url: "http://hl7.org/fhir/StructureDefinition/variable", value: .expression($0))
        }
        let converted = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [group]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: converted)
        let target = try #require(converted.sections.flatMap(\.tasks).first { $0.id == "g.b" })
        responses.responses["g.a"] = .init(value: .bool(false))
        #expect(!responses.shouldEnable(task: target))
        responses.responses["g.a"] = .init(value: .bool(true))
        #expect(responses.shouldEnable(task: target))
        #expect(responses.expressionFailures.isEmpty)
    }

    /// A code string an initial or calculated expression gives selects the option with that code, also where the id of
    /// another option has the same characters: the imported id of code `50%` is `50%25`. With `50%` and `50%25` offered,
    /// `'50%25'` selects `50%25`, the question enabled by it is enabled, and the export writes that code. With only `50%`
    /// offered, the import refuses the initial expression, which names no option, and the calculated one selects nothing.
    /// Calculated values are computed when an answer is written.
    @Test(arguments: [("initial", true), ("initial", false), ("calculated", true), ("calculated", false)])
    func expressionCodeStringsSelectTheOptionWithThatCode(place: String, offersBoth: Bool) throws {
        var pick = ModelsR4.QuestionnaireItem(linkId: "pick".asFHIRStringPrimitive(), type: .init(.choice))
        pick.text = "pick".asFHIRStringPrimitive()
        pick.answerOption = (offersBoth ? ["50%", "50%25"] : ["50%"]).map {
            QuestionnaireItemAnswerOption(value: .coding(Coding(code: $0.asFHIRStringPrimitive())))
        }
        pick.extension = [
            Extension(
                url: place == "initial"
                    ? "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression"
                    : "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-calculatedExpression",
                value: .expression(fhirPath("'50%25'"))
            )
        ]
        if place == "calculated" {
            pick.readOnly = FHIRPrimitive(FHIRBool(true))
        }
        var more = ModelsR4.QuestionnaireItem(linkId: "more".asFHIRStringPrimitive(), type: .init(.string))
        more.text = "more".asFHIRStringPrimitive()
        more.enableWhen = [
            QuestionnaireItemEnableWhen(
                answer: .coding(Coding(code: (offersBoth ? "50%25" : "50%").asFHIRStringPrimitive())),
                operator: FHIRPrimitive(QuestionnaireItemOperator.equal),
                question: "pick".asFHIRStringPrimitive()
            )
        ]
        let reason = #"FHIRPath type mismatch: Cannot express string("50%25") as a response for task 'pick'"#
        var note = ModelsR4.QuestionnaireItem(linkId: "note".asFHIRStringPrimitive(), type: .init(.string))
        note.text = "note".asFHIRStringPrimitive()
        if place == "initial", !offersBoth {
            let error = #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) {
                try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [pick, more, note]), clock: questionnaireResponseTestClock)
            }
            guard case .other(let message)? = error else {
                Issue.record("The import refuses the initial expression")
                return
            }
            #expect(message == "initialExpression on item 'pick' failed: \(reason)")
            return
        }
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            makeQuestionnaire(items: [pick, more, note]),
            clock: questionnaireResponseTestClock
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["note"] = .init(value: .string("Written"))
        let moreTask = try #require(questionnaire.allTasks.first { $0.id == "more" })
        let written = try ModelsR4.QuestionnaireResponse(
            responses,
            status: .inProgress,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let answers = written.item?.first { $0.linkId.value?.string == "pick" }?.answer
        if offersBoth {
            #expect(responses.responses["pick"].value == .choice(.init(selectedOptions: ["50%2525"])))
            #expect(responses.shouldEnable(task: moreTask))
            #expect(answers?.count == 1)
            guard case .coding(let coding)? = answers?.first?.value else {
                Issue.record("The selection is written as a coding")
                return
            }
            #expect(coding.system == nil)
            #expect(coding.code?.value?.string == "50%25")
        } else {
            // The calculation ran, found no option with the code and left the answer empty.
            #expect(responses.responses["pick"].value == .none)
            #expect(responses.expressionFailures == [.init(taskId: "pick", expression: "'50%25'", reason: reason)])
            #expect(!responses.shouldEnable(task: moreTask))
            #expect(responses.firstUndecidedItem() == nil)
            #expect(answers == nil)
        }
    }

    /// A code string an expression gives counts codes only: beside a code `50%` without a system, whose imported id is
    /// `50%25`, the string `'50%25'` selects the one option with that code, in `urn:s`. Two options in different systems
    /// with that code make it ambiguous: the import refuses the initial expression, and the calculation selects nothing.
    @Test(arguments: [("initial", false), ("initial", true), ("calculated", false), ("calculated", true)])
    func expressionCodeStringsCountCodesAcrossSystems(place: String, isShared: Bool) throws {
        var pick = ModelsR4.QuestionnaireItem(linkId: "pick".asFHIRStringPrimitive(), type: .init(.choice))
        pick.text = "pick".asFHIRStringPrimitive()
        let codings = isShared
            ? [Coding(code: "50%25", system: "urn:s"), Coding(code: "50%25", system: "urn:t")]
            : [Coding(code: "50%"), Coding(code: "50%25", system: "urn:s")]
        pick.answerOption = codings.map { QuestionnaireItemAnswerOption(value: .coding($0)) }
        pick.extension = [
            Extension(
                url: place == "initial"
                    ? "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression"
                    : "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-calculatedExpression",
                value: .expression(fhirPath("'50%25'"))
            )
        ]
        if place == "calculated" {
            pick.readOnly = FHIRPrimitive(FHIRBool(true))
        }
        var more = ModelsR4.QuestionnaireItem(linkId: "more".asFHIRStringPrimitive(), type: .init(.string))
        more.text = "more".asFHIRStringPrimitive()
        more.enableWhen = [
            QuestionnaireItemEnableWhen(
                answer: .coding(Coding(code: "50%25", system: "urn:s")),
                operator: FHIRPrimitive(QuestionnaireItemOperator.equal),
                question: "pick".asFHIRStringPrimitive()
            )
        ]
        var note = ModelsR4.QuestionnaireItem(linkId: "note".asFHIRStringPrimitive(), type: .init(.string))
        note.text = "note".asFHIRStringPrimitive()
        let ambiguity = "Code-only choice '50%25' is ambiguous across options: urn:s|50%2525, urn:t|50%2525."
        if place == "initial", isShared {
            let error = #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) {
                try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [pick, more, note]), clock: questionnaireResponseTestClock)
            }
            guard case .other(let message)? = error else {
                Issue.record("The import refuses the initial expression")
                return
            }
            #expect(message.hasPrefix("initialExpression on item 'pick' failed: "))
            #expect(message.contains(ambiguity))
            return
        }
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [pick, more, note]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["note"] = .init(value: .string("Written"))
        let moreTask = try #require(questionnaire.allTasks.first { $0.id == "more" })
        let written = try ModelsR4.QuestionnaireResponse(
            responses,
            status: .inProgress,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let answers = written.item?.first { $0.linkId.value?.string == "pick" }?.answer
        if isShared {
            #expect(responses.responses["pick"].value == .none)
            #expect(responses.expressionFailures.count == 1)
            #expect(responses.expressionFailures.first?.taskId == "pick")
            #expect(responses.expressionFailures.first?.expression == "'50%25'")
            #expect(responses.expressionFailures.first?.reason.contains(ambiguity) == true)
            #expect(responses.evaluateEnablement().states == [.enabled, .disabled, .enabled])
            #expect(responses.firstUndecidedItem() == nil)
            #expect(answers == nil)
        } else {
            #expect(responses.responses["pick"].value == .choice(.init(selectedOptions: ["urn:s|50%2525"])))
            #expect(responses.expressionFailures.isEmpty)
            #expect(responses.shouldEnable(task: moreTask))
            #expect(answers?.count == 1)
            guard case .coding(let coding)? = answers?.first?.value else {
                Issue.record("The selection is written as a coding")
                return
            }
            #expect(coding.system?.value?.url.absoluteString == "urn:s")
            #expect(coding.code?.value?.string == "50%25")
        }
    }

    /// A code string an expression gives names no option when two options with different ids have that coding, with or
    /// without a system, whatever their order; one answer listed twice with the same id is its first listing.
    @Test(arguments: ["urn:s", ""], [["a", "b"], ["b", "a"], ["a", "a"]])
    func anExpressionCodeOfTwoOptionsIsAmbiguous(system: String, ids: [String]) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let selected: Set<String> = ids[0] == ids[1] ? [ids[0]] : []
        let coding = Task.Kind.ChoiceConfig.Option.FHIRCoding(system: system.isEmpty ? nil : URL(string: system), code: "red")
        let form = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    Task(
                        id: "pick",
                        title: "Pick",
                        kind: .choice(.init(
                            options: ids.map { Task.Kind.ChoiceConfig.Option(id: $0, title: "Option", fhirCoding: coding) },
                            allowsMultipleSelection: false
                        )),
                        calculatedExpression: "'red'"
                    ),
                    Task(id: "note", title: "Note", kind: .freeText(.init()), isOptional: true),
                    Task(id: "more", title: "More", kind: .boolean, enabledCondition: .hasResponse(taskId: "pick"))
                ])
            ]
        )
        let questionnaire = try form.withExpressionEngine(clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["note"] = .init(value: .string("Written"))
        let expected: QuestionnaireResponses.Response.Value = selected.isEmpty ? .none : .choice(.init(selectedOptions: selected))
        #expect(responses.responses["pick"].value == expected)
        let failures = responses.expressionFailures
        #expect(failures.map(\.taskId) == (selected.isEmpty ? ["pick"] : []))
        #expect(failures.map(\.expression) == (selected.isEmpty ? ["'red'"] : []))
        if selected.isEmpty {
            #expect(failures.first?.reason.contains("Code-only choice 'red' is ambiguous across options: a, b.") == true)
        }
        let moreState: EnablementEvaluation.State = selected.isEmpty ? .disabled : .enabled
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled, moreState])
    }

    /// A coding without a system that an expression gives is ambiguous between two options with different ids and that
    /// coding, whatever their order; one answer listed twice with the same id is its first listing.
    @Test(arguments: [["a", "b"], ["b", "a"], ["a", "a"]])
    func anExpressionCodingOfTwoOptionsIsAmbiguous(ids: [String]) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let coding = Task.Kind.ChoiceConfig.Option.FHIRCoding(system: nil, code: "red")
        let form = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    Task(
                        id: "seed",
                        title: "Seed",
                        kind: .choice(.init(options: [.init(id: "seed-red", title: "Red", fhirCoding: coding)], allowsMultipleSelection: false))
                    ),
                    Task(
                        id: "pick",
                        title: "Pick",
                        kind: .choice(.init(
                            options: ids.map { Task.Kind.ChoiceConfig.Option(id: $0, title: "Option", fhirCoding: coding) },
                            allowsMultipleSelection: false
                        )),
                        calculatedExpression: "%resource.item.where(linkId = 'seed').answer.value"
                    ),
                    Task(id: "more", title: "More", kind: .boolean, enabledCondition: .hasResponse(taskId: "pick"))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: try form.withExpressionEngine(clock: questionnaireResponseTestClock))
        responses.responses["seed"] = .init(value: .choice(.init(selectedOptions: ["seed-red"])))
        let isAmbiguous = ids[0] != ids[1]
        let expected: QuestionnaireResponses.Response.Value = isAmbiguous ? .none : .choice(.init(selectedOptions: ["a"]))
        #expect(responses.responses["pick"].value == expected)
        #expect(responses.expressionFailures.map(\.taskId) == (isAmbiguous ? ["pick"] : []))
        if isAmbiguous {
            #expect(responses.expressionFailures.first?.reason.contains("Code-only choice 'red' is ambiguous across options: a, b.") == true)
        }
        let moreState: EnablementEvaluation.State = isAmbiguous ? .disabled : .enabled
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled, moreState])
    }

    /// A time question takes the clock of a time or of a dateTime an initial or calculated expression gives as text, with
    /// the digits of its fraction. A date question takes no bare time, and a date-only question no fraction of a second:
    /// the import refuses such an initial expression, and such a calculated one answers nothing.
    @Test(arguments: temporalTexts, [false, true])
    func anExpressionTemporalTextAnswersQuestionsThatHoldIt(_ temporal: TemporalText, isInitial: Bool) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let text = temporal.text
        let expected: QuestionnaireResponses.Response.Value? = temporal.answer.map { .date($0, secondFraction: text.contains(".") ? "50" : "") }
        if isInitial {
            let type: QuestionnaireItemType = switch temporal.style {
            case .dateOnly: .date
            case .timeOnly: .time
            case .dateAndTime: .dateTime
            }
            var item = ModelsR4.QuestionnaireItem(linkId: "at".asFHIRStringPrimitive(), type: .init(type))
            item.text = "at".asFHIRStringPrimitive()
            item.extension = [
                Extension(
                    url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression",
                    value: .expression(fhirPath("'\(text)'"))
                )
            ]
            guard let expected else {
                let error = #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) {
                    try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [item]), clock: questionnaireResponseTestClock)
                }
                guard case .other(let message)? = error else {
                    Issue.record("The import refuses the initial expression")
                    return
                }
                #expect(message.hasPrefix("initialExpression on item 'at' failed: "))
                return
            }
            let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [item]), clock: questionnaireResponseTestClock)
            #expect(questionnaire.allTasks.first?.initialValue == expected)
            return
        }
        let form = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    Task(id: "at", title: "At", kind: .dateTime(.init(style: temporal.style)), calculatedExpression: "'\(text)'"),
                    Task(id: "note", title: "Note", kind: .freeText(.init()), isOptional: true),
                    Task(id: "more", title: "More", kind: .boolean, enabledCondition: .hasResponse(taskId: "at"))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: try form.withExpressionEngine(clock: questionnaireResponseTestClock))
        responses.responses["note"] = .init(value: .string("Written"))
        #expect(responses.responses["at"].value == (expected ?? .none))
        #expect(responses.expressionFailures.map(\.taskId) == (expected == nil ? ["at"] : []))
        if expected == nil {
            #expect(responses.expressionFailures.first?.expression == "'\(text)'")
            #expect(responses.expressionFailures.first?.reason.contains("as a response for task 'at'") == true)
        }
        let moreState: EnablementEvaluation.State = expected == nil ? .disabled : .enabled
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled, moreState])
    }

    /// A dateTime an initial expression copies from another item's initial value keeps its text as written, the digits of
    /// its fraction and its offset, so a condition on that text is met.
    @Test
    func anExpressionCopiesADateTimeAsWritten() throws {
        let written = "2026-12-03T09:30:00.000+09:00"
        var seed = ModelsR4.QuestionnaireItem(linkId: "seed".asFHIRStringPrimitive(), type: .init(.dateTime))
        seed.text = "seed".asFHIRStringPrimitive()
        seed.initial = [QuestionnaireItemInitial(value: .dateTime(FHIRPrimitive(try DateTime(written))))]
        var copy = ModelsR4.QuestionnaireItem(linkId: "copy".asFHIRStringPrimitive(), type: .init(.dateTime))
        copy.text = "copy".asFHIRStringPrimitive()
        copy.extension = [
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression",
                value: .expression(fhirPath("%questionnaire.item.where(linkId = 'seed').initial.value"))
            )
        ]
        var check = ModelsR4.QuestionnaireItem(linkId: "check".asFHIRStringPrimitive(), type: .init(.boolean))
        check.text = "check".asFHIRStringPrimitive()
        check.enableWhen = [
            QuestionnaireItemEnableWhen(
                answer: .dateTime(FHIRPrimitive(try DateTime(written))),
                operator: FHIRPrimitive(QuestionnaireItemOperator.equal),
                question: "copy".asFHIRStringPrimitive()
            )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [seed, copy, check]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let components = DateComponents(timeZone: TimeZone(secondsFromGMT: 9 * 3_600), year: 2026, month: 12, day: 3, hour: 9, minute: 30, second: 0)
        #expect(responses.responses["copy"].value == .date(components, secondFraction: "000"))
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled, .enabled])
    }

    /// A date an initial expression gives as text is read as answers in FHIR JSON are: a day the calendar does not have,
    /// 2026-02-29, is refused with the expression's item, and 2024-02-29 is the answer.
    @Test
    func anExpressionGivesNoDayTheCalendarLacks() throws {
        func questionnaire(_ text: String) throws -> GroveQuestionnaire.Questionnaire {
            var day = ModelsR4.QuestionnaireItem(linkId: "day".asFHIRStringPrimitive(), type: .init(.date))
            day.text = "day".asFHIRStringPrimitive()
            day.extension = [
                Extension(
                    url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression",
                    value: .expression(fhirPath("'\(text)'"))
                )
            ]
            return try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [day]), clock: questionnaireResponseTestClock)
        }
        let error = #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) { try questionnaire("2026-02-29") }
        #expect(error?.errorDescription?.hasPrefix("initialExpression on item 'day' failed") == true)
        #expect(error?.errorDescription?.contains("Cannot express string(\"2026-02-29\") as a response for task 'day'") == true)
        let responses = QuestionnaireResponses(questionnaire: try questionnaire("2024-02-29"))
        #expect(responses.responses["day"].value == .date(DateComponents(year: 2024, month: 2, day: 29)))
    }

    // MARK: launchContext + initialExpression

    @Test
    func initialExpressionPopulatesFromLaunchContext() throws {
        var name = ModelsR4.QuestionnaireItem(linkId: "name".asFHIRStringPrimitive(), type: .init(.string))
        name.text = "name".asFHIRStringPrimitive()
        name.extension = [
            Extension(
            url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression",
            value: .expression(fhirPath("%patient.name.first().given.first()"))
        )
        ]
        var patient = Patient()
        patient.name = [HumanName(family: "Lovelace".asFHIRStringPrimitive(), given: ["Ada".asFHIRStringPrimitive()])]
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            makeQuestionnaire(items: [name]),
            clock: questionnaireResponseTestClock,
            using: .init(launchContext: ["patient": ResourceProxy(with: patient)])
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(responses.responses["name"].value == .string("Ada"))

        let exported = try ModelsR4.Questionnaire(questionnaire)
        let exportedName = try #require(exported.item?.first)
        guard case .expression(let expression)? = exportedName.extensions(
            for: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression"
        ).first?.value else {
            Issue.record("Expected initialExpression to survive export")
            return
        }
        #expect(expression.expression?.value?.string == "%patient.name.first().given.first()")
        #expect(exportedName.initial == nil, "an evaluated initialExpression must not become a static initial value")
    }

    @Test
    func clockSensitiveExportsAreByteStable() throws {
        var capturedAt = ModelsR4.QuestionnaireItem(
            linkId: "captured-at".asFHIRStringPrimitive(),
            type: .init(.dateTime)
        )
        capturedAt.text = "Captured at".asFHIRStringPrimitive()
        capturedAt.readOnly = FHIRPrimitive(FHIRBool(true))
        capturedAt.extension = [
            Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression",
                value: .expression(fhirPath("now()"))
            )
        ]

        let source = makeQuestionnaire(items: [capturedAt])
        let instant = Date(timeIntervalSince1970: 1_700_000_000.125)
        let authored = Date(timeIntervalSince1970: 1_700_000_100)
        let identifier = Identifier(
            system: "https://example.org/fhir/NamingSystem/questionnaire-responses".asFHIRURIPrimitive(),
            value: "clock-sensitive-export".asFHIRStringPrimitive()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        func encodedResponse(evaluatedAt instant: Date) throws -> Data {
            let questionnaire = try GroveQuestionnaire.Questionnaire(
                source,
                clock: .fixed(at: instant, in: questionnaireResponseTestTimeZone)
            )
            let responses = QuestionnaireResponses(questionnaire: questionnaire)
            let response = try ModelsR4.QuestionnaireResponse(
                responses,
                identifier: identifier,
                renderedIn: questionnaireResponseTestLocale,
                authored: authored,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
            return try encoder.encode(response)
        }

        let first = try encodedResponse(evaluatedAt: instant)
        let second = try encodedResponse(evaluatedAt: instant)
        let later = try encodedResponse(evaluatedAt: instant.addingTimeInterval(60))

        #expect(first == second)
        #expect(first != later)
    }

    // MARK: targetConstraint

    @Test
    func targetConstraintValidatesWithAuthoredMessage() throws {
        var count = ModelsR4.QuestionnaireItem(linkId: "drinks".asFHIRStringPrimitive(), type: .init(.integer))
        count.text = "drinks".asFHIRStringPrimitive()
        var constraint = Extension(url: "http://hl7.org/fhir/StructureDefinition/targetConstraint")
        constraint.extension = [
            Extension(url: "expression", value: .expression(fhirPath(
                "%resource.item.where(linkId = 'drinks').answer.value.first() <= 50"
            ))),
            Extension(url: "human", value: .string(FHIRPrimitive(ModelsR4.FHIRString("Please enter a plausible number of drinks per week."))))
        ]
        count.extension = [constraint]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [count]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let task = try #require(questionnaire.sections.flatMap(\.tasks).first)
        responses.responses["drinks"] = .init(value: .number(12))
        #expect(responses.validateResponse(for: task).isOk)
        responses.responses["drinks"] = .init(value: .number(400))
        guard case .invalid(let message) = responses.validateResponse(for: task) else {
            Issue.record("Expected the constraint to reject the value")
            return
        }
        #expect(String(localized: message).contains("plausible number"))
    }

    // MARK: Runtime failures

    @Test
    func failingExpressionsAreRecordedRatherThanReadAsFalse() throws {
        var flagged = ModelsR4.QuestionnaireItem(linkId: "flagged".asFHIRStringPrimitive(), type: .init(.boolean))
        flagged.text = "flagged".asFHIRStringPrimitive()
        flagged.extension = [
            Extension(
            url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
            value: .expression(fhirPath("%resource.item.notAFunction()"))
        )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [flagged]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let task = try #require(questionnaire.sections.flatMap(\.tasks).first)
        // The item still disappears — but the reason is recoverable rather than lost.
        #expect(!responses.shouldEnable(task: task))
        let failure = try #require(responses.expressionFailures.first)
        #expect(failure.taskId == "flagged")
        #expect(failure.expression == "%resource.item.notAFunction()")
        _ = responses.shouldEnable(task: task)
        #expect(responses.expressionFailures.count == 1, "each failing expression is recorded once")
    }

    @Test
    func failingConstraintsAreRecordedAndLeaveTheAnswerValid() throws {
        var count = ModelsR4.QuestionnaireItem(linkId: "drinks".asFHIRStringPrimitive(), type: .init(.integer))
        count.text = "drinks".asFHIRStringPrimitive()
        var constraint = Extension(url: "http://hl7.org/fhir/StructureDefinition/targetConstraint")
        constraint.extension = [
            Extension(url: "expression", value: .expression(fhirPath("$this.notAFunction()"))),
            Extension(url: "human", value: .string(FHIRPrimitive(ModelsR4.FHIRString("Unreachable."))))
        ]
        count.extension = [constraint]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [count]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let task = try #require(questionnaire.sections.flatMap(\.tasks).first)
        responses.responses["drinks"] = .init(value: .number(12))
        // A rule that cannot be evaluated proves nothing, so the answer stands.
        #expect(responses.validateResponse(for: task).isOk)
        #expect(responses.expressionFailures.map(\.expression) == ["$this.notAFunction()"])
    }

    // MARK: Language guard

    @Test
    func nonFHIRPathExpressionLanguageIsRejected() throws {
        var item = ModelsR4.QuestionnaireItem(linkId: "q1".asFHIRStringPrimitive(), type: .init(.boolean))
        item.text = "q1".asFHIRStringPrimitive()
        item.extension = [
            Extension(
            url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
            value: .expression(ModelsR4.Expression(
                expression: "AgeInYears() >= 18".asFHIRStringPrimitive(),
                language: FHIRPrimitive(ModelsR4.FHIRString("text/cql"))
            ))
        )
        ]
        #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) {
            try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [item]), clock: questionnaireResponseTestClock)
        }
    }
}
