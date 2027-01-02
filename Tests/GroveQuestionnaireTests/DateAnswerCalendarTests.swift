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


/// Date answers are Gregorian, like FHIR's, whichever calendar the participant reads dates in.
@Suite
struct DateAnswerCalendarTests {
    private typealias Style = GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style

    private static let bangkok = TimeZone(identifier: "Asia/Bangkok")! // swiftlint:disable:this force_unwrapping
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")! // swiftlint:disable:this force_unwrapping
    private static let berlin = TimeZone(identifier: "Europe/Berlin")! // swiftlint:disable:this force_unwrapping

    /// 3 December 2569 BE, 09:30 in Bangkok, as a participant on a Buddhist-calendar device picks it.
    private static let buddhistPick = calendar(.buddhist, in: bangkok)
        .date(from: DateComponents(year: 2569, month: 12, day: 3, hour: 9, minute: 30))! // swiftlint:disable:this force_unwrapping
    /// 3 December Reiwa 8, 09:30 in Tokyo, as a participant on a Japanese-calendar device picks it.
    private static let japanesePick = calendar(.japanese, in: tokyo)
        .date(from: DateComponents(era: 236, year: 8, month: 12, day: 3, hour: 9, minute: 30))! // swiftlint:disable:this force_unwrapping

    private static func calendar(_ identifier: Calendar.Identifier, in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func ymd(_ components: DateComponents?) -> [Int?] {
        [components?.year, components?.month, components?.day]
    }

    private static func hms(_ components: DateComponents?) -> [Int?] {
        [components?.hour, components?.minute, components?.second]
    }

    private static func fhirQuestionnaire(items: [ModelsR4.QuestionnaireItem]) -> ModelsR4.Questionnaire {
        var questionnaire = ModelsR4.Questionnaire(status: FHIRPrimitive(PublicationStatus.active))
        questionnaire.language = "en-US"
        questionnaire.url = "https://example.org/fhir/Questionnaire/calendars".asFHIRURIPrimitive()
        questionnaire.version = "1.0.0".asFHIRStringPrimitive()
        questionnaire.item = items
        return questionnaire
    }

    /// Each answered item's first answer value, by linkId, at any depth.
    private static func answers(
        in items: [ModelsR4.QuestionnaireResponseItem]
    ) -> [String: ModelsR4.QuestionnaireResponseItemAnswer.ValueX] {
        var answers: [String: ModelsR4.QuestionnaireResponseItemAnswer.ValueX] = [:]
        for item in items {
            if let linkId = item.linkId.value?.string, let value = item.answer?.first?.value {
                answers[linkId] = value
            }
            answers.merge(Self.answers(in: item.item ?? [])) { first, _ in first }
        }
        return answers
    }

    @Test
    func pickedDatesAreRecordedInTheGregorianCalendar() throws {
        let date = Style.dateOnly.answer(for: Self.buddhistPick, in: Self.bangkok)
        #expect(Self.ymd(date) == [2026, 12, 3])
        #expect(Self.hms(date) == [nil, nil, nil])
        #expect(date.timeZone == nil)

        let dateTime = Style.dateAndTime.answer(for: Self.japanesePick, in: Self.tokyo)
        #expect(Self.ymd(dateTime) == [2026, 12, 3])
        #expect(Self.hms(dateTime) == [9, 30, 0])
        #expect(dateTime.timeZone?.secondsFromGMT() == 9 * 3600)
        // The recorded offset makes the answer name the instant that was picked.
        #expect(Calendar.dateAnswers(in: Self.berlin).date(from: dateTime) == Self.japanesePick)

        let time = Style.timeOnly.answer(for: Self.buddhistPick, in: Self.bangkok)
        #expect(Self.ymd(time) == [nil, nil, nil])
        #expect(Self.hms(time) == [9, 30, 0])
    }

    @Test
    func pickedAnswersExportAsTheirGregorianDate() throws {
        let birthDate = DateQuestion("birth-date", "Birth date")
        let measuredAt = DateQuestion.dateTime("measured-at", "Measured at")
        let wokeAt = DateQuestion.time("woke-at", "Woke at")
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: try #require(URL(string: "https://example.org/fhir/Questionnaire/calendars")),
            version: "1.0.0",
            language: "en-US",
            title: "Calendars"
        ) {
            Section("s1") {
                birthDate
                measuredAt
                wokeAt
            }
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses[birthDate] = Style.dateOnly.answer(for: Self.buddhistPick, in: Self.bangkok)
        responses[measuredAt] = Style.dateAndTime.answer(for: Self.japanesePick, in: Self.tokyo)
        responses[wokeAt] = Style.timeOnly.answer(for: Self.buddhistPick, in: Self.bangkok)

        let response = try ModelsR4.QuestionnaireResponse(
            responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let answers = Self.answers(in: response.item ?? [])
        guard case .date(let date)? = answers["birth-date"] else {
            Issue.record("Expected valueDate, got \(String(describing: answers["birth-date"]))")
            return
        }
        #expect(date.value?.description == "2026-12-03")
        guard case .dateTime(let dateTime)? = answers["measured-at"] else {
            Issue.record("Expected valueDateTime, got \(String(describing: answers["measured-at"]))")
            return
        }
        #expect(dateTime.value?.description == "2026-12-03T09:30:00+09:00")
        guard case .time(let time)? = answers["woke-at"] else {
            Issue.record("Expected valueTime, got \(String(describing: answers["woke-at"]))")
            return
        }
        #expect(time.value?.description == "09:30:00")
    }

    @Test
    func componentsInAnotherCalendarAreRestated() throws {
        let buddhist = Self.calendar(.buddhist, in: Self.bangkok)
        let japanese = Self.calendar(.japanese, in: Self.tokyo)
        let question = DateQuestion("birth-date", "Birth date")
            .initialValue(DateComponents(calendar: buddhist, year: 2569, month: 12, day: 3))
            // `dateComponents(in:from:)` names its calendar and zone.
            .range(from: japanese.dateComponents(in: Self.tokyo, from: Self.japanesePick))
        let task = try #require(question._makeTasks().first)
        guard case .date(let initial, _)? = task.initialValue else {
            Issue.record("Expected a date initial value, got \(String(describing: task.initialValue))")
            return
        }
        #expect(Self.ymd(initial) == [2026, 12, 3])
        guard case .dateTime(let config) = task.kind.variant else {
            Issue.record("Expected a date question, got \(task.kind)")
            return
        }
        #expect(Self.ymd(config.minValue) == [2026, 12, 3])
        #expect(Self.hms(config.minValue) == [9, 30, 0])
        #expect(config.minValue?.timeZone == Self.tokyo)
        #expect(config.minValue?.era == nil)
        // Components that name no calendar are taken as Gregorian, as they stand.
        let gregorian = DateComponents(year: 2026, month: 12, day: 3)
        #expect(gregorian.restatedForDateAnswer() == gregorian)
    }

    @Test
    func anInstantStartsTheQuestionAtItsDateInTheZone() throws {
        // 20:00 UTC on 3 December is already 4 December in Tokyo.
        let evening = try #require(ISO8601DateFormatter().date(from: "2026-12-03T20:00:00Z"))
        let day = try #require(DateQuestion("day", "Day").initialValue(evening, in: Self.tokyo)._makeTasks().first)
        #expect(day.initialValue == .date(Style.dateOnly.answer(for: evening, in: Self.tokyo)))
        #expect(Self.ymd(day.initialValue?.dateValue) == [2026, 12, 4])
        let moment = try #require(DateQuestion.dateTime("moment", "Moment").initialValue(evening, in: Self.tokyo)._makeTasks().first)
        #expect(Self.hms(moment.initialValue?.dateValue) == [5, 0, 0])
        #expect(moment.initialValue?.dateValue?.timeZone?.secondsFromGMT() == 9 * 3600)
    }

    /// An initial date and time stays as written, in its own offset, also for a participant in another zone; the picker
    /// shows it in the device's zone.
    @Test
    func aFHIRDateTimeInitialKeepsItsOffset() throws {
        var item = ModelsR4.QuestionnaireItem(linkId: "measured-at".asFHIRStringPrimitive(), type: .init(.dateTime))
        item.text = "Measured at".asFHIRStringPrimitive()
        item.initial = [QuestionnaireItemInitial(value: .dateTime(FHIRPrimitive(DateTime("2026-12-03T09:30:00+09:00"))))]
        let clock = QuestionnaireClock.fixed(at: questionnaireResponseTestAuthoredAt, in: Self.berlin)
        let questionnaire = try GroveQuestionnaire.Questionnaire(Self.fhirQuestionnaire(items: [item]), clock: clock)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let initial = responses.responses["measured-at"].value.dateValue
        #expect(Self.ymd(initial) == [2026, 12, 3])
        #expect(Self.hms(initial) == [9, 30, 0])
        #expect(initial?.timeZone?.secondsFromGMT() == 9 * 3600)

        let response = try ModelsR4.QuestionnaireResponse(
            responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: Self.berlin
        )
        guard case .dateTime(let dateTime)? = Self.answers(in: response.item ?? [])["measured-at"] else {
            Issue.record("Expected valueDateTime")
            return
        }
        #expect(dateTime.value?.description == "2026-12-03T09:30:00+09:00")
    }

    @Test
    func dateTimeBoundsAndConditionsKeepTheirOffset() throws {
        // 10:00 in Tokyo is 01:00 UTC.
        var measuredAt = ModelsR4.QuestionnaireItem(linkId: "measured-at".asFHIRStringPrimitive(), type: .init(.dateTime))
        measuredAt.text = "Measured at".asFHIRStringPrimitive()
        let maxValue = Extension(
            url: "http://hl7.org/fhir/StructureDefinition/maxValue",
            value: .dateTime(FHIRPrimitive(DateTime("2026-12-03T10:00:00+09:00")))
        )
        measuredAt.extension = [maxValue]
        var lateNote = ModelsR4.QuestionnaireItem(linkId: "late-note".asFHIRStringPrimitive(), type: .init(.string))
        lateNote.text = "Why so late?".asFHIRStringPrimitive()
        let afterTen = QuestionnaireItemEnableWhen(
            answer: .dateTime(FHIRPrimitive(DateTime("2026-12-03T10:00:00+09:00"))),
            operator: FHIRPrimitive(.greaterThan),
            question: "measured-at".asFHIRStringPrimitive()
        )
        lateNote.enableWhen = [afterTen]
        let questionnaire = try GroveQuestionnaire.Questionnaire(
            Self.fhirQuestionnaire(items: [measuredAt, lateNote]),
            clock: questionnaireResponseTestClock
        )
        let task = try #require(questionnaire.task(at: ["measured-at"]))
        let note = try #require(questionnaire.task(at: ["late-note"]))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let utc = try #require(TimeZone(secondsFromGMT: 0))

        responses.responses[task.id].value.dateValue = DateComponents(timeZone: utc, year: 2026, month: 12, day: 3, hour: 0, minute: 30)
        #expect(responses.validateResponse(for: task).isOk)
        #expect(!responses.shouldEnable(task: note))

        responses.responses[task.id].value.dateValue = DateComponents(timeZone: utc, year: 2026, month: 12, day: 3, hour: 2)
        #expect(responses.validateResponse(for: task).isInvalid)
        #expect(responses.shouldEnable(task: note))
    }
}
