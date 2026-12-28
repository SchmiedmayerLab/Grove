//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRScheduler
@testable import GroveFHIRStudy
import Testing


@Suite
struct StudyParticipationTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func periods(_ participation: StudyParticipation) -> [String] {
        participation.periods.map { "\($0.enrollment): \($0.start) to \($0.end?.description ?? "now")" }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func leavingAndJoiningAgain() {
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        #expect(periods(participation) == ["1: 2027-01-05 to now"])
        participation.leave(on: "2027-02-01")
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-02-01"])
        // The first end counts.
        participation.leave(on: "2027-02-03")
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-02-01"])
        participation.rejoin(on: "2027-03-01", .resume)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-02-01", "1: 2027-03-01 to now"])
        participation.leave(on: "2027-04-01")
        participation.rejoin(on: "2027-05-01", .startOver)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-02-01", "1: 2027-03-01 to 2027-04-01", "2: 2027-05-01 to now"])
    }

    /// An app can do this after the user has installed it again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func joiningAgainWithoutLeaving() {
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        participation.rejoin(on: "2027-02-01", .resume)
        #expect(periods(participation) == ["1: 2027-01-05 to now"])
        participation.rejoin(on: "2027-02-01", .startOver)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-02-01", "2: 2027-02-01 to now"])
        participation.rejoin(on: "2027-02-01", .startOver)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-02-01", "2: 2027-02-01 to 2027-02-01", "3: 2027-02-01 to now"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func knownEnd() {
        var participation = StudyParticipation(joinedOn: "2027-01-05", until: "2027-04-05")
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-04-05"])
        participation.rejoin(on: "2027-02-01", .resume)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-04-05"])
        participation.leave(on: "2027-05-01")
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-04-05"])
        participation.leave(on: "2027-02-01")
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-02-01"])
    }

    /// The user leaves where it is already tomorrow, and joins again somewhere else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func joiningAgainOnTheDayBefore() {
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        participation.leave(on: "2027-03-02")
        participation.rejoin(on: "2027-03-01", .resume)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-03-02", "1: 2027-03-02 to now"])

        participation = StudyParticipation(joinedOn: "2027-01-05")
        participation.leave(on: "2027-03-02")
        participation.rejoin(on: "2027-03-01", .startOver)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-03-01", "2: 2027-03-01 to now"])
    }

    /// The clock of a device can be wrong, or it is in another time zone.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func datesNeverGoBack() {
        var participation = StudyParticipation(joinedOn: "2027-01-05", until: "2027-01-01")
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-01-05"])
        participation = StudyParticipation(joinedOn: "2027-01-05")
        participation.leave(on: "2027-01-04")
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-01-05"])
        participation.rejoin(on: "2027-01-06", .resume)
        participation.leave(on: "2027-01-08")
        participation.rejoin(on: "2027-01-08", .startOver)
        #expect(periods(participation) == ["1: 2027-01-05 to 2027-01-05", "1: 2027-01-06 to 2027-01-08", "2: 2027-01-08 to now"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func encoding() throws {
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        participation.leave(on: "2027-02-01")
        participation.rejoin(on: "2027-03-01", .startOver)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(participation)
        #expect(String(decoding: data, as: UTF8.self) == """
            {"periods":[{"end":"2027-02-01","enrollment":1,"start":"2027-01-05"},{"enrollment":2,"start":"2027-03-01"}]}
            """)
        #expect(try JSONDecoder().decode(StudyParticipation.self, from: data) == participation)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        "[]",
        #"[{"enrollment":2,"start":"2027-01-05"}]"#,
        #"[{"enrollment":1,"start":"2027-01-05","end":"2027-01-04"}]"#,
        #"[{"enrollment":1,"start":"2027-01-05"},{"enrollment":1,"start":"2027-01-06"}]"#,
        #"[{"enrollment":1,"start":"2027-01-05","end":"2027-01-08"},{"enrollment":1,"start":"2027-01-07"}]"#,
        #"[{"enrollment":1,"start":"2027-01-05","end":"2027-01-08"},{"enrollment":3,"start":"2027-01-08"}]"#,
        #"[{"enrollment":1,"start":"2027-01-05","end":"2027-01-08"},{"enrollment":0,"start":"2027-01-08"}]"#,
        #"[{"enrollment":1,"start":"05.01.2027"}]"#
    ])
    func invalidPeriods(json: String) {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(StudyParticipation.self, from: Data(#"{"periods":\#(json)}"#.utf8))
        }
    }
}
