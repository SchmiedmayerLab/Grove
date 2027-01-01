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


/// FHIRModels writes the seconds of a time in the digits of the device's region, unless the time was read from text.
///
/// A running process can't change its region, so these tests check in every region that a time carries that text.
@Suite
struct RegionalDigitsTests {
    private typealias Condition = GroveQuestionnaire.Questionnaire.Condition
    private typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option

    private static let utc = TimeZone(secondsFromGMT: 0)! // swiftlint:disable:this force_unwrapping
    private static let time = DateComponents(hour: 8, minute: 0, second: 5, nanosecond: 250_000_000)
    private static let dateTime = DateComponents(
        timeZone: utc,
        year: 2027,
        month: 1,
        day: 15,
        hour: 8,
        minute: 0,
        second: 5,
        nanosecond: 250_000_000
    )

    private static func questionnaire(_ tasks: [GroveQuestionnaire.Questionnaire.Task]) throws -> GroveQuestionnaire.Questionnaire {
        GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "times",
                url: try #require(URL(string: "https://example.org/fhir/Questionnaire/times")),
                version: "1.0.0",
                language: "en-US",
                title: "Times",
                explainer: ""
            ),
            sections: [.init(id: "section", tasks: tasks)]
        )
    }

    private static func item(_ linkId: String, in items: [QuestionnaireItem]) -> QuestionnaireItem? {
        for item in items {
            if item.linkId.value?.string == linkId {
                return item
            }
            if let found = Self.item(linkId, in: item.item ?? []) {
                return found
            }
        }
        return nil
    }

    @Test
    func authoredCarriesItsSecondsAsText() throws {
        let questionnaire = try Self.questionnaire([.init(id: "note", title: "Note", kind: .freeText(.init()))])
        let response = try ModelsR4.QuestionnaireResponse(
            QuestionnaireResponses(questionnaire: questionnaire),
            renderedIn: questionnaireResponseTestLocale,
            authored: Date(timeIntervalSince1970: 1_800_000_005.25),
            authoredTimeZone: try #require(TimeZone(identifier: "Asia/Tokyo"))
        )
        #expect(response.authored?.value?.time?.originalSecondsString == "05.25")
        #expect(response.authored?.value?.description == "2027-01-15T17:00:05.25+09:00")
    }

    /// Answers, initial values and bounds of a date question are all built by `fhirValue(of:)`.
    @Test
    func dateQuestionValuesCarryTheirSecondsAsText() throws {
        guard case .time(let time)? = try GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style.timeOnly.fhirValue(of: Self.time),
              case .dateTime(let dateTime)? = try GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style.dateAndTime
                .fhirValue(of: Self.dateTime) else {
            Issue.record("Expected a time and a dateTime")
            return
        }
        #expect(time.originalSecondsString == "05.25")
        #expect(time.description == "08:00:05.25")
        #expect(dateTime.time?.originalSecondsString == "05.25")
        #expect(dateTime.description == "2027-01-15T08:00:05.25Z")
    }

    @Test
    func timeOptionsCarryTheirSecondsAsText() throws {
        let option = Option(id: "time|early", title: "Early", answerValue: .time(Self.time))
        guard case .time(let answer) = try option.toFHIRAnswerValue(displayed: true) else {
            Issue.record("Expected a time answer")
            return
        }
        #expect(answer.value?.originalSecondsString == "05.25")

        let exported = try ModelsR4.Questionnaire(try Self.questionnaire([
            .init(id: "when", title: "When", kind: .choice(.init(options: [option], allowsMultipleSelection: false)))
        ]))
        guard case .time(let declared)? = Self.item("when", in: exported.item ?? [])?.answerOption?.first?.value else {
            Issue.record("Expected a time option")
            return
        }
        #expect(declared.value?.originalSecondsString == "05.25")
        #expect(declared.value?.description == "08:00:05.25")
    }

    @Test
    func conditionsCarryTheirSecondsAsText() throws {
        func note(_ id: String, after value: DateComponents, on taskId: String) -> GroveQuestionnaire.Questionnaire.Task {
            .init(
                id: id,
                title: "Note",
                kind: .freeText(.init()),
                enabledCondition: .responseValueComparison(taskId: taskId, operator: .greaterThan, value: .date(value))
            )
        }
        let exported = try ModelsR4.Questionnaire(try Self.questionnaire([
            .init(id: "woke", title: "Woke", kind: .dateTime(.init(style: .timeOnly))),
            .init(id: "seen", title: "Seen", kind: .dateTime(.init(style: .dateAndTime))),
            note("woke-late", after: Self.time, on: "woke"),
            note("seen-late", after: Self.dateTime, on: "seen")
        ]))
        guard case .time(let time)? = Self.item("woke-late", in: exported.item ?? [])?.enableWhen?.first?.answer,
              case .dateTime(let dateTime)? = Self.item("seen-late", in: exported.item ?? [])?.enableWhen?.first?.answer else {
            Issue.record("Expected a time and a dateTime condition")
            return
        }
        #expect(time.value?.originalSecondsString == "05.25")
        #expect(time.value?.description == "08:00:05.25")
        #expect(dateTime.value?.time?.originalSecondsString == "05.25")
        #expect(dateTime.value?.description == "2027-01-15T08:00:05.25Z")
    }
}
