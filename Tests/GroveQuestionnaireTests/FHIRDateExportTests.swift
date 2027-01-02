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


/// A date question exports its initial value and bounds typed like its answers, and reads them back as they were.
@Suite
struct FHIRDateExportTests {
    private typealias Style = GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style
    private typealias JSONObject = [String: Any]

    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")! // swiftlint:disable:this force_unwrapping
    private static let berlin = TimeZone(identifier: "Europe/Berlin")! // swiftlint:disable:this force_unwrapping
    private static let utc = TimeZone(secondsFromGMT: 0)! // swiftlint:disable:this force_unwrapping
    /// 09:30 on 3 December 2026 in Tokyo.
    private static let morning = ISO8601DateFormatter().date(from: "2026-12-03T00:30:00Z")! // swiftlint:disable:this force_unwrapping

    private static func questionnaire(
        @QuestionnaireBuilder sections: () -> [GroveQuestionnaire.Questionnaire.Section]
    ) throws -> GroveQuestionnaire.Questionnaire {
        GroveQuestionnaire.Questionnaire(
            url: try #require(URL(string: "https://example.org/fhir/Questionnaire/dates")),
            version: "1.0.0",
            language: "en-US",
            title: "Dates",
            sections: sections
        )
    }

    /// The FHIR export of `questionnaire` as a consumer reads its JSON, and the questionnaire imported from that JSON
    /// by a participant in `timeZone`.
    private static func roundTrip(
        _ questionnaire: GroveQuestionnaire.Questionnaire,
        in timeZone: TimeZone
    ) throws -> (json: JSONObject, imported: GroveQuestionnaire.Questionnaire) {
        let data = try JSONEncoder().encode(try ModelsR4.Questionnaire(questionnaire))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? JSONObject)
        let fhir = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: data)
        let imported = try GroveQuestionnaire.Questionnaire(fhir, clock: .fixed(at: questionnaireResponseTestAuthoredAt, in: timeZone))
        return (json, imported)
    }

    private static func item(_ linkId: String, in object: JSONObject) -> JSONObject? {
        for item in object["item"] as? [JSONObject] ?? [] {
            if item["linkId"] as? String == linkId {
                return item
            }
            if let found = Self.item(linkId, in: item) {
                return found
            }
        }
        return nil
    }

    private static func initial(_ linkId: String, in json: JSONObject) -> [String: String] {
        (item(linkId, in: json)?["initial"] as? [JSONObject])?.first as? [String: String] ?? [:]
    }

    private static func bound(_ name: String, of linkId: String, in json: JSONObject) -> [String: String] {
        let url = "http://hl7.org/fhir/StructureDefinition/\(name)"
        let extensions = item(linkId, in: json)?["extension"] as? [JSONObject] ?? []
        guard var bound = extensions.first(where: { $0["url"] as? String == url }) else {
            return [:]
        }
        bound["url"] = nil
        return bound as? [String: String] ?? [:]
    }

    private static func task(_ id: String, in questionnaire: GroveQuestionnaire.Questionnaire) throws -> GroveQuestionnaire.Questionnaire.Task {
        try #require(questionnaire.sections.flatMap(\.tasks).first { $0.id == id })
    }

    private static func config(of task: GroveQuestionnaire.Questionnaire.Task) throws -> GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig {
        guard case .dateTime(let config) = task.kind.variant else {
            Issue.record("Expected a date question, got \(task.kind)")
            throw CancellationError()
        }
        return config
    }

    @Test
    func initialValuesExportTypedLikeTheirAnswers() throws {
        let source = try Self.questionnaire {
            Section("s1") {
                DateQuestion("birth-date", "Birth date").initialValue(Self.morning, in: Self.tokyo)
                DateQuestion.dateTime("measured-at", "Measured at").initialValue(Self.morning, in: Self.tokyo)
                // A time has no year, which once failed the whole export.
                DateQuestion.time("woke-at", "Woke at").initialValue(Self.morning, in: Self.tokyo)
            }
        }
        let (json, imported) = try Self.roundTrip(source, in: Self.tokyo)
        #expect(Self.initial("birth-date", in: json) == ["valueDate": "2026-12-03"])
        #expect(Self.initial("measured-at", in: json) == ["valueDateTime": "2026-12-03T09:30:00+09:00"])
        #expect(Self.initial("woke-at", in: json) == ["valueTime": "09:30:00"])
        for id in ["birth-date", "measured-at", "woke-at"] {
            #expect(try Self.task(id, in: imported).initialValue == Self.task(id, in: source).initialValue, "\(id)")
        }

        // A participant elsewhere starts the question at the same instant.
        let elsewhere = try Self.roundTrip(source, in: Self.berlin).imported
        let measuredAt = try #require(Self.task("measured-at", in: elsewhere).initialValue?.dateValue)
        #expect(Calendar.dateAnswers(in: Self.utc).date(from: measuredAt) == Self.morning)
    }

    @Test
    func aDateTimeInitialWithoutAnOffsetExportsTheDevicesOffset() throws {
        let components = DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 30)
        let source = try Self.questionnaire {
            Section("s1") {
                DateQuestion.dateTime("measured-at", "Measured at").initialValue(components)
            }
        }
        let (json, imported) = try Self.roundTrip(source, in: .current)
        let value = try #require(Self.initial("measured-at", in: json)["valueDateTime"])
        #expect(value.hasPrefix("2026-12-03T09:30:00"))
        #expect(try ModelsR4.DateTime(value).asNSDate() == Calendar.dateAnswers(in: .current).date(from: components))
        let initial = try #require(Self.task("measured-at", in: imported).initialValue?.dateValue)
        #expect([initial.year, initial.month, initial.day, initial.hour, initial.minute] == [2026, 12, 3, 9, 30])
    }

    @Test
    func aPartialDateTimeExportsWithoutATime() throws {
        let source = try Self.questionnaire {
            Section("s1") {
                DateQuestion.dateTime("measured-in", "Measured in")
                    .initialValue(DateComponents(year: 2026, month: 12))
                    .range(from: DateComponents(year: 2026))
            }
        }
        // A time after a partial date, as in 2026-12T00:00:00Z, is not a FHIR dateTime: the JSON would not read back.
        let (json, imported) = try Self.roundTrip(source, in: Self.tokyo)
        #expect(Self.initial("measured-in", in: json) == ["valueDateTime": "2026-12"])
        #expect(Self.bound("minValue", of: "measured-in", in: json) == ["valueDateTime": "2026"])
        #expect(try Self.task("measured-in", in: imported).initialValue == Self.task("measured-in", in: source).initialValue)
    }

    /// A partial bound read from FHIR keeps its precision, in the form and when it is written again.
    @Test
    func partialBoundsKeepTheirPrecision() throws {
        let month = DateComponents(year: 2026, month: 8)
        let source = try Self.questionnaire {
            Section("s1") {
                DateQuestion("born-in", "Born in").range(from: DateComponents(year: 1900), to: month)
                DateQuestion.dateTime("measured-in", "Measured in").range(from: DateComponents(year: 1900), to: month)
            }
        }
        let imported = try Self.roundTrip(source, in: Self.tokyo).imported
        let json = try Self.roundTrip(imported, in: Self.tokyo).json
        for (id, key) in [("born-in", "valueDate"), ("measured-in", "valueDateTime")] {
            let config = try Self.config(of: Self.task(id, in: imported))
            #expect([config.minValue?.year, config.minValue?.month, config.minValue?.day] == [1900, nil, nil], "\(id)")
            #expect([config.maxValue?.year, config.maxValue?.month, config.maxValue?.day] == [2026, 8, nil], "\(id)")
            #expect(Self.bound("minValue", of: id, in: json) == [key: "1900"])
            #expect(Self.bound("maxValue", of: id, in: json) == [key: "2026-08"])
        }
    }

    /// The message of a missed bound names the components the bound states.
    @Test
    func theMessageOfAPartialBoundNamesItsPeriod() throws {
        let questionnaire = try Self.questionnaire {
            Section("s1") {
                DateQuestion("seen-on", "Seen on").range(from: DateComponents(year: 2026, month: 8))
            }
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["seen-on"] = .init(value: .date(DateComponents(year: 2026, month: 8, day: 15)))
        guard case .invalid(let message) = try responses.validateResponse(for: Self.task("seen-on", in: questionnaire)) else {
            Issue.record("The answer lies within the month of the bound, so it proves no order")
            return
        }
        let month = QuestionnaireResponses.formattedDate(DateComponents(year: 2026, month: 8), in: .dateAnswers(in: .current))
        #expect(String(localized: message).contains(month))
    }

    /// A Hebrew month covers other days than the Gregorian one a bound states, so only a full day reads in the
    /// participant's calendar.
    @Test
    func aPartialBoundReadsInTheGregorianCalendar() {
        let hebrew = Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .hebrew), timeZone: Self.utc)
        func text(_ bound: DateComponents) -> String {
            QuestionnaireResponses.formattedDate(bound, in: .dateAnswers(in: Self.utc), base: hebrew)
        }
        #expect(text(DateComponents(year: 2026)) == "2026")
        #expect(text(DateComponents(year: 2026, month: 8)) == "August 2026")
        #expect(text(DateComponents(year: 2026, month: 8, day: 1)).contains("5786"))
    }

    /// A day without a time is no instant: it is written as stated, without a midnight or the device's offset.
    @Test
    func aDayDateTimeExportsWithoutATime() throws {
        let source = try Self.questionnaire {
            Section("s1") {
                DateQuestion.dateTime("measured-on", "Measured on").initialValue(DateComponents(year: 2026, month: 9, day: 1))
            }
        }
        let (json, imported) = try Self.roundTrip(source, in: Self.tokyo)
        #expect(Self.initial("measured-on", in: json) == ["valueDateTime": "2026-09-01"])
        #expect(try Self.task("measured-on", in: imported).initialValue == Self.task("measured-on", in: source).initialValue)
    }

    @Test
    func boundsExportTypedLikeTheirAnswers() throws {
        let opening = Style.dateAndTime.answer(for: Self.morning, in: Self.tokyo)
        let closing = Style.dateAndTime.answer(for: Self.morning.addingTimeInterval(8 * 3600), in: Self.tokyo)
        let source = try Self.questionnaire {
            Section("s1") {
                DateQuestion("birth-date", "Birth date")
                    .range(from: DateComponents(year: 1900, month: 1, day: 1), to: DateComponents(year: 2026, month: 12, day: 3))
                DateQuestion.dateTime("measured-at", "Measured at")
                    .range(from: opening, to: closing)
                DateQuestion.time("woke-at", "Woke at")
                    .range(from: DateComponents(hour: 4, minute: 0, second: 0), to: DateComponents(hour: 11, minute: 30, second: 0))
            }
        }
        let (json, imported) = try Self.roundTrip(source, in: Self.tokyo)
        #expect(Self.bound("minValue", of: "birth-date", in: json) == ["valueDate": "1900-01-01"])
        #expect(Self.bound("maxValue", of: "birth-date", in: json) == ["valueDate": "2026-12-03"])
        #expect(Self.bound("minValue", of: "measured-at", in: json) == ["valueDateTime": "2026-12-03T09:30:00+09:00"])
        #expect(Self.bound("maxValue", of: "measured-at", in: json) == ["valueDateTime": "2026-12-03T17:30:00+09:00"])
        #expect(Self.bound("minValue", of: "woke-at", in: json) == ["valueTime": "04:00:00"])
        #expect(Self.bound("maxValue", of: "woke-at", in: json) == ["valueTime": "11:30:00"])
        for id in ["birth-date", "measured-at", "woke-at"] {
            let exported = try Self.config(of: Self.task(id, in: source))
            let read = try Self.config(of: Self.task(id, in: imported))
            #expect(read.minValue == exported.minValue, "\(id)")
            #expect(read.maxValue == exported.maxValue, "\(id)")
        }
    }

    @Test
    func aDateBoundWithoutAYearFailsTheExport() throws {
        let source = try Self.questionnaire {
            Section("s1") {
                DateQuestion("birth-date", "Birth date").range(from: DateComponents(month: 1, day: 1))
            }
        }
        #expect(throws: (any Error).self) {
            try ModelsR4.Questionnaire(source)
        }
    }

    /// A condition on a date and time question may name only a date. The export writes it as a `dateTime`, which is
    /// what the question's answers are, so the pair rules decide it as the form does.
    @Test
    func aDateConditionOnADateTimeQuestionExportsAsADateTime() throws {
        let threshold = DateComponents(year: 2026, month: 12, day: 2)
        let condition = GroveQuestionnaire.Questionnaire.Condition.all([
            .responseValueComparison(taskId: "seen", operator: .greaterThan, value: .date(threshold)),
            .responseValueComparison(taskId: "born", operator: .lessThan, value: .date(threshold))
        ])
        let tasks: [GroveQuestionnaire.Questionnaire.Task] = [
            .init(id: "seen", title: "Seen", kind: .dateTime(.init(style: .dateAndTime))),
            .init(id: "born", title: "Born", kind: .dateTime(.init(style: .dateOnly))),
            .init(id: "note", title: "Note", kind: .freeText(.init()), enabledCondition: condition)
        ]
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "dates",
                url: try #require(URL(string: "https://example.org/fhir/Questionnaire/dates")),
                version: "1.0.0",
                language: "en-US",
                title: "Dates",
                explainer: ""
            ),
            sections: [.init(id: "section", tasks: tasks)]
        )
        let (json, imported) = try Self.roundTrip(questionnaire, in: Self.utc)
        let conditions = try #require(Self.item("note", in: json)?["enableWhen"] as? [JSONObject])
        #expect(Set(conditions.compactMap { $0["answerDateTime"] as? String }) == ["2026-12-02"])
        #expect(Set(conditions.compactMap { $0["answerDate"] as? String }) == ["2026-12-02"])

        func responses(to questionnaire: GroveQuestionnaire.Questionnaire, seenOn day: Int, note text: String?) -> QuestionnaireResponses {
            let responses = QuestionnaireResponses(questionnaire: questionnaire)
            let seen = DateComponents(timeZone: Self.utc, year: 2026, month: 12, day: day, hour: 10, minute: 30, second: 0)
            responses.responses["seen"] = .init(value: .date(seen))
            responses.responses["born"] = .init(value: .date(DateComponents(year: 1990, month: 5, day: 4)))
            if let text {
                responses.responses["note"] = .init(value: .string(text))
            }
            return responses
        }
        for (day, text) in [(3, "Shown"), (2, nil), (1, nil)] {
            for source in [questionnaire, imported] {
                let responses = responses(to: source, seenOn: day, note: text)
                #expect(responses.shouldEnable(task: try Self.task("note", in: source)) == (text != nil))
                _ = try ResourceBuilder().pair(
                    from: responses,
                    renderedIn: questionnaireResponseTestLocale,
                    authored: questionnaireResponseTestAuthoredAt,
                    authoredTimeZone: Self.utc
                )
            }
        }
    }

    @Test
    func pairValidationOrdersDateTimeBoundsByInstant() throws {
        // At most 10:00 UTC.
        let measuredAt = DateQuestion.dateTime("measured-at", "Measured at")
            .range(to: DateComponents(timeZone: Self.utc, year: 2026, month: 12, day: 3, hour: 10, minute: 0, second: 0))
        let source = try Self.questionnaire {
            Section("s1") {
                measuredAt
            }
        }
        let berlinWinter = try #require(TimeZone(secondsFromGMT: 3600))
        func pair(answeredAtHour hour: Int) throws -> ResourcePair {
            let responses = QuestionnaireResponses(questionnaire: source)
            responses[measuredAt] = DateComponents(timeZone: berlinWinter, year: 2026, month: 12, day: 3, hour: hour, minute: 30, second: 0)
            return try ResourceBuilder().pair(
                from: responses,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: berlinWinter
            )
        }
        // 10:30 in Berlin is 09:30 UTC: within the bound, though its text sorts after it.
        _ = try pair(answeredAtHour: 10)
        // 11:30 in Berlin is 10:30 UTC.
        #expect(throws: ContractError.self) {
            try pair(answeredAtHour: 11)
        }
    }

    @Test
    func pairValidationComparesDateAndTimeBoundsInFull() throws {
        let birthDate = DateQuestion("birth-date", "Birth date")
            .range(from: DateComponents(year: 2026, month: 1, day: 1), to: DateComponents(year: 2026, month: 12, day: 3))
        let wokeAt = DateQuestion.time("woke-at", "Woke at")
            .range(from: DateComponents(hour: 4, minute: 0, second: 0), to: DateComponents(hour: 11, minute: 30, second: 0))
        let source = try Self.questionnaire {
            Section("s1") {
                birthDate
                wokeAt
            }
        }
        func pair(born: DateComponents, woke: DateComponents) throws -> ResourcePair {
            let responses = QuestionnaireResponses(questionnaire: source)
            responses[birthDate] = born
            responses[wokeAt] = woke
            return try ResourceBuilder().pair(
                from: responses,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        let inRange = (born: DateComponents(year: 2026, month: 6, day: 1), woke: DateComponents(hour: 11, minute: 0, second: 0))
        _ = try pair(born: inRange.born, woke: inRange.woke)
        // Past the bound within its year and its hour, which a comparison of the leading number alone accepted.
        #expect(throws: ContractError.self) {
            try pair(born: DateComponents(year: 2026, month: 12, day: 25), woke: inRange.woke)
        }
        #expect(throws: ContractError.self) {
            try pair(born: inRange.born, woke: DateComponents(hour: 11, minute: 45, second: 0))
        }
    }

    @Test
    func pairValidationComparesTimesByValue() {
        // A bound is inclusive, however its seconds are spelled.
        #expect(PairRules.lessThanOrEqual("11:30:00.0", "11:30:00", valueKey: "valueTime") == true)
        #expect(PairRules.lessThanOrEqual("11:30:00", "11:30:00.0", valueKey: "valueTime") == true)
        #expect(PairRules.lessThanOrEqual("11:30:00.5", "11:30:00", valueKey: "valueTime") == false)
        // A leap second is the last second of its minute, not the first of the next.
        #expect(PairRules.lessThanOrEqual("13:00:00", "12:59:60", valueKey: "valueTime") == false)
    }

    /// Imported times, dates with a time and time options keep the digits of their fraction as written, trailing zeros
    /// included, and a date and time keeps its offset: in the stored answer, a draft, and both exports. Options `.5` and
    /// `.50` stay two options with their own ids, of which only `.50` is selected, and a fraction longer than FHIRModels
    /// adds up in 64 bits keeps its whole second, so the condition `> 12:00:10` holds.
    @Test
    func importedTimesKeepTheirDigits() throws {
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/fhir/Questionnaire/digits", "version": "1.0.0",
            "status": "active", "language": "en-US",
            "item": [
                ["linkId": "woke-at", "text": "Woke at", "type": "time", "initial": [["valueTime": "07:30:00.000"]]],
                ["linkId": "measured-at", "text": "Measured at", "type": "dateTime", "initial": [["valueDateTime": "2026-12-03T09:30:00.1234567890+09:00"]]],
                [
                    "linkId": "slot", "text": "Slot", "type": "choice",
                    "answerOption": [["valueTime": "08:00:00.5"], ["valueTime": "08:00:00.50", "initialSelected": true]]
                ],
                ["linkId": "long", "text": "Long", "type": "time", "initial": [["valueTime": "12:00:20.000000000000000000"]]],
                [
                    "linkId": "later", "text": "Later", "type": "boolean",
                    "enableWhen": [["question": "long", "operator": ">", "answerTime": "12:00:10"]]
                ],
                ["linkId": "exact", "text": "Exact", "type": "boolean", "enableWhen": [["question": "slot", "operator": "=", "answerTime": "08:00:00.50"]]],
                ["linkId": "coarser", "text": "Coarser", "type": "boolean", "enableWhen": [["question": "slot", "operator": "=", "answerTime": "08:00:00.5"]]]
            ] as [JSONObject]
        ]
        let fhir = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        let questionnaire = try GroveQuestionnaire.Questionnaire(fhir, clock: .fixed(at: questionnaireResponseTestAuthoredAt, in: Self.berlin))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(responses.responses["woke-at"].value == .date(DateComponents(hour: 7, minute: 30, second: 0), secondFraction: "000"))
        let measuredAt = DateComponents(timeZone: TimeZone(secondsFromGMT: 9 * 3600), year: 2026, month: 12, day: 3, hour: 9, minute: 30, second: 0)
        #expect(responses.responses["measured-at"].value == .date(measuredAt, secondFraction: "1234567890"))
        let slot = try #require(questionnaire.allTasks.first { $0.id == "slot" })
        guard case .choice(let config) = slot.kind.variant else {
            Issue.record("The slot is a choice")
            return
        }
        #expect(config.options.map(\.id) == ["time|08:00:00.5", "time|08:00:00.50"])
        #expect(responses.responses["slot"].value == .choice(.init(selectedOptions: ["time|08:00:00.50"])))
        let longFraction = String(repeating: "0", count: 18)
        #expect(responses.responses["long"].value == .date(DateComponents(hour: 12, minute: 0, second: 20), secondFraction: longFraction))
        let later = try #require(questionnaire.allTasks.first { $0.id == "later" })
        #expect(responses.shouldEnable(task: later))
        // The selected `.50` meets a condition on `.50`; one on `.5` states another precision, so it is unknown.
        let exact = try #require(questionnaire.allTasks.first { $0.id == "exact" })
        #expect(responses.shouldEnable(task: exact))
        #expect(responses.firstUndecidedItem()?.id == "coarser")

        let draft = try JSONDecoder().decode(QuestionnaireResponses.Draft.self, from: JSONEncoder().encode(responses.draft()))
        let resumed = try QuestionnaireResponses(questionnaire: questionnaire, resuming: draft)
        for id in ["woke-at", "measured-at", "slot", "long"] {
            #expect(resumed.responses[id] == responses.responses[id], "\(id)")
        }
        #expect(resumed.shouldEnable(task: exact))
        #expect(resumed.firstUndecidedItem()?.id == "coarser")

        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(ModelsR4.Questionnaire(questionnaire))) as? JSONObject)
        #expect(Self.initial("woke-at", in: json) == ["valueTime": "07:30:00.000"])
        #expect(Self.initial("measured-at", in: json) == ["valueDateTime": "2026-12-03T09:30:00.1234567890+09:00"])
        let options = Self.item("slot", in: json)?["answerOption"] as? [JSONObject]
        #expect(options?.map { $0["valueTime"] as? String } == ["08:00:00.5", "08:00:00.50"])
        #expect(options?.map { $0["initialSelected"] as? Bool } == [nil, true])
        #expect(Self.initial("long", in: json) == ["valueTime": "12:00:20.\(longFraction)"])

        // The resumed answers are exported, as a resumed form exports them, in progress while `coarser` is undecided.
        let response = try ModelsR4.QuestionnaireResponse(
            resumed,
            status: .inProgress,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let answers = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? JSONObject)
        func answer(_ linkId: String, _ key: String) -> String? {
            (Self.item(linkId, in: answers)?["answer"] as? [JSONObject])?.first?[key] as? String
        }
        #expect(answer("woke-at", "valueTime") == "07:30:00.000")
        #expect(answer("measured-at", "valueDateTime") == "2026-12-03T09:30:00.1234567890+09:00")
        #expect(answer("slot", "valueTime") == "08:00:00.50")
        #expect((Self.item("slot", in: answers)?["answer"] as? [JSONObject])?.count == 1)
        #expect(answer("long", "valueTime") == "12:00:20.\(longFraction)")
    }

    /// A time whose seconds were set after it was read is imported as it now writes them, also a whole second.
    @Test(arguments: [ // swiftlint:disable force_unwrapping
        ("08:00:05.50", Decimal(string: "7.25")!, 7, "25"),
        ("08:00:05", Decimal(7), 7, ""),
        // FHIRModels writes an edited second with at most 15 digits of its fraction, so this one reads as a whole second.
        ("08:00:05.50", Decimal(string: "7.0000000000000001")!, 7, "")
    ]) // swiftlint:enable force_unwrapping
    func anEditedTimeIsImportedAsItNowReads(text: String, second: Decimal, whole: Int, fraction: String) throws {
        var time = try FHIRTime(text)
        time.second = second
        var start = ModelsR4.QuestionnaireItem(linkId: "start", type: FHIRPrimitive(.time))
        start.text = "Start"
        start.initial = [QuestionnaireItemInitial(value: .time(FHIRPrimitive(time)))]
        var later = ModelsR4.QuestionnaireItem(linkId: "later", type: FHIRPrimitive(.boolean))
        later.text = "Later"
        later.enableWhen = [
            QuestionnaireItemEnableWhen(answer: .time(FHIRPrimitive(FHIRTime("08:00:06"))), operator: FHIRPrimitive(.greaterThan), question: "start")
        ]
        var fhir = ModelsR4.Questionnaire(status: FHIRPrimitive(.active))
        fhir.url = "https://example.org/fhir/Questionnaire/edited"
        fhir.version = "1.0.0"
        fhir.language = "en-US"
        fhir.item = [start, later]
        let questionnaire = try GroveQuestionnaire.Questionnaire(fhir, clock: .fixed(at: questionnaireResponseTestAuthoredAt, in: Self.berlin))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(responses.responses["start"].value == .date(DateComponents(hour: 8, minute: 0, second: whole), secondFraction: fraction))
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled])
    }

    /// A decimal or quantity bound that FHIR cannot write, such as infinity, is refused when the questionnaire is written,
    /// also beside a completed or amended response whose question has no answer.
    @Test(arguments: [
        (GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig.ValueKind.decimal, QuestionnaireResponseStatus.completed),
        (.quantity, .amended)
    ])
    func aBoundFHIRCannotWriteIsRefused(valueKind: GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig.ValueKind, status: QuestionnaireResponseStatus) throws {
        let questionnaire = try Self.questionnaire {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(
                    id: "weight",
                    title: "Weight",
                    kind: .numeric(.init(inputMode: .numberPad(.decimal), maximum: .infinity, unit: "kg", valueKind: valueKind))
                )
            ])
        }
        let refusal = #expect(throws: ExportError.self) { try ModelsR4.Questionnaire(questionnaire) }
        #expect(refusal?.errorDescription?.contains("inf of 'weight' is not a decimal FHIR can write") == true)
        let error = #expect(throws: FHIRResponseConversionError.self) {
            try ModelsR4.QuestionnaireResponse(
                QuestionnaireResponses(questionnaire: questionnaire),
                status: status,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        #expect(error?.errorDescription?.contains("inf of 'weight' is not a decimal FHIR can write") == true)
    }

    /// A native condition on a value FHIR cannot write is refused by the export and decides nothing in the form: a day the
    /// calendar does not have (FHIRModels would write 2026-02-32 as 2026-02), and a nanosecond beyond a second.
    @Test(arguments: [
        (GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style.dateOnly, DateComponents(year: 2026, month: 2, day: 32)),
        (.timeOnly, DateComponents(hour: 12, minute: 0, second: 0, nanosecond: 1_000_000_000))
    ])
    func aConditionFHIRCannotWriteIsRefused(style: GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style, value: DateComponents) throws {
        let questionnaire = try Self.questionnaire {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "at", title: "At", kind: .dateTime(.init(style: style))),
                .init(
                    id: "note",
                    title: "Note",
                    kind: .freeText(.init()),
                    enabledCondition: .responseValueComparison(taskId: "at", operator: .equal, value: .date(value))
                )
            ])
        }
        let error = #expect(throws: ExportError.self) { try ModelsR4.Questionnaire(questionnaire) }
        #expect(error?.errorDescription?.contains("enableWhen condition is no value FHIR can write") == true)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let answer: QuestionnaireResponses.Response.Value = style == .dateOnly
            ? .date(DateComponents(year: 2026, month: 2))
            : .date(DateComponents(hour: 12, minute: 0, second: 0), secondFraction: "1")
        responses.responses["at"] = .init(value: answer)
        #expect(responses.evaluateEnablement().states == [.enabled, .unknown])
    }

    /// The form refuses a native answer FHIR cannot write also when no condition reads it, by the rule of the export: a
    /// fractional leap second and a day the calendar does not have. A date's bound compares dates, so a nanosecond left out
    /// of both does not count.
    @Test
    func theFormRefusesADateOrTimeFHIRCannotWrite() throws {
        let bound = DateComponents(timeZone: .gmt, year: 2026, month: 12, day: 3, hour: 9, minute: 30, second: 0, nanosecond: 250_000_000)
        let questionnaire = try Self.questionnaire {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "at", title: "At", kind: .dateTime(.init(style: .timeOnly))),
                .init(id: "day", title: "Day", kind: .dateTime(.init(style: .dateOnly, maxValue: bound)))
            ])
        }
        let tasks = questionnaire.sections.flatMap(\.tasks)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["at"] = .init(value: .date(DateComponents(hour: 12, minute: 0, second: 60), secondFraction: "0"))
        responses.responses["day"] = .init(value: .date(DateComponents(year: 2026, month: 2, day: 29)))
        #expect(responses.validateResponse(for: tasks[0]).isInvalid)
        #expect(responses.validateResponse(for: tasks[1]).isInvalid)
        var sameDay = bound
        sameDay.nanosecond = 250_000_001
        responses.responses["day"] = .init(value: .date(sameDay))
        #expect(responses.validateResponse(for: tasks[1]).isOk)
    }

    /// A date and time bound with a fractional leap second is refused at import, as the guide admits only whole ones; a
    /// whole leap second is a bound. (`60.5` already fails in FHIRModels, whose value of the second exceeds 60.)
    @Test(arguments: [("2016-12-31T23:59:60.0Z", false), ("2016-12-31T23:59:60Z", true)])
    func aFractionalLeapSecondBoundIsRefused(bound: String, isBound: Bool) throws {
        var at = ModelsR4.QuestionnaireItem(linkId: "at", type: FHIRPrimitive(.dateTime))
        at.text = "At"
        at.extension = [Extension(url: "http://hl7.org/fhir/StructureDefinition/maxValue", value: .dateTime(FHIRPrimitive(try DateTime(bound))))]
        var fhir = ModelsR4.Questionnaire(status: FHIRPrimitive(.active))
        fhir.url = "https://example.org/fhir/Questionnaire/leap"
        fhir.version = "1.0.0"
        fhir.language = "en-US"
        fhir.item = [at]
        func imported() throws -> GroveQuestionnaire.Questionnaire {
            try GroveQuestionnaire.Questionnaire(fhir, clock: .fixed(at: questionnaireResponseTestAuthoredAt, in: Self.berlin))
        }
        guard isBound else {
            let error = #expect(throws: GroveQuestionnaire.Questionnaire.ConversionError.self) { try imported() }
            #expect(error?.errorDescription?.hasPrefix("Invalid temporal answer bound") == true)
            return
        }
        let task = try #require(try imported().sections.first?.tasks.first)
        guard case .dateTime(let config) = task.kind.variant else {
            Issue.record("The question is a dateTime")
            return
        }
        #expect(config.maxValue?.second == 60)
    }

    /// The offset of a named zone is the one at the answer's whole second, also when its fraction ends a hair before a
    /// daylight saving change; a leap second keeps the offset of its minute.
    @Test(arguments: [(59, "9999999999", "2026-03-08T01:59:59.9999999999-08:00"), (60, "", "2026-03-08T01:59:60-08:00")])
    func aFractionBeforeADaylightSavingChangeKeepsItsOffset(second: Int, fraction: String, expected: String) throws {
        let questionnaire = try Self.questionnaire {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "at", title: "At", kind: .dateTime(.init(style: .dateAndTime)))
            ])
        }
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let answer = DateComponents(timeZone: zone, year: 2026, month: 3, day: 8, hour: 1, minute: 59, second: second)
        responses.responses["at"] = .init(value: .date(answer, secondFraction: fraction))
        let response = try ModelsR4.QuestionnaireResponse(
            responses,
            status: .inProgress,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? JSONObject)
        let written = (Self.item("at", in: json)?["answer"] as? [JSONObject])?.first?["valueDateTime"] as? String
        #expect(written == expected)
    }

    /// A native fraction that is not ASCII digits, or the fraction of a leap second, is no value: a comparison with it is
    /// unknown, and the export refuses the answer.
    @Test(arguments: [(59, "x"), (60, "0")])
    func aFractionNoTimeCanHaveIsRefused(second: Int, fraction: String) throws {
        let components = DateComponents(hour: 23, minute: 59, second: second)
        #expect(EnablementTemporal(components, fraction: fraction, kind: .time) == nil)
        let questionnaire = try Self.questionnaire {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "at", title: "At", kind: .dateTime(.init(style: .timeOnly)))
            ])
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["at"] = .init(value: .date(components, secondFraction: fraction))
        let error = #expect(throws: FHIRResponseConversionError.self) {
            try ModelsR4.QuestionnaireResponse(
                responses,
                status: .inProgress,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
        }
        #expect(error?.errorDescription == "The date or time with the fraction '\(fraction)' is no value FHIR can write")
    }

    @Test
    func inclusiveDateTimeBoundsCompareInstants() {
        let bound = "2026-12-03T10:00:00Z"
        let sameInstant = "2026-12-03T11:00:00.0+01:00"
        let later = "2026-12-03T11:00:00.5+01:00"
        #expect(PairRules.lessThanOrEqual(sameInstant, bound, valueKey: "valueDateTime") == true)
        #expect(PairRules.lessThanOrEqual(bound, sameInstant, valueKey: "valueDateTime") == true)
        #expect(PairRules.lessThanOrEqual(later, bound, valueKey: "valueDateTime") == false)
    }
}
