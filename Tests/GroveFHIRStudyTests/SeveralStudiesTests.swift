//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
@testable import GroveFHIRStudy
import GroveStudyDefinition
import Testing


/// A user who takes part in two studies of an app at the same time.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct SeveralStudiesTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private typealias App = StudyRegistrationTests.App

    /// A study with a weekly task and an ECG that leads to another one. The components of all studies have the same ids.
    ///
    /// - Parameter firstSchedule: The number of the weekly schedule. The next two ones are those of the ECG.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func study(_ id: UUID, firstSchedule: Int, revision: UInt = 1, hasECG: Bool = true) throws -> StudyBundle {
        var study = TestStudy()
        study.id = id
        study.revision = revision
        try study.addArticle(1, ["en-US": ("Weekly", nil)])
        study.addSchedule(firstSchedule, of: 1, .repeated(.weekly(weekday: nil, hour: 6)))
        if hasECG {
            try study.addArticle(2, ["en-US": ("ECG", nil)])
            study.addSchedule(firstSchedule + 1, of: 2, .once(.event(.enrollment)))
            study.addSchedule(firstSchedule + 2, of: 2, .once(.event(.completedTask(componentId: TestStudy.uuid(2)), offsetInDays: 5)))
        }
        return try study.bundle()
    }

    /// Whatever happens in one study, the tasks of the other one stay as they are.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changesOfTheOtherStudy() async throws {
        let server = TestServer()
        let today = StudyRegistrationTests.Today("2027-01-05")
        let (phone, tablet) = (try await App(server, today), try await App(server, today))
        let study = try study(TestStudy.uuid(0xAC), firstSchedule: 150)
        let participation = StudyParticipation(joinedOn: "2027-01-05", until: "2027-01-20")
        var expected = [
            "1 151 2027-01-05 open", "1 150 2027-01-05 open", "1 150 2027-01-12 open", "1 150 2027-01-19 open"
        ]
        func occurrences(_ app: App) -> [String] {
            app.occurrences.filter { $0.contains(" 15") }
        }

        var otherParticipation = StudyParticipation(joinedOn: "2027-01-05")
        try await phone.start(study, participation)
        try await phone.start(self.study(TestStudy.id, firstSchedule: 110), otherParticipation)
        #expect(occurrences(phone) == expected)
        // An ECG only leads to one in the same study.
        try await phone.complete(111, on: "2027-01-05")
        #expect(phone.occurrences.contains("1 112 2027-01-10 open"))
        #expect(occurrences(phone) == expected)
        try await phone.complete(151, on: "2027-01-05")
        expected[0] = "1 151 2027-01-05 done"
        expected.insert("1 152 2027-01-10 open", at: 2)
        #expect(occurrences(phone) == expected)

        // The other study loses tasks, the user starts it over, and then leaves it.
        today.set("2027-01-08")
        let otherStudy = try self.study(TestStudy.id, firstSchedule: 110, revision: 2, hasECG: false)
        try await phone.start(otherStudy, otherParticipation)
        #expect(!phone.occurrences.contains("1 112 2027-01-10 open"))
        #expect(occurrences(phone) == expected)
        otherParticipation.rejoin(on: "2027-01-08", .startOver)
        try await phone.start(otherStudy, otherParticipation)
        #expect(phone.occurrences.contains("2 110 2027-01-15 open"))
        #expect(occurrences(phone) == expected)
        otherParticipation.leave(on: "2027-01-09")
        today.set("2027-01-09")
        try await phone.start(otherStudy, otherParticipation)
        #expect(phone.occurrences.filter { $0.hasPrefix("2") } == ["2 110 2027-01-08 open"])
        #expect(occurrences(phone) == expected)
        try await phone.start(study, participation)
        #expect(occurrences(phone) == expected)
        // The order in which another device registers them doesn't matter.
        try await tablet.start(otherStudy, otherParticipation)
        try await tablet.start(study, participation)
        #expect(tablet.occurrences == phone.occurrences)
    }

    /// The components of both studies have the same ids, but not the same content.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func componentOfTheRightStudy() async throws {
        let app = try await App(TestServer(), StudyRegistrationTests.Today("2027-01-05"))
        let participation = StudyParticipation(joinedOn: "2027-01-05")
        let ids = [TestStudy.id, TestStudy.uuid(0xAC)]
        let studies = [try study(ids[0], firstSchedule: 110), try study(ids[1], firstSchedule: 150)]
        for study in studies {
            try await app.start(study, participation)
        }
        for (schedule, id) in [(110, ids[0]), (150, ids[1])] {
            let occurrences = app.scheduler.occurrences(on: "2027-01-05")
            let occurrence = try #require(occurrences.first { StudyTaskOrigin($0)?.schedule == TestStudy.uuid(schedule) })
            #expect(StudyTaskOrigin(occurrence)?.study == id)
            #expect(studies.filter { $0.studyDefinition.component(for: occurrence, in: participation) != nil }.map(\.id) == [id])
        }
    }

    /// The ids of schedules have to be unique in an app. If they aren't, the study that was there first keeps its task.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func scheduleThatBothStudiesHave() async throws {
        let app = try await App(TestServer(), StudyRegistrationTests.Today("2027-01-05"))
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study(TestStudy.id, firstSchedule: 110, hasECG: false), participation)
        let expected = app.occurrences
        #expect(expected.count == 13)

        // The weekly task has the same id as the one of the first study.
        let otherStudy = try study(TestStudy.uuid(0xAC), firstSchedule: 110)
        #expect(try await app.scheduler.register(otherStudy, for: participation) == .done)
        let id = TaskIdentifier(system: "https://example.org/tasks", value: "study.1.abcdef00-0000-4000-8000-00000000006e")
        #expect(app.scheduler.issues == [.otherTaskSet(task: id, set: StudyTasks.set(of: TestStudy.id))])
        #expect(app.occurrences == ["1 111 2027-01-05 open"] + expected)
        participation.leave(on: "2027-01-05")
        #expect(try await app.scheduler.register(otherStudy, for: participation) == .done)
        #expect(app.occurrences == expected)
    }
}
