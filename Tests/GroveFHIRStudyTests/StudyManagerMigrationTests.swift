//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
@testable import GroveFHIRScheduler
@testable import GroveFHIRStudy
@_spi(APISupport) @_spi(TestingSupport) @testable import GroveScheduler
@testable import GroveSchedulerMigration
import GroveStudy
import GroveStudyDefinition
import Testing


// These tests belong to the suite that isn't run in parallel, because `StudyManager` stores all studies in one directory and removes those that it doesn't know.
extension StudyMigrationTests {
    /// All events stay on their dates and at their times. Those of the day on which the user has joined count too, also if they were due before that.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func schedulesOfAllKinds() async throws {
        let device = Device()
        // After joining on a Sunday, "every 2 weeks" can mean the other week, because weeks start on Sunday in some regions.
        let joined = try #require((60..<67).map { device.today.adding(days: -$0) }.first { $0.weekday == .wednesday })
        let date = device.today.adding(days: -3)
        let study = try study { study in
            study.schedules = []
            study.addSchedule(150, of: 1, .repeated(.daily(hour: 9, minute: 30)))
            study.addSchedule(151, of: 1, .repeated(.daily(interval: 3, hour: 20), offset: DateComponents(day: 2)))
            study.addSchedule(152, of: 1, .repeated(.weekly(interval: 2, weekday: .tuesday, hour: 6)))
            study.addSchedule(153, of: 1, .repeated(.monthly(day: 15, hour: 9)))
            study.addSchedule(154, of: 1, .once(.date(DateComponents(year: date.year, month: date.month, day: date.day, hour: 9))))
        }
        try await device.manager.enroll(in: study, enrollmentDate: TimeZone.current.start(of: joined).addingTimeInterval(14 * 60 * 60))
        for event in try device.old.queryEvents(for: Device.date(-99)..<Device.date(1)) where event.occurrence.start < Device.date(-9) {
            try event.complete()
        }
        func describe(_ id: String, _ date: LocalDate, _ time: LocalTime?, isDone: Bool) -> String {
            "\(Int(id.suffix(3), radix: 16) ?? 0) \(date) \(time?.description ?? "")\(isDone ? " done" : "")"
        }
        let events = try device.old.queryEvents(for: Device.date(-99)..<Device.date(61)).map { event in
            let times = EventTimes(event.task.schedule)
            let start = event.occurrence.start
            return describe(event.task.id, times.date(of: start), times.time(of: start), isDone: event.isCompleted)
        }
        #expect(Set(events.map { $0.prefix(3) }) == ["150", "151", "152", "153", "154"])
        #expect(events.contains("150 \(joined) 09:30:00 done"))
        #expect(events.contains("152 \(joined.adding(days: 13)) 06:00:00 done"))

        #expect(try await device.migration.register(study, for: StudyParticipation(joinedOn: joined)) == .done)
        let occurrences = device.new.occurrences(in: device.today.adding(days: -99)...device.today.adding(days: 60)).map { occurrence in
            describe(occurrence.id.task.value, occurrence.date, occurrence.time, isDone: occurrence.state == .done)
        }
        #expect(occurrences.sorted() == events.sorted())
        #expect(try device.oldEvents.isEmpty)
    }

    /// The user leaves right after the tasks have moved, or after the old scheduler has deleted them. `StudyManager` then deletes all that it still has.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func leavingAfterTheMove(isStartedAgain: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let study = try study()
        var participation = StudyParticipation(joinedOn: LocalDate(.now).adding(days: -18))
        var device = Device(backend, directory: directory)
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        try device.completeOldEvents(110)
        try device.completeOldEvents(120)
        try device.old.context.save()
        #expect(try await device.migration.register(study, for: participation) == .done)
        if isStartedAgain {
            device = Device(backend, directory: directory)
            #expect(try await device.migration.register(study, for: participation) == .done)
        }
        #expect(try device.old.queryAllOutcomes().isEmpty == isStartedAgain)

        participation.leave(on: device.today)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(try device.migration.unimportedOutcomes().isEmpty)
        try await device.manager.unenroll(from: #require(device.manager.studyEnrollments.first))
        #expect(try device.old.queryAllOutcomes().isEmpty)
        let history = ["110 -18 done", "120 -18 done", "130 -18", "110 -4 done"]
        #expect(device.newOccurrences() == history)

        // The next time that the app starts, the user joins again and continues.
        device = Device(backend, directory: directory)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(device.newOccurrences() == history)
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        // It stays hidden that `StudyManager` creates the tasks again.
        #expect(try !device.old.queryAllTasks().isEmpty)
        #expect(try device.oldEvents.isEmpty)
        participation.rejoin(on: device.today, .resume)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(device.newOccurrences() == history + ["110 10"])
        #expect(try device.oldEvents.isEmpty)
    }

    /// The user has started over in a release that didn't have the new scheduler yet. Only what they have done since counts for the new tasks.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func oldCompletionsSinceStartingOver() async throws {
        let device = Device()
        let study = try study()
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        try device.completeOldEvents(110)
        try device.completeOldEvents(120)
        // It has to look as if this was done on that day.
        let earlier = try #require(try device.old.queryAllOutcomes().first { $0.occurrenceStartDate == Device.date(-18) })
        earlier.setValue(forKey: \.completionDate, to: Device.date(-18))

        var participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
        participation.rejoin(on: device.today.adding(days: -4), .startOver)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(device.newOccurrences(enrollment: 2) == ["110 -4 done", "120 -4 done", "130 -4", "110 10"])
        #expect(device.newOccurrences().isEmpty)
        #expect(try device.migration.unimportedOutcomes().map(\.id) == [earlier.id])
    }

    /// The old scheduler has the tasks of two studies, and the app gets a third one together with the new scheduler.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func severalStudiesMove() async throws {
        let device = Device()
        // Their components have the same ids.
        func smallStudy(_ id: Int, schedule: Int) throws -> StudyBundle {
            var study = TestStudy()
            study.id = TestStudy.uuid(id)
            try study.addArticle(1, ["en-US": ("Weekly", nil)])
            study.addSchedule(schedule, of: 1, .repeated(.weekly(weekday: nil, hour: 0)))
            return try study.bundle()
        }
        let (study, second, third) = (try study(), try smallStudy(0xAC, schedule: 150), try smallStudy(0xAD, schedule: 160))
        for study in [study, second] {
            try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        }
        try device.completeOldEvents(120)
        try device.completeOldEvents(150)
        var participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
        func occurrences(_ schedule: Int) -> [String] {
            device.newOccurrences().filter { $0.hasPrefix("\(schedule)") }
        }

        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(occurrences(120) == ["120 -18 done"])
        // The second study hasn't moved yet.
        let secondInOldScheduler = ["150 -18 done", "150 -11 done", "150 -4 done", "150 3", "150 10", "150 17"]
        #expect(try device.oldEvents == secondInOldScheduler)
        #expect(try device.migration.unimportedOutcomes().count == 3)
        // What the old scheduler has of the others doesn't say that the tasks of the third one are new.
        #expect(try await device.migration.register(third, for: participation) == .done)
        #expect(occurrences(160) == ["160 -18", "160 -11", "160 -4", "160 3", "160 10", "160 17"])

        // The user leaves the first one, and `StudyManager` deletes its tasks.
        let otherParticipation = participation
        participation.leave(on: device.today)
        #expect(try await device.migration.register(study, for: participation) == .done)
        try await device.manager.unenroll(from: #require(device.manager.studyEnrollments.first { $0.studyId == study.id }))
        #expect(try device.oldEvents == secondInOldScheduler)
        #expect(try await device.migration.register(second, for: otherParticipation) == .done)
        #expect(occurrences(150) == secondInOldScheduler)
        #expect(device.newOccurrences().filter { $0.hasSuffix("done") }.count == 4)
        #expect(try device.oldEvents.isEmpty)
        #expect(device.new.issues.isEmpty)
    }

    /// Someone else has moved the tasks of the same study on this device, and has signed out. The next user has joined 10 days ago, on another phone.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextUserOfTheSameStudy() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let study = try study()
        do {
            let device = Device(OnDeviceSchedulerBackend(subject: "Patient/a", persistence: .inMemory), directory: directory)
            try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
            try device.completeOldEvents(110)
            let participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
            #expect(try await device.migration.register(study, for: participation) == .done)
            device.new.disconnect()
            try await device.manager.unenroll(from: #require(device.manager.studyEnrollments.first))
            try device.migration.deleteEarlierData()
        }
        let device = Device(OnDeviceSchedulerBackend(subject: "Patient/b", persistence: .inMemory), directory: directory)
        #expect(try await device.migration.register(study, for: StudyParticipation(joinedOn: device.today.adding(days: -10))) == .done)
        // Without any old data, all tasks count from the day on which the user has joined.
        #expect(device.newOccurrences() == ["110 -10", "120 -10", "130 -10", "110 4", "110 18"])
    }

    /// The ids of schedules have to be unique in an app. If they aren't, the task of the second study stays in the old scheduler, with all that was done.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func scheduleThatBothStudiesHave() async throws {
        let device = Device()
        let studies = try [0xAC, 0xAD].map { id in
            var study = TestStudy()
            study.id = TestStudy.uuid(id)
            try study.addArticle(1, ["en-US": ("Weekly", nil)])
            study.addSchedule(150, of: 1, .repeated(.weekly(weekday: nil, hour: 0)))
            return try study.bundle()
        }
        for study in studies {
            try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        }
        for event in try device.old.queryEvents(for: Device.date(-100)..<Date.now) where event.task.id.contains(studies[1].id.uuidString) {
            try event.complete()
        }
        #expect(try device.old.queryAllOutcomes().count == 3)
        for study in studies {
            #expect(try await device.migration.register(study, for: StudyParticipation(joinedOn: device.today.adding(days: -18))) == .done)
        }
        #expect(device.newOccurrences() == ["150 -18", "150 -11", "150 -4", "150 3", "150 10", "150 17"])
        #expect(try device.oldEvents == ["150 -18 done", "150 -11 done", "150 -4 done", "150 3", "150 10", "150 17"])
        #expect(device.new.issues.count == 1)
    }
}
#endif
