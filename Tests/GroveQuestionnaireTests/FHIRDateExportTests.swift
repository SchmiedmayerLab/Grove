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

    @Test
    func importedDateTimeKeepsCalendarAndFractionalPrecision() throws {
        let fraction = "123456789012300"
        let resource = Self.wireQuestionnaire([
            Self.wireItem(
                "day",
                type: .dateTime,
                initial: .dateTime(.init(DateTime("2026-12-03"))),
                minimum: .dateTime(.init(DateTime("2026-12")))
            ),
            Self.wireItem(
                "timestamp",
                type: .dateTime,
                initial: .dateTime(.init(try DateTime("2026-12-03T09:30:00." + fraction + "+09:00"))),
                minimum: .dateTime(.init(DateTime("2026-12-03T08:30:00.00100+09:00")))
            ),
            Self.wireItem(
                "clock",
                type: .time,
                initial: .time(.init(FHIRTime("11:30:00.0300"))),
                minimum: .time(.init(FHIRTime("11:00:00.1000")))
            )
        ])
        let imported = try GroveQuestionnaire.Questionnaire(
            resource, clock: .fixed(at: questionnaireResponseTestAuthoredAt, in: Self.berlin)
        )
        let (export, _) = try Self.roundTrip(imported, in: Self.berlin)
        #expect(Self.initial("day", in: export) == ["valueDateTime": "2026-12-03"])
        #expect(Self.bound("minValue", of: "day", in: export) == ["valueDateTime": "2026-12"])
        #expect(Self.initial("timestamp", in: export) == ["valueDateTime": "2026-12-03T01:30:00." + fraction + "+01:00"])
        #expect(Self.bound("minValue", of: "timestamp", in: export) == ["valueDateTime": "2026-12-03T08:30:00.00100+09:00"])
        #expect(Self.initial("clock", in: export) == ["valueTime": "11:30:00.0300"])
        #expect(Self.bound("minValue", of: "clock", in: export) == ["valueTime": "11:00:00.1000"])
        let responses = QuestionnaireResponses(questionnaire: imported)
        let entered = try Self.responseJSON(responses)
        #expect(Self.answer("day", in: entered) == ["valueDateTime": "2026-12-03"])
        #expect(Self.answer("timestamp", in: entered) == ["valueDateTime": "2026-12-03T01:30:00." + fraction + "+01:00"])
        #expect(Self.answer("clock", in: entered) == ["valueTime": "11:30:00.0300"])
        responses.responses["clock"].value = .date(DateComponents(hour: 11, minute: 30, nanosecond: 41_000_000))
        #expect(try Self.answer("clock", in: Self.responseJSON(responses)) == ["valueTime": "11:30:00.041"])
    }

    @Test
    func editedTimeDoesNotRestoreImportedFraction() throws {
        let imported = try Self.questionnaireWithPreciseClock()
        let responses = QuestionnaireResponses(questionnaire: imported)
        let initial = try #require(responses.responses["clock"].value.dateValue)
        let entered = DateComponents(hour: 11, minute: 30, second: 0, nanosecond: 123_456_789)
        try #require(initial == entered)
        #expect(try Self.answer("clock", in: Self.responseJSON(responses)) == ["valueTime": "11:30:00.1234567891"])

        func resumedAnswer() throws -> [String: String] {
            let resumed = try Self.resume(responses.draft(), in: imported)
            return try Self.answer("clock", in: Self.responseJSON(resumed))
        }
        #expect(try resumedAnswer() == ["valueTime": "11:30:00.1234567891"])

        // The date picker writes through this value binding.
        responses.responses["clock"].value.dateValue = DateComponents(hour: 12, minute: 30)
        #expect(try Self.answer("clock", in: Self.responseJSON(responses)) == ["valueTime": "12:30:00"])
        responses.responses["clock"].value.dateValue = entered
        #expect(responses.responses["clock"].value.dateValue == initial)
        #expect(try Self.answer("clock", in: Self.responseJSON(responses)) == ["valueTime": "11:30:00.123456789"])
        #expect(try resumedAnswer() == ["valueTime": "11:30:00.123456789"])
    }

    @Test
    func mismatchedDraftFractionDoesNotReplaceSavedTime() throws {
        let imported = try Self.questionnaireWithPreciseClock()
        let original = try QuestionnaireResponses(questionnaire: imported).draft()
        let seeded = try #require(original.responses.entries["clock"])
        #expect(seeded.importedTemporalFraction == "1234567891")

        var stale = seeded
        let edited = DateComponents(hour: 11, minute: 30, second: 0, nanosecond: 987_654_321)
        stale.value = .date(edited)
        let resumed = try Self.resume(original, in: imported, replacing: ("clock", stale))
        #expect(resumed.responses["clock"].value.dateValue == edited)
        #expect(try Self.answer("clock", in: Self.responseJSON(resumed)) == ["valueTime": "11:30:00.987654321"])

        var wrongDigits = seeded
        wrongDigits.importedTemporalFraction = "1234567892"
        let wrong = try Self.resume(original, in: imported, replacing: ("clock", wrongDigits))
        #expect(try Self.answer("clock", in: Self.responseJSON(wrong)) == ["valueTime": "11:30:00.123456789"])
    }

    @Test
    func draftRetainsTimestampPrecisionAndSavedOffsetInAnotherZone() throws {
        let timestamp = DateTime("2026-12-03T00:30:00.1234567891Z")
        let berlin = try Self.questionnaireWithPreciseTimestamp(timestamp, in: Self.berlin)
        let tokyo = try Self.questionnaireWithPreciseTimestamp(timestamp, in: Self.tokyo)
        let origin = QuestionnaireResponses(questionnaire: berlin)
        let original = try #require(origin.responses["timestamp"].value.dateValue)
        let tokyoAnswers = QuestionnaireResponses(questionnaire: tokyo)
        #expect(try Self.answer("timestamp", in: Self.responseJSON(tokyoAnswers)) == ["valueDateTime": "2026-12-03T09:30:00.1234567891+09:00"])

        let draft = try origin.draft()
        let resumed = try Self.resume(draft, in: tokyo)
        #expect(resumed.responses["timestamp"].value.dateValue == original)
        #expect(try Self.answer("timestamp", in: Self.responseJSON(resumed)) == ["valueDateTime": "2026-12-03T01:30:00.1234567891+01:00"])

        var adjacent = original
        adjacent.nanosecond = 123_456_790
        var stale = try #require(draft.responses.entries["timestamp"])
        stale.value = .date(adjacent)
        let mismatched = try Self.resume(draft, in: tokyo, replacing: ("timestamp", stale))
        #expect(mismatched.responses["timestamp"].value.dateValue == adjacent)
        #expect(try Self.answer("timestamp", in: Self.responseJSON(mismatched)) == ["valueDateTime": "2026-12-03T01:30:00.12345679+01:00"])
    }

    @Test
    func draftTimestampProvenanceRequiresRepresentableOffsets() throws {
        let timestamp = DateTime("2026-12-03T00:30:00.1234567891Z")
        let utc = try Self.questionnaireWithPreciseTimestamp(timestamp, in: Self.utc)
        let utcDraft = try QuestionnaireResponses(questionnaire: utc).draft()

        for (minutes, expectedFraction) in [
            (-841, nil as String?), (-840, "1234567891"), (840, "1234567891"), (841, nil), (900, nil)
        ] {
            let zone = try #require(TimeZone(secondsFromGMT: minutes * 60))
            let other = try Self.questionnaireWithPreciseTimestamp(timestamp, in: zone)
            let otherDraft = try QuestionnaireResponses(questionnaire: other).draft()
            for (draft, target) in [(otherDraft, utc), (utcDraft, other), (otherDraft, other)] {
                let seed = try #require(draft.responses.entries["timestamp"])
                let resumed = try Self.resume(draft, in: target).draft()
                let restored = try #require(resumed.responses.entries["timestamp"])
                #expect(restored.value == seed.value)
                #expect(restored.importedTemporalFraction == expectedFraction, "Offset in minutes: \(minutes)")
            }
        }
    }

    @Test
    func draftTimestampProvenanceDropsHistoricalSubminuteOffset() throws {
        let timestamp = DateTime("1900-01-01T00:30:00.1234567891Z")
        let instant = try timestamp.asNSDate()
        let paris = try #require(TimeZone(identifier: "Europe/Paris"))
        let offset = paris.secondsFromGMT(for: instant)
        try #require(offset == 561)
        let utc = try Self.questionnaireWithPreciseTimestamp(timestamp, in: Self.utc)
        let draft = try QuestionnaireResponses(questionnaire: utc).draft()
        var saved = try #require(draft.responses.entries["timestamp"])
        var components = Calendar.dateAnswers(in: paris).dateComponents(Style.dateAndTime.components, from: instant)
        components.timeZone = paris
        components.nanosecond = 123_456_789
        saved.value = .date(components)
        let resumed = try Self.resume(draft, in: utc, replacing: ("timestamp", saved))
        #expect(resumed.responses["timestamp"].value.dateValue == components)
        #expect(try resumed.draft().responses.entries["timestamp"]?.importedTemporalFraction == nil)
    }

    @Test
    func explicitNanosecondsExportForAnInitialBoundAndAnswer() throws {
        let clock = DateQuestion.time("clock", "Clock")
            .initialValue(DateComponents(hour: 11, minute: 30, nanosecond: 50_000_000))
            .range(to: DateComponents(hour: 12, minute: 15, nanosecond: 123_456_789))
        let source = try Self.questionnaire { Section("s1") { clock } }
        let (json, _) = try Self.roundTrip(source, in: Self.tokyo)
        #expect(Self.initial("clock", in: json) == ["valueTime": "11:30:00.05"])
        #expect(Self.bound("maxValue", of: "clock", in: json) == ["valueTime": "12:15:00.123456789"])
        let responses = QuestionnaireResponses(questionnaire: source)
        responses[clock] = DateComponents(hour: 11, minute: 30, nanosecond: 123_456)
        #expect(try Self.answer("clock", in: Self.responseJSON(responses)) == ["valueTime": "11:30:00.000123456"])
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
    func pairValidationOrdersTimeBoundsByStatedPrecision() {
        let time = "valueTime"
        #expect(PairRules.lessThanOrEqual("11:30:00.0", "11:30:00.0", valueKey: time) == true)
        #expect(PairRules.lessThanOrEqual("11:30:00.0", "11:30:00", valueKey: time) == nil)
        #expect(PairRules.lessThanOrEqual("11:30:00", "11:30:00.0", valueKey: time) == nil)
        #expect(PairRules.lessThanOrEqual("11:30:00.5", "11:30:00", valueKey: time) == nil)
        #expect(PairRules.lessThanOrEqual("11:30:01.0", "11:30:00", valueKey: time) == false)
        #expect(PairRules.lessThanOrEqual("12:59:60", "13:00:00", valueKey: time) == true)
        #expect(PairRules.lessThanOrEqual("13:00:00", "12:59:60", valueKey: time) == false)
    }
}


extension FHIRDateExportTests {
    private static func wireQuestionnaire(_ items: [ModelsR4.QuestionnaireItem]) -> ModelsR4.Questionnaire {
        var questionnaire = ModelsR4.Questionnaire(status: .init(.active))
        questionnaire.url = .init(FHIRURI(stringLiteral: "https://example.org/fhir/Questionnaire/temporal-precision"))
        questionnaire.version = "1.0.0"
        questionnaire.language = "en-US"
        questionnaire.title = "Temporal precision"
        questionnaire.item = items
        return questionnaire
    }

    private static func questionnaireWithPreciseClock() throws -> GroveQuestionnaire.Questionnaire {
        let resource = wireQuestionnaire([
            wireItem(
                "clock",
                type: .time,
                initial: .time(.init(FHIRTime("11:30:00.1234567891"))),
                minimum: .time(.init(FHIRTime("11:00:00")))
            )
        ])
        return try GroveQuestionnaire.Questionnaire(
            resource, clock: .fixed(at: questionnaireResponseTestAuthoredAt, in: berlin)
        )
    }

    private static func questionnaireWithPreciseTimestamp(_ timestamp: DateTime, in zone: TimeZone) throws -> GroveQuestionnaire.Questionnaire {
        let resource = wireQuestionnaire([
            wireItem(
                "timestamp",
                type: .dateTime,
                initial: .dateTime(.init(timestamp)),
                minimum: .dateTime(.init(DateTime(date: timestamp.date)))
            )
        ])
        return try GroveQuestionnaire.Questionnaire(
            resource, clock: .fixed(at: questionnaireResponseTestAuthoredAt, in: zone)
        )
    }

    private static func resume(
        _ original: QuestionnaireResponses.Draft,
        in questionnaire: GroveQuestionnaire.Questionnaire,
        replacing entry: (id: String, value: QuestionnaireResponses.EncodedResponse)? = nil
    ) throws -> QuestionnaireResponses {
        var saved = original.responses
        if let entry {
            saved.entries[entry.id] = entry.value
        }
        let draft = QuestionnaireResponses.Draft(
            responsesId: original.responsesId,
            questionnaireId: original.questionnaireId,
            questionnaireVersion: original.questionnaireVersion,
            savedAt: original.savedAt,
            responses: saved
        )
        let data = try JSONEncoder().encode(draft)
        let decoded = try JSONDecoder().decode(QuestionnaireResponses.Draft.self, from: data)
        return try QuestionnaireResponses(questionnaire: questionnaire, resuming: decoded)
    }

    private static func wireItem(
        _ id: String, type: QuestionnaireItemType, initial: QuestionnaireItemInitial.ValueX, minimum: ModelsR4.Extension.ValueX
    ) -> ModelsR4.QuestionnaireItem {
        var item = ModelsR4.QuestionnaireItem(linkId: .init(FHIRString(id)), type: .init(type))
        item.text = .init(FHIRString(id))
        item.initial = [.init(value: initial)]
        item.extension = [.init(url: "http://hl7.org/fhir/StructureDefinition/minValue", value: minimum)]
        return item
    }

    private static func responseJSON(_ responses: QuestionnaireResponses) throws -> JSONObject {
        let response = try ModelsR4.QuestionnaireResponse(
            responses, renderedIn: questionnaireResponseTestLocale, authored: questionnaireResponseTestAuthoredAt, authoredTimeZone: berlin
        )
        return try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? JSONObject)
    }

    private static func answer(_ linkId: String, in json: JSONObject) -> [String: String] {
        (item(linkId, in: json)?["answer"] as? [JSONObject])?.first as? [String: String] ?? [:]
    }
}
