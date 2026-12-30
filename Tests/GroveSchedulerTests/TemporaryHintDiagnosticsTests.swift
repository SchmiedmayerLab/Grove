//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveScheduler
import SwiftData
import Testing


/// Temporary: always fails, to show in the CI log what SwiftData's decoder reports for each hint on this OS.
@Suite(.serialized)
struct TemporaryHintDiagnosticsTests {
    static let hints: [(String, Schedule.NotificationMatchingHint)] = [
        ("none", .none),
        ("components", .components(month: nil, day: nil, hour: nil, minute: 0, second: 0, weekday: nil)),
        ("allDay4", .allDayNotification(weekday: 4)),
        ("allDayNil", .allDayNotification(weekday: nil))
    ]

    @Test
    func report() throws {
        for (name, hint) in Self.hints {
            let url = URL.temporaryDirectory.appending(component: "\(UUID().uuidString).sqlite")
            let writing = ModelContext(try ModelContainer(for: DiagnosticModel.self, configurations: ModelConfiguration(url: url)))
            writing.insert(DiagnosticModel(DiagnosticValue(name: name, hint: hint)))
            try writing.save()
            let reading = ModelContext(try ModelContainer(for: DiagnosticModel.self, configurations: ModelConfiguration(url: url)))
            _ = try #require(try reading.fetch(FetchDescriptor<DiagnosticModel>()).first).value
        }
    }
}


@Model
private final class DiagnosticModel {
    var value: DiagnosticValue

    init(_ value: DiagnosticValue) {
        self.value = value
    }
}


private struct DiagnosticValue: Codable {
    struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    var name: String
    var hint: Schedule.NotificationMatchingHint

    init(name: String, hint: Schedule.NotificationMatchingHint) {
        self.name = name
        self.hint = hint
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? container.decode(String.self, forKey: .name)) ?? "?"
        hint = .none
        let contains = container.contains(.hint)
        let isNil = Result { try container.decodeNil(forKey: .hint) }
        Issue.record("DIAG \(name) contains=\(contains) decodeNil=\(isNil) keys=\(container.allKeys.map(\.stringValue))")
        let value = Result { try container.decodeIfPresent(Schedule.NotificationMatchingHint.self, forKey: .hint) }
        Issue.record("DIAG \(name) decodeIfPresent=\(value)")
        if contains {
            let nested = Result { try container.nestedContainer(keyedBy: AnyKey.self, forKey: .hint).allKeys.map(\.stringValue) }
            Issue.record("DIAG \(name) nestedKeys=\(nested)")
        }
    }
}
