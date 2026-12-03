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
}
