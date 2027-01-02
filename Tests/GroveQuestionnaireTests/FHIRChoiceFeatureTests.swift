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


/// Covers the choice/ValueSet/itemControl features: presentations, orientation,
/// selection bounds, openLabel, optionPrefix, external ValueSets, unit options,
/// and help display items.
@Suite
struct FHIRChoiceFeatureTests {
    private func makeQuestionnaire(items: [ModelsR4.QuestionnaireItem]) -> ModelsR4.Questionnaire {
        var questionnaire = ModelsR4.Questionnaire(status: FHIRPrimitive(PublicationStatus.active))
        questionnaire.language = "en-US"
        questionnaire.url = "https://example.org/fhir/Questionnaire/choice-features".asFHIRURIPrimitive()
        questionnaire.version = "1.0.0".asFHIRStringPrimitive()
        questionnaire.item = items
        return questionnaire
    }

    private func option(_ code: String) -> QuestionnaireItemAnswerOption {
        QuestionnaireItemAnswerOption(value: .coding(Coding(
            code: code.asFHIRStringPrimitive(),
            display: code.asFHIRStringPrimitive(),
            system: "https://example.org/opts".asFHIRURIPrimitive()
        )))
    }

    private func itemControl(_ code: String) -> Extension {
        Extension(
            url: "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl",
            value: .codeableConcept(CodeableConcept(coding: [
                Coding(
                code: code.asFHIRStringPrimitive(),
                system: "http://hl7.org/fhir/questionnaire-item-control".asFHIRURIPrimitive()
            )
            ]))
        )
    }

    private func choiceConfig(of questionnaire: GroveQuestionnaire.Questionnaire, taskId: String = "c1") throws -> GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig {
        let task = try #require(questionnaire.sections.flatMap(\.tasks).first { $0.id == taskId })
        guard case .choice(let config) = task.kind.variant else {
            throw NSError(domain: "test", code: 1)
        }
        return config
    }

    // MARK: Presentations & Orientation

    @Test
    func dropDownAndAutocompleteControlsAreParsed() throws {
        var dropDown = ModelsR4.QuestionnaireItem(linkId: "c1".asFHIRStringPrimitive(), type: .init(.choice))
        dropDown.text = "pick".asFHIRStringPrimitive()
        dropDown.answerOption = [option("a"), option("b")]
        dropDown.extension = [itemControl("drop-down")]
        var autocomplete = ModelsR4.QuestionnaireItem(linkId: "c2".asFHIRStringPrimitive(), type: .init(.choice))
        autocomplete.text = "search".asFHIRStringPrimitive()
        autocomplete.answerOption = [option("x")]
        autocomplete.extension = [itemControl("autocomplete")]

        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [dropDown, autocomplete]), clock: questionnaireResponseTestClock)
        #expect(try choiceConfig(of: questionnaire, taskId: "c1").presentation == .dropDown)
        #expect(try choiceConfig(of: questionnaire, taskId: "c2").presentation == .autocomplete)
    }

    @Test
    func choiceOrientationIsParsed() throws {
        var choice = ModelsR4.QuestionnaireItem(linkId: "c1".asFHIRStringPrimitive(), type: .init(.choice))
        choice.text = "likert".asFHIRStringPrimitive()
        choice.answerOption = [option("1"), option("2")]
        choice.extension = [
            Extension(
            url: "http://hl7.org/fhir/StructureDefinition/questionnaire-choiceOrientation",
            value: .code(FHIRPrimitive(ModelsR4.FHIRString("horizontal")))
        )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice]), clock: questionnaireResponseTestClock)
        #expect(try choiceConfig(of: questionnaire).orientation == .horizontal)
    }

    // MARK: Selection Bounds

    @Test
    func selectionCountBoundsAreEnforced() throws {
        var choice = ModelsR4.QuestionnaireItem(linkId: "c1".asFHIRStringPrimitive(), type: .init(.choice))
        choice.text = "pick up to two".asFHIRStringPrimitive()
        choice.repeats = FHIRPrimitive(FHIRBool(true))
        choice.answerOption = [option("a"), option("b"), option("c")]
        choice.extension = [
            Extension(
            url: "http://hl7.org/fhir/StructureDefinition/questionnaire-maxOccurs",
            value: .integer(FHIRPrimitive(FHIRInteger(2)))
        )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice]), clock: questionnaireResponseTestClock)
        #expect(try choiceConfig(of: questionnaire).maxSelections == 2)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let task = try #require(questionnaire.sections.flatMap(\.tasks).first)
        responses.responses["c1"] = .init(value: .choice(.init(selectedOptions: [
            "https://example.org/opts|a", "https://example.org/opts|b", "https://example.org/opts|c"
        ])))
        #expect(responses.validateResponse(for: task).isInvalid)
        responses.responses["c1"] = .init(value: .choice(.init(selectedOptions: [
            "https://example.org/opts|a", "https://example.org/opts|b"
        ])))
        #expect(responses.validateResponse(for: task).isOk)
    }

    // MARK: openLabel & optionPrefix

    @Test
    func openLabelAndOptionPrefixAreParsed() throws {
        var openOption = option("listed")
        openOption.extension = [
            Extension(
            url: "http://hl7.org/fhir/StructureDefinition/questionnaire-optionPrefix",
            value: .string(FHIRPrimitive(ModelsR4.FHIRString("A.")))
        )
        ]
        var choice = ModelsR4.QuestionnaireItem(linkId: "c1".asFHIRStringPrimitive(), type: .init(.openChoice))
        choice.text = "pick".asFHIRStringPrimitive()
        choice.answerOption = [openOption]
        choice.extension = [
            Extension(
            url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-openLabel",
            value: .string(FHIRPrimitive(ModelsR4.FHIRString("Something else")))
        )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice]), clock: questionnaireResponseTestClock)
        let config = try choiceConfig(of: questionnaire)
        #expect(config.freeTextOtherOptionLabel == "Something else")
        #expect(config.options.first?.title == "A. listed")
    }

    // MARK: External ValueSets

    @Test
    func externalValueSetResolvesThroughRegistry() throws {
        var expansion = ValueSetExpansion(timestamp: FHIRPrimitive(try DateTime(date: .now)))
        expansion.contains = [
            {
                var entry = ValueSetExpansionContains()
                entry.system = "https://example.org/external".asFHIRURIPrimitive()
                entry.code = "e1".asFHIRStringPrimitive()
                entry.display = "External One".asFHIRStringPrimitive()
                return entry
            }()
        ]
        var externalValueSet = ValueSet(status: FHIRPrimitive(PublicationStatus.active))
        externalValueSet.expansion = expansion
        let valueSet = externalValueSet

        var choice = ModelsR4.QuestionnaireItem(linkId: "c1".asFHIRStringPrimitive(), type: .init(.choice))
        choice.text = "pick".asFHIRStringPrimitive()
        choice.answerValueSet = "https://example.org/fhir/ValueSet/external".asFHIRCanonicalPrimitive()

        let questionnaire = try GroveQuestionnaire.Questionnaire(
            makeQuestionnaire(items: [choice]),
            clock: questionnaireResponseTestClock,
            using: .init(resolveValueSet: { url in
                url.absoluteString == "https://example.org/fhir/ValueSet/external" ? valueSet : nil
            })
        )
        let config = try choiceConfig(of: questionnaire)
        #expect(config.options.map(\.id) == ["https://example.org/external|e1"])
        #expect(config.options.first?.title == "External One")

        // Without a resolver the conversion fails loudly instead of dropping options.
        #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) {
            try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice]), clock: questionnaireResponseTestClock)
        }
    }

    /// Two answer options that would have the same id, a code with a system and its `system|code` token as a code without
    /// one, are refused: a selection could name neither, so the enablement and the export could read the wrong one.
    @Test
    func answerOptionsWithTheSameIdAreRefused() throws {
        var choice = ModelsR4.QuestionnaireItem(linkId: "c1", type: FHIRPrimitive(QuestionnaireItemType.choice))
        var token = QuestionnaireItemAnswerOption(value: .coding(Coding(code: "https://example.org/opts|red".asFHIRStringPrimitive())))
        token.initialSelected = true
        choice.answerOption = [option("red"), token]
        let error = #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) {
            try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice]), clock: questionnaireResponseTestClock)
        }
        #expect(error?.localizedDescription.contains("Two answer options of item 'c1' have the id 'https://example.org/opts|red'") == true)
        // The same answer listed twice is kept, and selected by its first option, which the export writes once.
        let second = QuestionnaireItemAnswerOption(value: .coding(Coding(
            code: "red".asFHIRStringPrimitive(),
            display: "Rouge".asFHIRStringPrimitive(),
            system: "https://example.org/opts".asFHIRURIPrimitive()
        )))
        choice.answerOption = [option("red"), option("blue"), second]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice]), clock: questionnaireResponseTestClock)
        let options = try choiceConfig(of: questionnaire).options
        #expect(options.map(\.id) == ["https://example.org/opts|red", "https://example.org/opts|blue", "https://example.org/opts|red"])
        #expect(options.map(\.title.base) == ["red", "blue", "Rouge"])
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["c1"] = .init(value: .choice(.init(selectedOptions: ["https://example.org/opts|red"])))
        let exported = try ModelsR4.QuestionnaireResponse(
            responses,
            status: .completed,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        #expect(exported.item?.map(\.linkId.value?.string) == ["c1"])
        let codings = (exported.item?.first?.answer ?? []).map { answer -> [String?] in
            guard case .coding(let coding) = answer.value else {
                return []
            }
            return [coding.system?.value?.url.absoluteString, coding.code?.value?.string, coding.display?.value?.string]
        }
        #expect(codings == [["https://example.org/opts", "red", "red"]])
    }

    /// Answer texts that differ only in their Unicode normalization are different answers: their options have different
    /// ids, written in ASCII, so a selection holds each apart, and each exports its own text.
    @Test
    func answersInAnotherNormalizationAreDifferentOptions() throws {
        var choice = ModelsR4.QuestionnaireItem(linkId: "c1", type: FHIRPrimitive(QuestionnaireItemType.choice))
        choice.repeats = true
        choice.answerOption = ["caf\u{e9}", "cafe\u{301}", "100%"].map { QuestionnaireItemAnswerOption(value: .string($0.asFHIRStringPrimitive())) }
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice]), clock: questionnaireResponseTestClock)
        let ids = try choiceConfig(of: questionnaire).options.map(\.id)
        #expect(ids == ["string|caf%C3%A9", "string|cafe%CC%81", "string|100%25"])
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["c1"] = .init(value: .choice(.init(selectedOptions: Set(ids.prefix(2)))))
        #expect(responses.responses["c1"].value.choiceValue.selectedOptions.count == 2)
        let exported = try ModelsR4.QuestionnaireResponse(
            responses,
            status: .completed,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let answers = (exported.item?.first?.answer ?? []).map { answer -> [UInt8] in
            if case .string(let text) = answer.value { Array((text.value?.string ?? "").utf8) } else { [] }
        }
        #expect(answers == [Array("caf\u{e9}".utf8), Array("cafe\u{301}".utf8)])
    }

    /// Codings without a system whose codes differ only in their Unicode normalization are different options, with ids
    /// written in ASCII, as FHIR allows such codings, in either order: the one marked as initially selected starts
    /// selected, a condition on one is decided and holds only for it, and the questionnaire and a completed response export
    /// each code as written, without a system.
    @Test(arguments: [false, true])
    func systemlessCodesInAnotherNormalizationAreDifferentOptions(isReversed: Bool) throws {
        let decomposed = "cafe\u{301}"
        let codes = isReversed ? ["plain", decomposed, "caf\u{e9}"] : ["caf\u{e9}", decomposed, "plain"]
        var choice = ModelsR4.QuestionnaireItem(linkId: "c1", type: FHIRPrimitive(QuestionnaireItemType.choice))
        choice.answerOption = codes.map { code in
            var option = QuestionnaireItemAnswerOption(value: .coding(Coding(code: code.asFHIRStringPrimitive())))
            if code.utf8.elementsEqual(decomposed.utf8) {
                option.initialSelected = FHIRPrimitive(FHIRBool(true))
            }
            return option
        }
        var gated = ModelsR4.QuestionnaireItem(linkId: "gated", type: FHIRPrimitive(QuestionnaireItemType.string))
        gated.enableWhen = [
            QuestionnaireItemEnableWhen(
                answer: .coding(Coding(code: decomposed.asFHIRStringPrimitive())),
                operator: FHIRPrimitive(QuestionnaireItemOperator.equal),
                question: "c1"
            )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [choice, gated]), clock: questionnaireResponseTestClock)
        let options = try choiceConfig(of: questionnaire).options
        #expect(options.map(\.id) == codes.map(GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option.token))
        #expect(Set(options.map(\.id)) == ["caf%C3%A9", "cafe%CC%81", "plain"])
        #expect(options.map { $0.fhirCoding.map { Array($0.code.utf8) } } == codes.map { Array($0.utf8) })
        #expect(options.allSatisfy { $0.fhirCoding != nil && $0.fhirCoding?.system == nil })
        #expect(QuestionnaireResponses(questionnaire: questionnaire).responses["c1"].value.choiceValue.selectedOptions == ["cafe%CC%81"])
        for (option, code) in zip(options, codes) {
            let responses = QuestionnaireResponses(questionnaire: questionnaire)
            responses.responses["c1"] = .init(value: .choice(.init(selectedOptions: [option.id])))
            let evaluation = responses.evaluateEnablement()
            let occurrence = try #require(evaluation.lookup[.init(path: .init(), taskId: "gated")])
            #expect(evaluation.states[occurrence] == (code.utf8.elementsEqual(decomposed.utf8) ? .enabled : .disabled), "\(option.id)")
            #expect(responses.firstUndecidedItem() == nil)
            let exported = try ModelsR4.QuestionnaireResponse(
                responses,
                status: .completed,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
            let answer = try #require(exported.item?.first { $0.linkId.value?.string == "c1" }?.answer?.first)
            guard case .coding(let coding) = answer.value else {
                Issue.record("The answer is a coding")
                continue
            }
            #expect(coding.system == nil)
            #expect(coding.code?.value?.string.utf8.elementsEqual(code.utf8) == true)
        }
        let fhir = try ModelsR4.Questionnaire(questionnaire)
        let item = try #require(fhir.item?.first { $0.linkId.value?.string == "c1" })
        let written = (item.answerOption ?? []).map { option -> [UInt8] in
            guard case .coding(let coding) = option.value, coding.system == nil else {
                return []
            }
            return Array((coding.code?.value?.string ?? "").utf8)
        }
        #expect(written == codes.map { Array($0.utf8) })
        #expect(item.answerOption?.map { $0.initialSelected?.value?.bool == true } == codes.map { $0.utf8.elementsEqual(decomposed.utf8) })
        let condition = try #require(fhir.item?.first { $0.linkId.value?.string == "gated" }?.enableWhen?.first)
        guard case .coding(let expected) = condition.answer else {
            Issue.record("The condition compares a coding")
            return
        }
        #expect(expected.system == nil)
        #expect(expected.code?.value?.string.utf8.elementsEqual(decomposed.utf8) == true)
        let reimported = try GroveQuestionnaire.Questionnaire(fhir, clock: questionnaireResponseTestClock)
        #expect(try choiceConfig(of: reimported).options == options)
    }

    /// One answer listed twice is one option also for a selection by its code, in a resumed draft: the form enables the
    /// follow-up beneath the first option and keeps its answer, and the export writes the first option's coding once, with
    /// its display and the follow-up answer. A code of two different options stays ambiguous for both.
    @Test
    func aCodeOfOneAnswerListedTwiceSelectsItsFirstOption() throws {
        typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option
        func responses(_ options: [(system: String, title: String)]) throws -> QuestionnaireResponses {
            let questionnaire = GroveQuestionnaire.Questionnaire(
                metadata: .init(
                    id: "https://example.org/fhir/Questionnaire/twice",
                    url: URL(string: "https://example.org/fhir/Questionnaire/twice"),
                    version: "1.0.0",
                    language: "en-US",
                    title: "Twice",
                    explainer: ""
                ),
                sections: [
                    .init(id: "section", tasks: [
                        .init(id: "pick", title: "Pick", kind: .choice(.init(
                            options: options.map { option in
                                Option(
                                    id: "\(option.system)|red",
                                    title: .init(option.title),
                                    fhirCoding: .init(system: URL(string: option.system), code: "red")
                                )
                            },
                            allowsMultipleSelection: false,
                            followUpTasks: [.init(id: "detail", title: "Detail", kind: .freeText(.init()), isOptional: true)]
                        )))
                    ])
                ]
            )
            let written = QuestionnaireResponses(questionnaire: questionnaire)
            written.responses["pick"] = .init(value: .choice(.init(selectedOptions: ["red"])))
            written.view(appending: .init().appending(taskId: "pick").appending(choiceOption: "\(options[0].system)|red"))
                .responses["detail"] = .init(value: .string("Keep"))
            return try QuestionnaireResponses(questionnaire: questionnaire, resuming: written.draft())
        }
        func export(_ responses: QuestionnaireResponses) throws -> ModelsR4.QuestionnaireResponse {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: .completed,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        func container(_ responses: QuestionnaireResponses, _ system: String) -> QuestionnaireResponses {
            responses.view(appending: .init().appending(taskId: "pick").appending(choiceOption: "\(system)|red"))
        }
        let twice = try responses([("urn:s", "Red"), ("urn:s", "Rouge")])
        // The code names the first option, and the draft restores it as that option's id, which both options have.
        let config = try choiceConfig(of: twice.questionnaire, taskId: "pick")
        #expect(ChoiceOptionTokens(config.options).match("red") == .option(0))
        #expect(twice.responses["pick"].value.choiceValue.selectedOptions == ["urn:s|red"])
        let pick = try #require(twice.questionnaire.sections.first?.tasks.first)
        let detail = try #require(twice.questionnaire.followUpTasks(of: pick).first)
        #expect(container(twice, "urn:s").shouldEnable(task: detail))
        #expect(twice.purgeResponsesToDisabledTasks())
        #expect(container(twice, "urn:s").responses["detail"].value == .string("Keep"))
        let answers = try export(twice).item?.first?.answer ?? []
        #expect(answers.count == 1)
        guard case .coding(let coding)? = answers.first?.value else {
            Issue.record("The selection is written as a coding")
            return
        }
        #expect(coding.system?.value?.url.absoluteString == "urn:s")
        #expect(coding.code?.value?.string == "red")
        #expect(coding.display?.value?.string == "Red")
        #expect(answers.first?.item?.map(\.linkId.value?.string) == ["detail"])
        #expect(answers.first?.item?.first?.answer?.map(\.value) == [.string("Keep")])
        // Two options of different systems share the code, which selects neither.
        let shared = try responses([("urn:a", "Red"), ("urn:b", "Red")])
        #expect(!container(shared, "urn:a").shouldEnable(task: detail))
        #expect(!container(shared, "urn:b").shouldEnable(task: detail))
        do {
            _ = try export(shared)
            Issue.record("A code of two options is refused")
        } catch {
            #expect(error.localizedDescription.contains("Code-only choice 'red' is ambiguous across options: urn:a|red, urn:b|red."))
        }
    }

    /// One answer listed twice is exclusive as its first option states, also when its code selects it: with `red` listed
    /// first as an ordinary option and again as an exclusive one, selecting `blue` keeps `red` and the follow-up answer
    /// beneath it; listed first as an exclusive option, `red` goes, with its follow-up answer.
    @Test(arguments: [false, true])
    func anAnswerListedTwiceIsExclusiveAsItsFirstOptionStates(isFirstExclusive: Bool) throws {
        typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option
        func option(_ code: String, isExclusive: Bool = false) -> Option {
            Option(id: "urn:s|\(code)", title: .init(code), fhirCoding: .init(system: URL(string: "urn:s"), code: code), isExclusive: isExclusive)
        }
        let config = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig(
            options: [option("red", isExclusive: isFirstExclusive), option("red", isExclusive: !isFirstExclusive), option("blue")],
            allowsMultipleSelection: true,
            followUpTasks: [.init(id: "detail", title: "Detail", kind: .freeText(.init()), isOptional: true)]
        )
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [.init(id: "section", tasks: [.init(id: "pick", title: "Pick", kind: .choice(config))])]
        )
        _ = try questionnaire.validate()
        for initial in ["urn:s|red", "red"] {
            let responses = QuestionnaireResponses(questionnaire: questionnaire)
            var choice = QuestionnaireResponses.ChoiceResponse(selectedOptions: [initial])
            responses.responses["pick"] = .init(value: .choice(choice))
            let red = responses.view(appending: .init().appending(taskId: "pick").appending(choiceOption: "urn:s|red"))
            red.responses["detail"] = .init(value: .string("Keep"))
            choice.select("urn:s|blue", in: config)
            responses.responses["pick"].value = .choice(choice)
            #expect(choice.selectedOptions == (isFirstExclusive ? ["urn:s|blue"] : [initial, "urn:s|blue"]))
            #expect(responses.purgeResponsesToDisabledTasks())
            #expect(red.responses["detail"].value == (isFirstExclusive ? .none : .string("Keep")))
        }
    }

    /// Native options whose codings an import would give one id, such as a code with a system and its `system|code` token
    /// as a code without one, are refused by the export; one answer listed twice is written twice.
    @Test
    func optionsThatImportAsOneAreNotExported() throws {
        typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option
        let system = try #require(URL(string: "urn:s"))
        func questionnaire(_ options: [Option]) -> GroveQuestionnaire.Questionnaire {
            GroveQuestionnaire.Questionnaire(
                metadata: .init(
                    id: "https://example.org/fhir/Questionnaire/collision",
                    url: URL(string: "https://example.org/fhir/Questionnaire/collision"),
                    version: "1.0.0",
                    language: "en-US",
                    title: "Collision",
                    explainer: ""
                ),
                sections: [
                    .init(id: "section", tasks: [
                        .init(id: "c1", title: "Pick", kind: .choice(.init(options: options, allowsMultipleSelection: false)))
                    ])
                ]
            )
        }
        let colliding = questionnaire([
            .init(id: "one", title: "Red", fhirCoding: .init(system: system, code: "red")),
            .init(id: "two", title: "Red", fhirCoding: .init(system: nil, code: "urn:s|red"))
        ])
        let error = #expect(throws: ExportError.self) { try ModelsR4.Questionnaire(colliding) }
        #expect(error?.errorDescription == "Choice options 'one' and 'two' on 'c1' are written as answer options with one id")
        // Dates written alike are one answer, whatever else their components hold.
        var zoned = DateComponents(year: 2026, month: 1, day: 1)
        zoned.timeZone = TimeZone(identifier: "GMT")
        let dates = questionnaire([
            .init(id: "d1", title: "New Year", answerValue: .date(DateComponents(year: 2026, month: 1, day: 1))),
            .init(id: "d2", title: "New Year", answerValue: .date(zoned))
        ])
        #expect(try ModelsR4.Questionnaire(dates).item?.first { $0.linkId.value?.string == "c1" }?.answerOption?.count == 2)
        let repeated = questionnaire([
            .init(id: "urn:s|red", title: "Red", fhirCoding: .init(system: system, code: "red")),
            .init(id: "urn:s|red", title: "Red again", fhirCoding: .init(system: system, code: "red"))
        ])
        let fhir = try ModelsR4.Questionnaire(repeated)
        #expect(fhir.item?.first { $0.linkId.value?.string == "c1" }?.answerOption?.count == 2)
    }

    /// A native question whose string answers differ only in their Unicode normalization, with the same title, keeps each
    /// answer as written through the questionnaire export and reimport, so a condition on the second one holds for it after
    /// the round trip as before.
    @Test
    func nativeAnswersInAnotherNormalizationSurviveTheRoundTrip() throws {
        let composed = "caf\u{e9}"
        let decomposed = "cafe\u{301}"
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/native-normalization",
                url: URL(string: "https://example.org/fhir/Questionnaire/native-normalization"),
                version: "1.0.0",
                language: "en-US",
                title: "Native normalization",
                explainer: ""
            ),
            sections: [
                .init(id: "section", tasks: [
                    .init(
                        id: "c1",
                        title: "Pick",
                        kind: .choice(.init(
                            options: [
                                .init(id: "one", title: .init(composed), answerValue: .string(composed)),
                                .init(id: "two", title: .init(composed), answerValue: .string(decomposed))
                            ],
                            allowsMultipleSelection: false
                        )),
                        initialValue: .choice(.init(selectedOptions: ["two"]))
                    ),
                    .init(id: "gated", title: "Gated", kind: .freeText(.init()), isOptional: true, enabledCondition: .responseValueComparison(
                        taskId: "c1", operator: .equal, value: .SCMCOption(id: "two")
                    ))
                ])
            ]
        )
        func isGateEnabled(in questionnaire: GroveQuestionnaire.Questionnaire, selecting id: String) throws -> Bool {
            let responses = QuestionnaireResponses(questionnaire: questionnaire)
            responses.responses["c1"] = .init(value: .choice(.init(selectedOptions: [id])))
            let gated = try #require(questionnaire.sections.flatMap(\.tasks).first { $0.id == "gated" })
            #expect(responses.firstUndecidedItem() == nil)
            return responses.shouldEnable(task: gated)
        }
        #expect(try isGateEnabled(in: questionnaire, selecting: "two"))
        #expect(try !isGateEnabled(in: questionnaire, selecting: "one"))
        let fhir = try ModelsR4.Questionnaire(questionnaire)
        // A section without a FHIR group id exports its items at the top level.
        let item = try #require(fhir.item?.first { $0.linkId.value?.string == "c1" })
        let values = (item.answerOption ?? []).map { option -> [UInt8] in
            if case .string(let text) = option.value { Array((text.value?.string ?? "").utf8) } else { [] }
        }
        #expect(values == [Array(composed.utf8), Array(decomposed.utf8)])
        #expect(item.answerOption?.map { $0.initialSelected?.value?.bool == true } == [false, true])
        let reimported = try GroveQuestionnaire.Questionnaire(fhir, clock: questionnaireResponseTestClock)
        let ids = try choiceConfig(of: reimported).options.map(\.id)
        #expect(ids == ["string|caf%C3%A9", "string|cafe%CC%81"])
        // The initial selection starts the reimported responses on the second answer, which enables the gate.
        let started = QuestionnaireResponses(questionnaire: reimported)
        #expect(started.responses["c1"].value.choiceValue.selectedOptions.map { Array($0.utf8) } == [Array(ids[1].utf8)])
        let gated = try #require(reimported.sections.flatMap(\.tasks).first { $0.id == "gated" })
        #expect(started.shouldEnable(task: gated))
        #expect(started.firstUndecidedItem() == nil)
        #expect(try isGateEnabled(in: reimported, selecting: ids[1]))
        #expect(try !isGateEnabled(in: reimported, selecting: ids[0]))
    }

    /// The questionnaire export writes an initial selection on the option the form resolves it to: a token of an option's
    /// code selects that option, a repeated answer its first option, and an id selects only the option with exactly that
    /// id; a token that selects no option, or several, is refused.
    @Test(arguments: ["code", "repeated", "normalization", "unresolved", "ambiguous"])
    func initialSelectionsAreWrittenOnTheResolvedOption(kind: String) throws {
        typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option
        let colors = try #require(URL(string: "urn:colors"))
        let other = try #require(URL(string: "urn:other"))
        // No selection flags: the export is refused.
        struct Case {
            let options: [Option]
            let selected: String
            let flags: [Bool]
        }
        let testCase: Case = switch kind {
        case "code":
            Case(options: [.init(id: "o1", title: "Red", fhirCoding: .init(system: colors, code: "red"))], selected: "red", flags: [true])
        case "repeated":
            Case(
                options: [
                    .init(id: "urn:colors|red", title: "Red", fhirCoding: .init(system: colors, code: "red")),
                    .init(id: "urn:colors|blue", title: "Blue", fhirCoding: .init(system: colors, code: "blue")),
                    .init(id: "urn:colors|red", title: "Red again", fhirCoding: .init(system: colors, code: "red"))
                ],
                selected: "urn:colors|red",
                flags: [true, false, false]
            )
        case "normalization":
            Case(
                options: [
                    .init(id: "\u{e9}", title: "One", fhirCoding: .init(system: colors, code: "one")),
                    .init(id: "o2", title: "Two", fhirCoding: .init(system: colors, code: "two"))
                ],
                selected: "\u{e9}",
                flags: [true, false]
            )
        case "unresolved":
            Case(options: [.init(id: "o1", title: "Red", fhirCoding: .init(system: colors, code: "red"))], selected: "green", flags: [])
        default:
            Case(
                options: [
                    .init(id: "o1", title: "Red", fhirCoding: .init(system: colors, code: "red")),
                    .init(id: "o2", title: "Other red", fhirCoding: .init(system: other, code: "red"))
                ],
                selected: "red",
                flags: []
            )
        }
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/initial",
                url: URL(string: "https://example.org/fhir/Questionnaire/initial"),
                version: "1.0.0",
                language: "en-US",
                title: "Initial",
                explainer: ""
            ),
            sections: [
                .init(id: "section", tasks: [
                    .init(
                        id: "c1",
                        title: "Pick",
                        kind: .choice(.init(options: testCase.options, allowsMultipleSelection: false)),
                        initialValue: .choice(.init(selectedOptions: [testCase.selected]))
                    )
                ])
            ]
        )
        guard !testCase.flags.isEmpty else {
            let error = #expect(throws: ExportError.self) {
                try ModelsR4.Questionnaire(questionnaire)
            }
            #expect(error?.errorDescription == "The initial choice '\(testCase.selected)' on 'c1' selects no single option")
            return
        }
        let fhir = try ModelsR4.Questionnaire(questionnaire)
        let item = try #require(fhir.item?.first { $0.linkId.value?.string == "c1" })
        #expect(item.answerOption?.map { $0.initialSelected?.value?.bool == true } == testCase.flags)
    }

    // MARK: Unit Options

    @Test
    func unitOptionsAreParsedAndEmittedWithChosenUnit() throws {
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
        var weight = ModelsR4.QuestionnaireItem(linkId: "weight".asFHIRStringPrimitive(), type: .init(.quantity))
        weight.text = "weight".asFHIRStringPrimitive()
        weight.extension = [unitOption("kg", "kilograms"), unitOption("[lb_av]", "pounds")]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [weight]), clock: questionnaireResponseTestClock)
        let task = try #require(questionnaire.sections.flatMap(\.tasks).first)
        guard case .numeric(let config) = task.kind.variant else {
            Issue.record("Expected a numeric task")
            return
        }
        #expect(config.unitOptions.map(\.code) == ["kg", "[lb_av]"])

        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["weight"] = .init(value: .quantity(150, unitCode: "[lb_av]"))
        let fhirResponse = try ModelsR4.QuestionnaireResponse(
            responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        guard case let .quantity(quantity)? = fhirResponse.item?.first?.answer?.first?.value else {
            Issue.record("Expected a quantity answer")
            return
        }
        #expect(quantity.code?.value?.string == "[lb_av]")
        #expect(quantity.unit?.value?.string == "pounds")
        #expect(quantity.system?.value?.url.absoluteString == "http://unitsofmeasure.org")
    }

    /// Unit codes that differ only in their Unicode normalization are different units: an answer in the second carries the
    /// second option's system and display.
    @Test
    func unitCodesInAnotherNormalizationAreDifferentUnits() throws {
        let composed = "\u{c5}"
        let decomposed = "A\u{30a}"
        func unitOption(_ code: String, _ display: String, system: String) -> Extension {
            Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption",
                value: .coding(Coding(code: code.asFHIRStringPrimitive(), display: display.asFHIRStringPrimitive(), system: system.asFHIRURIPrimitive()))
            )
        }
        var length = ModelsR4.QuestionnaireItem(linkId: "length".asFHIRStringPrimitive(), type: .init(.quantity))
        length.text = "length".asFHIRStringPrimitive()
        length.extension = [unitOption(composed, "first", system: "urn:first"), unitOption(decomposed, "second", system: "urn:second")]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [length]), clock: questionnaireResponseTestClock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["length"] = .init(value: .quantity(2, unitCode: decomposed))
        let fhirResponse = try ModelsR4.QuestionnaireResponse(
            responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        guard case let .quantity(quantity)? = fhirResponse.item?.first?.answer?.first?.value else {
            Issue.record("Expected a quantity answer")
            return
        }
        #expect(quantity.code?.value?.string.utf8.elementsEqual(decomposed.utf8) == true)
        #expect(quantity.unit?.value?.string == "second")
        #expect(quantity.system?.value?.url.absoluteString == "urn:second")

        // The form reads the answer in the second unit, with its system: a condition in it holds, one in the first does not.
        let first = try #require(URL(string: "urn:first"))
        let second = try #require(URL(string: "urn:second"))
        let native = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "units", url: nil, title: "Units", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "length", title: "Length", kind: .numeric(.init(
                        inputMode: .numberPad(.decimal),
                        unitSystem: nil,
                        unitCode: nil,
                        valueKind: .quantity,
                        unitOptions: [.init(display: "first", system: first, code: composed), .init(display: "second", system: second, code: decomposed)]
                    ))),
                    .init(id: "in-second", title: "", kind: .boolean, isOptional: true, enabledCondition: .responseValueComparison(
                        taskId: "length", operator: .equal, value: .quantity(value: 2, system: second, code: decomposed)
                    )),
                    .init(id: "in-first", title: "", kind: .boolean, isOptional: true, enabledCondition: .responseValueComparison(
                        taskId: "length", operator: .equal, value: .quantity(value: 2, system: first, code: composed)
                    ))
                ])
            ]
        )
        let answers = QuestionnaireResponses(questionnaire: native)
        answers.responses["length"] = .init(value: .quantity(2, unitCode: decomposed))
        let tasks = native.sections.flatMap(\.tasks)
        #expect(answers.shouldEnable(task: try #require(tasks.first { $0.id == "in-second" })))
        #expect(!answers.shouldEnable(task: try #require(tasks.first { $0.id == "in-first" })))
        #expect(answers.firstUndecidedItem() == nil)
    }

    /// An answer states its unit by code and system. An option without a system takes the question's in both
    /// resources; without any, no answer could match the option, so the questionnaire does not export.
    @Test
    func unitOptionsStateTheSystemTheirAnswersCarry() throws {
        func questionnaire(unitSystem: URL?, unitCode: String? = nil) throws -> GroveQuestionnaire.Questionnaire {
            let weight = GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig(
                inputMode: .numberPad(.decimal),
                unitSystem: unitSystem,
                unitCode: unitCode,
                valueKind: .quantity,
                unitOptions: unitCode == nil ? [.init(display: "kilograms", code: "kg"), .init(display: "grams", code: "g")] : []
            )
            return GroveQuestionnaire.Questionnaire(
                metadata: .init(
                    id: "units",
                    url: try #require(URL(string: "https://example.org/fhir/Questionnaire/units")),
                    version: "1.0.0",
                    language: "en-US",
                    title: "Units",
                    explainer: ""
                ),
                sections: [.init(id: "section", tasks: [.init(id: "weight", title: "Weight", kind: .numeric(weight))])]
            )
        }
        let responses = QuestionnaireResponses(questionnaire: try questionnaire(unitSystem: URL(string: "http://unitsofmeasure.org")))
        responses.responses["weight"] = .init(value: .quantity(72_500, unitCode: "g"))
        let pair = try ResourceBuilder().pair(
            from: responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        guard case .quantity(let quantity)? = pair.response.item?.first?.answer?.first?.value else {
            Issue.record("Expected a quantity answer")
            return
        }
        #expect(quantity.code?.value?.string == "g")
        #expect(quantity.unit?.value?.string == "grams")
        #expect(quantity.system?.value?.url.absoluteString == "http://unitsofmeasure.org")

        let withoutSystem = try questionnaire(unitSystem: nil)
        #expect(throws: ExportError.self) { try ModelsR4.Questionnaire(withoutSystem) }
        let fixedWithoutSystem = try questionnaire(unitSystem: nil, unitCode: "kg")
        #expect(throws: ExportError.self) { try ModelsR4.Questionnaire(fixedWithoutSystem) }
    }

    // MARK: Help Display Items

    @Test
    func helpDisplayItemBecomesFooterNotTask() throws {
        var help = ModelsR4.QuestionnaireItem(linkId: "q1-help".asFHIRStringPrimitive(), type: .init(.display))
        help.text = "Count every alcoholic beverage, including beer and wine.".asFHIRStringPrimitive()
        help.extension = [itemControl("help")]
        var question = ModelsR4.QuestionnaireItem(linkId: "q1".asFHIRStringPrimitive(), type: .init(.integer))
        question.text = "Drinks per week?".asFHIRStringPrimitive()
        question.item = [help]
        let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [question]), clock: questionnaireResponseTestClock)
        let tasks = questionnaire.sections.flatMap(\.tasks)
        #expect(tasks.count == 1, "the help item must not become its own task")
        #expect(tasks.first?.footer.base.contains("alcoholic beverage") == true)
    }

    /// Help is kept as an item when another item has the linkId its footer would be exported with, so the questionnaire
    /// is imported, and its export has unique linkIds.
    @Test
    func helpStaysAnItemWhenItsFootersLinkIdIsTaken() throws {
        // The footer's linkId is taken as written, or canonically: `K-help` collides with the Kelvin sign's `\u{212A}-help`.
        for (questionId, otherId) in [("q1", "q1-help"), ("\u{212A}", "K-help")] {
            var help = ModelsR4.QuestionnaireItem(linkId: "hint".asFHIRStringPrimitive(), type: .init(.display))
            help.text = "Count every drink.".asFHIRStringPrimitive()
            help.extension = [itemControl("help")]
            var question = ModelsR4.QuestionnaireItem(linkId: questionId.asFHIRStringPrimitive(), type: .init(.integer))
            question.text = "Drinks per week?".asFHIRStringPrimitive()
            question.item = [help]
            let other = ModelsR4.QuestionnaireItem(linkId: otherId.asFHIRStringPrimitive(), type: .init(.boolean))
            let questionnaire = try GroveQuestionnaire.Questionnaire(makeQuestionnaire(items: [question, other]), clock: questionnaireResponseTestClock)
            let tasks = questionnaire.sections.flatMap(\.tasks)
            #expect(tasks.map { Array($0.id.utf8) } == [questionId, "hint", otherId].map { Array($0.utf8) })
            #expect(tasks.first?.footer.base.isEmpty == true)
            let hint = try #require(tasks.first { $0.id == "hint" })
            #expect(hint.parentTaskId?.utf8.elementsEqual(questionId.utf8) == true)
            guard case .instructional(let text) = hint.kind.variant else {
                Issue.record("The help stays a display")
                continue
            }
            #expect(text.base == "Count every drink.")
            let fhir = try ModelsR4.Questionnaire(questionnaire)
            #expect(fhir.item?.map { Array(($0.linkId.value?.string ?? "").utf8) } == [questionId, otherId].map { Array($0.utf8) })
            let nested = try #require(fhir.item?.first?.item)
            #expect(nested.map(\.linkId.value?.string) == ["hint"])
            #expect(nested.first?.text?.value?.string == "Count every drink.")
            #expect(nested.first?.type.value == .display)
            // Across the whole export, every item is written once, with its own characters.
            var linkIds: [[UInt8]] = []
            var pending = fhir.item ?? []
            while let item = pending.popLast() {
                linkIds.append(Array((item.linkId.value?.string ?? "").utf8))
                pending += item.item ?? []
            }
            #expect(linkIds.sorted { $0.lexicographicallyPrecedes($1) }
                == [questionId, otherId, "hint"].map { Array($0.utf8) }.sorted { $0.lexicographicallyPrecedes($1) })
            #expect(Set(linkIds.map { String(decoding: $0, as: UTF8.self) }).count == 3)
        }
    }
}
