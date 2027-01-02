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


/// Covers the in-progress response lifecycle: draft snapshots, resume, version
/// pinning, and in-progress FHIR export.
@Suite
struct DraftLifecycleTests {
    private func makeQuestionnaire(version: String? = "1.0.0") -> GroveQuestionnaire.Questionnaire {
        GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/draft-test",
                url: URL(string: "https://example.org/fhir/Questionnaire/draft-test"),
                version: version,
                language: "en-US",
                title: "Draft Test",
                explainer: ""
            ),
            sections: [
                .init(id: "s1", tasks: [
                    .init(id: "mood", title: "Mood?", kind: .boolean),
                    .init(id: "note", title: "Notes", kind: .freeText(.init())),
                    .init(id: "weight", title: "Weight", kind: .numeric(.init(inputMode: .numberPad(.decimal))))
                ])
            ]
        )
    }

    @Test
    func draftRoundTripsThroughCodable() throws {
        let questionnaire = makeQuestionnaire()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["mood"] = .init(value: .bool(true))
        responses.responses["note"] = .init(value: .string("feeling fine"))
        responses.responses["weight"] = .init(value: .number(72.5))

        let data = try JSONEncoder().encode(try responses.draft())
        let decoded = try JSONDecoder().decode(QuestionnaireResponses.Draft.self, from: data)
        let resumed = try QuestionnaireResponses(questionnaire: questionnaire, resuming: decoded)
        #expect(resumed.id == responses.id)
        #expect(resumed.responses["mood"].value == .bool(true))
        #expect(resumed.responses["note"].value == .string("feeling fine"))
        #expect(resumed.responses["weight"].value == .number(72.5))
    }

    /// A draft resumes only into the questionnaire and version it was taken from as written: an id or a version with the
    /// same characters in another Unicode normalization is another questionnaire.
    @Test(arguments: [false, true])
    func aDraftResumesOnlyIntoItsQuestionnaireAsWritten(isVersion: Bool) throws {
        func questionnaire(id: String, version: String) -> GroveQuestionnaire.Questionnaire {
            GroveQuestionnaire.Questionnaire(
                metadata: .init(id: id, url: nil, version: version, title: "Draft", explainer: ""),
                sections: [.init(id: "s1", tasks: [.init(id: "q", title: "Q", kind: .boolean)])]
            )
        }
        let saved = questionnaire(id: "study-\u{e9}", version: "caf\u{e9}")
        let other = isVersion ? questionnaire(id: "study-\u{e9}", version: "cafe\u{301}") : questionnaire(id: "study-e\u{301}", version: "caf\u{e9}")
        let responses = QuestionnaireResponses(questionnaire: saved)
        responses.responses["q"] = .init(value: .bool(true))
        let draft = try responses.draft()
        #expect(try QuestionnaireResponses(questionnaire: saved, resuming: draft).responses["q"].value == .bool(true))
        #expect(throws: QuestionnaireResponses.DraftError.questionnaireMismatch) {
            _ = try QuestionnaireResponses(questionnaire: other, resuming: draft)
        }
    }

    /// A draft whose responses nest as deep as a questionnaire allows is restored; one level deeper is refused.
    @Test(arguments: [GroveQuestionnaire.Questionnaire.maximumItemNesting, GroveQuestionnaire.Questionnaire.maximumItemNesting + 1])
    func draftsNestAsDeepAsQuestionnaires(levels: Int) throws {
        let questionnaire = makeQuestionnaire()
        var container = QuestionnaireResponses.Responses()
        container["q\(levels)"] = .init(value: .bool(true))
        for level in (1..<levels).reversed() {
            let response = QuestionnaireResponses.Response(
                value: .choice(.init(selectedOptions: ["yes"])),
                nestedResponses: [.choiceOption("yes"): container]
            )
            container = .init()
            container["q\(level)"] = response
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses = container
        let draft = try responses.draft()
        if levels > GroveQuestionnaire.Questionnaire.maximumItemNesting {
            #expect(throws: QuestionnaireResponses.DraftError.nestedTooDeeply) {
                try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
            }
        } else {
            let resumed = try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
            #expect(resumed.responses == container)
        }
    }

    /// A draft nested too deeply is refused also when the response at the deepest allowed level holds an attachment whose
    /// file is gone, which is dropped on restoring.
    @Test
    func aDraftNestedTooDeeplyBeneathAMissingAttachmentIsRefused() throws {
        let levels = GroveQuestionnaire.Questionnaire.maximumItemNesting + 1
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let url = directory.appending(path: "gone.txt")
        try Data("gone".utf8).write(to: url)
        // The attachment keeps a copy of the file, which is what the draft names and what is removed.
        let attachment = try QuestionnaireResponses.CollectedAttachment(url: url)
        var container = QuestionnaireResponses.Responses()
        container["q\(levels)"] = .init(value: .bool(true))
        for level in (1..<levels).reversed() {
            let value: QuestionnaireResponses.Response.Value = level == levels - 1
                ? .attachments([attachment])
                : .choice(.init(selectedOptions: ["yes"]))
            var next = QuestionnaireResponses.Responses()
            next["q\(level)"] = .init(value: value, nestedResponses: [.choiceOption("yes"): container])
            container = next
        }
        let questionnaire = makeQuestionnaire()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses = container
        let draft = try responses.draft()
        try FileManager.default.removeItem(at: attachment.url)
        #expect(!FileManager.default.fileExists(atPath: attachment.url.path()))
        #expect(throws: QuestionnaireResponses.DraftError.nestedTooDeeply) {
            try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
        }
        withExtendedLifetime(attachment) {}
    }

    /// A draft that names a task with characters canonically equivalent to its id, but not the same, is refused, since the
    /// responses could not hold that answer apart from the task's own; the exact id resumes.
    @Test(arguments: ["\u{e9}", "e\u{301}"])
    func aDraftNamesEachTaskByItsExactId(key: String) throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "exact", url: nil, version: "1.0.0", title: "Exact", explainer: ""),
            sections: [.init(id: "s1", tasks: [.init(id: "\u{e9}", title: "Seen?", kind: .boolean)])]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses[key] = .init(value: .bool(true))
        let draft = try responses.draft()
        if key.utf8.elementsEqual("\u{e9}".utf8) {
            let resumed = try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
            #expect(resumed.responses["\u{e9}"].value == .bool(true))
        } else {
            let error = #expect(throws: QuestionnaireResponses.DraftError.self) {
                try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
            }
            // The error names the task as the draft writes it.
            guard case .differentlyWrittenTaskId(let written)? = error else {
                Issue.record("The draft is refused for naming the task otherwise")
                return
            }
            #expect(written.utf8.elementsEqual(key.utf8))
        }
    }

    /// A selection stored as the bare code of an option, and a follow-up container keyed by it, are resumed as the option's
    /// id: the follow-up answer is kept when the answers of disabled questions are removed, and it is exported beneath the
    /// selected option.
    @Test(arguments: [false, true])
    func aSelectedCodeIsResumedAsItsOption(isContainerKeyedByCode: Bool) throws {
        let id = "https://example.org/colors|red"
        let system = try #require(URL(string: "https://example.org/colors"))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "https://example.org/fhir/Questionnaire/draft-codes",
                url: URL(string: "https://example.org/fhir/Questionnaire/draft-codes"),
                version: "1.0.0",
                language: "en-US",
                title: "Draft Codes",
                explainer: ""
            ),
            sections: [
                .init(id: "s1", tasks: [
                    .init(id: "color", title: "Color", kind: .choice(.init(
                        options: [
                            .init(id: id, title: "Red", fhirCoding: .init(system: system, code: "red"))
                        ],
                        allowsMultipleSelection: false,
                        followUpTasks: [.init(id: "detail", title: "Detail", kind: .freeText(.init()))]
                    )))
                ])
            ]
        )
        var followUp = QuestionnaireResponses.Responses()
        followUp["detail"] = QuestionnaireResponses.Response(value: .string("Keep me"))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["color"] = .init(
            value: .choice(.init(selectedOptions: ["red"])),
            nestedResponses: [QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption(isContainerKeyedByCode ? "red" : id): followUp]
        )
        let resumed = try QuestionnaireResponses(questionnaire: questionnaire, resuming: try responses.draft())
        #expect(resumed.responses["color"].value.choiceValue.selectedOptions == [id])
        #expect(resumed.responses["color"].nestedResponses[.choiceOption(id)]?["detail"].value == QuestionnaireResponses.Response.Value.string("Keep me"))
        let exported = try ModelsR4.QuestionnaireResponse(
            resumed,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let answer = try #require(exported.item?.first?.answer?.first)
        #expect(answer.item?.first?.answer?.first?.value == QuestionnaireResponseItemAnswer.ValueX.string(FHIRPrimitive(ModelsR4.FHIRString("Keep me"))))
        #expect(resumed.purgeResponsesToDisabledTasks())
        #expect(resumed.responses["color"].nestedResponses[.choiceOption(id)]?["detail"].value == QuestionnaireResponses.Response.Value.string("Keep me"))
    }

    /// Follow-up responses stored under an option's id and under its code are combined on resuming; if both answer the same
    /// question, the draft is refused rather than losing one of the answers.
    @Test(arguments: [false, true])
    func followUpsUnderTheIdAndTheCodeOfAnOptionAreCombined(isConflicting: Bool) throws {
        let id = "https://example.org/colors|red"
        let system = try #require(URL(string: "https://example.org/colors"))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "codes", url: nil, version: "1.0.0", title: "Codes", explainer: ""),
            sections: [
                .init(id: "s1", tasks: [
                    .init(id: "color", title: "Color", kind: .choice(.init(
                        options: [.init(id: id, title: "Red", fhirCoding: .init(system: system, code: "red"))],
                        allowsMultipleSelection: false,
                        followUpTasks: [
                            .init(id: "note", title: "Note", kind: .freeText(.init())),
                            .init(id: "detail", title: "Detail", kind: .freeText(.init()))
                        ]
                    )))
                ])
            ]
        )
        var byId = QuestionnaireResponses.Responses()
        byId["note"] = QuestionnaireResponses.Response(value: .string("Note"))
        var byCode = QuestionnaireResponses.Responses()
        byCode[isConflicting ? "note" : "detail"] = QuestionnaireResponses.Response(value: .string("Keep me"))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["color"] = QuestionnaireResponses.Response(
            value: .choice(.init(selectedOptions: ["red"])),
            nestedResponses: [
                QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption(id): byId,
                QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption("red"): byCode
            ]
        )
        let draft = try responses.draft()
        guard !isConflicting else {
            #expect(throws: QuestionnaireResponses.DraftError.conflictingFollowUpResponses(optionId: id)) {
                try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
            }
            return
        }
        let resumed = try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
        let nested = resumed.responses["color"].nestedResponses
        #expect(nested.keys.map(\.self) == [QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption(id)])
        #expect(nested[.choiceOption(id)]?["note"].value == QuestionnaireResponses.Response.Value.string("Note"))
        #expect(nested[.choiceOption(id)]?["detail"].value == QuestionnaireResponses.Response.Value.string("Keep me"))
    }

    /// A key that names no option is not combined with an option's container whose id it equals only canonically: the
    /// responses could not hold the two apart, so the draft is refused rather than attaching one container to the other.
    @Test
    func followUpsUnderAKeyWrittenOtherwiseAreNotCombined() throws {
        let kelvin = "\u{212A}"
        let system = try #require(URL(string: "https://example.org/colors"))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "codes", url: nil, version: "1.0.0", title: "Codes", explainer: ""),
            sections: [
                .init(id: "s1", tasks: [
                    .init(id: "color", title: "Color", kind: .choice(.init(
                        options: [.init(id: kelvin, title: "Red", fhirCoding: .init(system: system, code: "red"))],
                        allowsMultipleSelection: false,
                        followUpTasks: [
                            .init(id: "detail", title: "Detail", kind: .freeText(.init())),
                            .init(id: "extra", title: "Extra", kind: .freeText(.init()))
                        ]
                    )))
                ])
            ]
        )
        var byCode = QuestionnaireResponses.Responses()
        byCode["detail"] = QuestionnaireResponses.Response(value: .string("Keep"))
        var unrelated = QuestionnaireResponses.Responses()
        unrelated["extra"] = QuestionnaireResponses.Response(value: .string("Unrelated"))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["color"] = QuestionnaireResponses.Response(
            value: .choice(.init(selectedOptions: ["red"])),
            nestedResponses: [
                QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption("red"): byCode,
                QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption("K"): unrelated
            ]
        )
        #expect(responses.responses["color"].nestedResponses.count == 2)
        let draft = try responses.draft()
        let error = #expect(throws: QuestionnaireResponses.DraftError.self) {
            try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
        }
        guard case .differentlyWrittenOptionKey(let key)? = error else {
            Issue.record("The draft is refused for the key written otherwise")
            return
        }
        #expect(key.utf8.elementsEqual(kelvin.utf8) || key.utf8.elementsEqual("K".utf8))
    }

    /// Two selected tokens that read as ids canonically equivalent, but written otherwise, are refused, as the selection could
    /// hold only one of them: a draft selecting `K` and the code of the option with the Kelvin sign as its id loses neither
    /// the unresolved token nor the option's follow-up answer.
    @Test
    func selectionsReadAsAnIdWrittenOtherwiseAreNotCombined() throws {
        let kelvin = "\u{212A}"
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "codes", url: nil, version: "1.0.0", title: "Codes", explainer: ""),
            sections: [
                .init(id: "s1", tasks: [
                    .init(id: "color", title: "Color", kind: .choice(.init(
                        options: [.init(id: kelvin, title: "Red", fhirCoding: .init(system: URL(string: "https://example.org/colors"), code: "red"))],
                        allowsMultipleSelection: true,
                        followUpTasks: [.init(id: "detail", title: "Detail", kind: .freeText(.init()))]
                    )))
                ])
            ]
        )
        var byCode = QuestionnaireResponses.Responses()
        byCode["detail"] = QuestionnaireResponses.Response(value: .string("Keep"))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["color"] = QuestionnaireResponses.Response(
            value: .choice(.init(selectedOptions: ["K", "red"])),
            nestedResponses: [QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption("red"): byCode]
        )
        #expect(responses.responses["color"].value.choiceValue.selectedOptions.count == 2)
        let draft = try responses.draft()
        let error = #expect(throws: QuestionnaireResponses.DraftError.self) {
            try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
        }
        guard case .differentlyWrittenOptionKey(let key)? = error else {
            Issue.record("The draft is refused for the selection written otherwise")
            return
        }
        // The tokens are restored in order, so the option's id, read from its code, meets the token `K`.
        #expect(key.utf8.elementsEqual(kelvin.utf8))
    }

    @Test
    func draftRefusesDifferentQuestionnaireVersion() throws {
        let responses = QuestionnaireResponses(questionnaire: makeQuestionnaire(version: "1.0.0"))
        responses.responses["mood"] = .init(value: .bool(false))
        let draft = try responses.draft()
        #expect(throws: QuestionnaireResponses.DraftError.self) {
            try QuestionnaireResponses(questionnaire: makeQuestionnaire(version: "2.0.0"), resuming: draft)
        }
    }

    @Test
    func choiceDraftPreservesSelectionsAndOtherText() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "q", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "s1", tasks: [
                    .init(id: "pick", title: "Pick", kind: .choice(.init(
                        options: [.init(id: "a", title: "A"), .init(id: "b", title: "B")],
                        hasFreeTextOtherOption: true,
                        allowsMultipleSelection: true
                    )))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["pick"] = .init(value: .choice(.init(selectedOptions: ["a", "b"], freeTextOtherResponse: "custom")))
        let resumed = try QuestionnaireResponses(questionnaire: questionnaire, resuming: try responses.draft())
        #expect(resumed.responses["pick"].value.choiceValue.selectedOptions == ["a", "b"])
        #expect(resumed.responses["pick"].value.choiceValue.freeTextOtherResponse == "custom")
    }

    @Test
    func inProgressExportCarriesStatus() throws {
        let questionnaire = makeQuestionnaire()
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["mood"] = .init(value: .bool(true))
        let fhirResponse = try ModelsR4.QuestionnaireResponse(
            responses,
            status: .inProgress,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        #expect(fhirResponse.status.value == .inProgress)
        // The default remains a completed response.
        let completed = try ModelsR4.QuestionnaireResponse(
            responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        #expect(completed.status.value == .completed)
    }
}
