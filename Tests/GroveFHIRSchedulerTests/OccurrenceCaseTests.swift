//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveFHIRScheduler
import ModelsR4
import Testing


/// The test cases that all platforms share: stored resources and a range of dates as the input, and the occurrences as the expected result.
///
/// The cases are written by hand from `docs/fhir-scheduler/occurrences.md`. Don't generate the expected results from this implementation.
@Suite
struct OccurrenceCaseTests {
    struct Case: Decodable, CustomTestStringConvertible {
        struct Occurrence: Decodable {
            let date: String
            let time: String?
            let state: String
            /// The id of the version that the occurrence is shown with, if there is one.
            let version: String?
            /// The title, in cases that are about it.
            let title: String?
            /// Why the occurrence was skipped or has failed, in cases that are about it.
            let reason: String?
        }

        let name: String
        let from: String
        let to: String
        let occurrences: [Occurrence]
        let reported: [String]

        var testDescription: String {
            name
        }
    }

    static let url = Bundle.module.url(forResource: "occurrence-cases", withExtension: "json")

    static let cases: [Case] = {
        guard let url, let data = try? Data(contentsOf: url), let cases = try? JSONDecoder().decode([Case].self, from: data) else {
            return []
        }
        return cases
    }()

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func casesAreLoaded() {
        #expect(Self.cases.count >= 80)
        #expect(Set(Self.cases.map(\.name)).count == Self.cases.count)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: cases)
    func occurrences(testCase: Case) throws {
        let url = try #require(Self.url)
        let json = try LosslessJSONValue(parsing: Data(contentsOf: url))
        let resources = try #require(json.elements.first { $0["name"]?.text == testCase.name }?["resources"]?.elements)
        var store = ResourceStore()
        for resource in resources {
            let isLoaded = store.load(resource)
            #expect(isLoaded)
        }
        let state = SchedulerState(store.snapshot(generation: 0))
        let from = try #require(LocalDate(testCase.from))
        let to = try #require(LocalDate(testCase.to))
        let occurrences = state.occurrences(in: from...to)
        #expect(occurrences.map(\.date.description) == testCase.occurrences.map(\.date))
        #expect(occurrences.map(\.time?.description) == testCase.occurrences.map(\.time))
        #expect(occurrences.map { String(describing: $0.state) } == testCase.occurrences.map(\.state))
        #expect(occurrences.map(\.version?.id) == testCase.occurrences.map(\.version))
        for (occurrence, expected) in zip(occurrences, testCase.occurrences) {
            #expect(expected.title == nil || occurrence.title.text == expected.title)
            #expect(expected.reason == nil || occurrence.statusReason?.text?.value?.string == expected.reason)
        }
        #expect(state.unsupported.map(\.reference).sorted() == testCase.reported)
        // Asking for single days gives the same result as asking for a range.
        let days = sequence(first: from) { $0 < to ? $0.adding(days: 1) : nil }
        #expect(days.flatMap { state.occurrences(in: $0...$0) } == state.occurrences(in: from...to))
    }
}
