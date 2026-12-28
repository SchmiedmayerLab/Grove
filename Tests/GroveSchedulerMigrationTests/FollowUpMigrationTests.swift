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
@_spi(APISupport) @_spi(TestingSupport) @testable import GroveScheduler
@testable import GroveSchedulerMigration
import ModelsR4
import Testing


/// Tests "Tasks that follow others" in `docs/fhir-scheduler/migration.md`.
///
/// The old scheduler always uses the current time. So these tests do what `StudyManager` does, but in the past.
@Suite(.serialized, .timeLimit(.minutes(5)))
@MainActor
struct FollowUpMigrationTests {
    /// Random numbers that are the same for the same seed (SplitMix64).
    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// A participant who has done ECGs with the old scheduler. All days are relative to today.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private struct Participant {
        let device: Device
        /// The number of days until the next ECG.
        var days = 5

        /// The occurrences in the new scheduler, such as "ecg -4 done".
        var occurrences: [String] {
            let today = device.today
            return device.new.occurrences(in: today.adding(days: -1000)...today.adding(days: 1000)).map { occurrence in
                "\(occurrence.id.task.value) \(occurrence.date.dayNumber - today.dayNumber) \(occurrence.state)"
            }
        }

        /// The day of the ECG that the old scheduler shows, if it isn't done yet.
        var openECG: Int? {
            get throws {
                let events = try device.old.queryEvents(for: Device.date(-1000)..<Device.date(1000))
                let event = events.last { $0.task.id == "ecg" && !$0.isCompleted }
                return event.map { Int(LocalDate($0.occurrence.start).dayNumber - device.today.dayNumber) }
            }
        }

        init(joinedOn day: Int, backend: any FHIRScheduler.Backend = OnDeviceSchedulerBackend(persistence: .inMemory)) throws {
            device = Device(backend) { $0.reason.map { CodeableConcept(text: FHIRPrimitive(FHIRString($0))) } }
            try device.createOldTask("first", since: day, .once(at: Device.date(day + 1, hour: 12)))
        }

        /// Does the first ECG, or the next one.
        func complete(_ task: String = "ecg", on day: Int, hour: Int, reason: String? = nil) throws {
            let date = Device.date(day, hour: hour)
            let events = try device.old.queryEvents(for: Device.date(-1000)..<Device.date(1000))
            let event = try #require(events.last { $0.task.id == task && !$0.isCompleted })
            let outcome = try event.complete(ignoreCompletionPolicy: true) { $0.reason = reason }
            outcome.setValue(forKey: \.completionDate, to: date)
            // This is what `StudyManager` does when it notices the outcome.
            _ = try device.old.createOrUpdateTask(
                id: "ecg",
                title: "Title",
                instructions: "Instructions",
                schedule: .once(at: Device.date(day + days, hour: 12)),
                effectiveFrom: date,
                shadowedOutcomesHandling: .delete
            )
        }

        /// Changes something about the task, as a new revision of the study does. The event stays the same.
        func update(on day: Int) throws {
            let task = try #require(try device.old.queryTasks(for: Device.date(-1000)..<Device.date(1000), predicate: #Predicate { $0.id == "ecg" }).last)
            _ = try device.old.createOrUpdateTask(
                id: "ecg",
                title: "Title \(day)",
                instructions: "Instructions",
                schedule: task.schedule,
                effectiveFrom: Device.date(day, hour: 3),
                shadowedOutcomesHandling: .delete
            )
        }

        func migrate() async throws {
            let ecg = TaskSchedule.once(at: "12:00", starting: .after([.init(task: "first", days: days), .init(task: "ecg", days: days)]))
            let first = try #require(try device.old.queryTasks(for: Device.date(-1000)..<Device.date(1000), predicate: #Predicate { $0.id == "first" }).first)
            #expect(try await device.migrate(
                TaskDefinition("first", .once(on: LocalDate(first.schedule.startDate), at: "12:00")),
                TaskDefinition("ecg", ecg)
            ) == .done)
        }
    }

    /// Users do most ECGs in the morning, before they are due. The old scheduler deletes the outcomes of these.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func everyECGThatWasDoneEarlyIsStillThere() async throws {
        let participant = try Participant(joinedOn: -13)
        try participant.complete("first", on: -12, hour: 9)
        try participant.complete(on: -7, hour: 9)
        try participant.complete(on: -2, hour: 9)
        #expect(try participant.openECG == 3)
        #expect(try participant.device.old.context.fetch(.init(predicate: #Predicate<Outcome> { _ in true })).count == 1)
        try await participant.migrate()
        #expect(participant.occurrences == ["first -12 done", "ecg -7 done", "ecg -2 done", "ecg 3 open"])

        // Those without an outcome say so, because the old scheduler doesn't know whether the user skipped them.
        let completions = participant.device.new.occurrences(in: participant.device.today.adding(days: -20)...participant.device.today).flatMap(\.completions)
        let origins = completions.map { $0.resource.extensions(named: SchedulerFormat.Extension.migratedFrom).first }
        #expect(origins.map { $0?.extensions(named: SchedulerFormat.Part.restored).isEmpty } == [true, false, false])
        #expect(completions.map(\.completedAt) == [Device.date(-12, hour: 9), Device.date(-7, hour: 9), Device.date(-2, hour: 9)])
        // Two devices with the same data have to write the same, so the id is made from it.
        let milliseconds = Int64(Device.date(-12, hour: 9).timeIntervalSince1970 * 1000)
        #expect(completions[1].id == DerivedID.make(from: [participant.device.new.user ?? "", "ecg", String(milliseconds)]))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 0..<40)
    func nextECGStaysTheSame(seed: UInt64) async throws {
        var generator = Generator(state: seed)
        var day = -Int.random(in: 1...60, using: &generator)
        let participant = try Participant(joinedOn: day)
        var done = 0
        var hour = 0
        while day < 0 {
            // Some are early, some are late, and some are done on the same day as the last one.
            let openECG = try participant.openECG
            let due = done == 0 ? day + 1 : try #require(openECG)
            let nextDay = max(day, due + ([-3, -1, 0, 0, 0, 0, 1, 4].randomElement(using: &generator) ?? 0))
            hour = nextDay == day ? hour + 1 : [7, 10, 13, 18].randomElement(using: &generator) ?? 7
            day = nextDay
            guard day < 0, hour < 24, due > day - 20 else {
                break
            }
            if done > 0, due == day + 5 {
                // The old scheduler stops here, because the next ECG would be on the same day as this one. The new one goes on.
                break
            }
            try participant.complete(done == 0 ? "first" : "ecg", on: day, hour: hour)
            done += 1
            if Int.random(in: 0..<5, using: &generator) == 0, day < -1 {
                try participant.update(on: day + 1)
            }
        }
        let openECG = try participant.openECG
        try await participant.migrate()
        let occurrences = participant.occurrences
        #expect(occurrences.count { $0.hasSuffix("done") } == done, "\(occurrences)")
        #expect(occurrences.filter { $0.hasPrefix("ecg") && $0.hasSuffix("open") } == (openECG.map { ["ecg \($0) open"] } ?? []), "\(occurrences)")
    }

    /// The old scheduler keeps the date of the next ECG when a study changes the number of days, but the new one doesn't know the old number.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func numberOfDaysHasChanged() async throws {
        var participant = try Participant(joinedOn: -17)
        try participant.complete("first", on: -16, hour: 18)
        try participant.complete(on: -11, hour: 18)
        try participant.complete(on: -6, hour: 18)
        participant.days = 7
        try participant.complete(on: -1, hour: 18)
        #expect(try participant.openECG == 6)
        try await participant.migrate()
        // The last one was due yesterday, and would be due tomorrow now. It must not come again.
        #expect(participant.occurrences == ["first -16 done", "ecg -9 done", "ecg -4 done", "ecg 1 done", "ecg 6 open"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextECGIsEarlierThanInTheOldScheduler() async throws {
        var participant = try Participant(joinedOn: -8)
        participant.days = 7
        try participant.complete("first", on: -7, hour: 18)
        participant.days = 5
        #expect(try participant.openECG == 0)
        try await participant.migrate()
        #expect(participant.occurrences == ["first -7 done", "ecg -2 open"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func seriesThatHadEndedGoesOn() async throws {
        let participant = try Participant(joinedOn: -3)
        try participant.complete("first", on: -2, hour: 13)
        // The next one would be on the day that was just done, so the old scheduler shows nothing any more.
        try participant.complete(on: -2, hour: 15)
        #expect(try participant.openECG == nil)
        try await participant.migrate()
        #expect(participant.occurrences == ["first -2 done", "ecg 3 done", "ecg 8 open"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func skippedECGs() async throws {
        let participant = try Participant(joinedOn: -9)
        try participant.complete("first", on: -8, hour: 18, reason: "noWatch")
        try participant.complete(on: -3, hour: 18, reason: "noWatch")
        try await participant.migrate()
        #expect(participant.occurrences == ["first -8 skipped", "ecg -3 skipped", "ecg 2 open"])
        let occurrence = participant.device.new.occurrences(on: participant.device.today.adding(days: -3)).first
        #expect(occurrence?.statusReason == CodeableConcept(text: "noWatch"))
    }

    /// A survey that follows a walking test comes again after every test, also if the last one wasn't done.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpThatDoesNotFollowItself() async throws {
        let device = Device()
        try device.createOldTask("walk", since: -20, .daily(hour: 6, minute: 0, startingAt: Device.date(-20)))
        func survey(after day: Int) throws {
            try device.createOldTask("survey", since: day, .once(at: Device.date(day + 3, hour: 12)))
        }
        try device.completeOldEvents("walk", on: -20)
        try survey(after: -20)
        try device.completeOldEvents("walk", on: -10)
        try survey(after: -10)
        try device.completeOldEvents("survey", on: -7)
        for (day, outcome) in try zip([-20, -10, -7], device.old.context.fetch(.init(predicate: #Predicate<Outcome> { _ in true })).sorted { $0.occurrenceStartDate < $1.occurrenceStartDate }) {
            outcome.setValue(forKey: \.completionDate, to: Device.date(day, hour: 14))
        }
        #expect(try await device.migrate(
            TaskDefinition("walk", .daily(at: "06:00")),
            TaskDefinition("survey", .once(at: "12:00", starting: .after("walk", days: 3)))
        ) == .done)
        #expect(device.newOccurrences.filter { $0.hasPrefix("survey") } == ["survey -17 12:00", "survey -7 12:00 done"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextUserDoesNotGetTheECGsOfTheLastOne() async throws {
        let first = OnDeviceSchedulerBackend(subject: "Patient/a", persistence: .inMemory)
        let participant = try Participant(joinedOn: -13, backend: first)
        try participant.complete("first", on: -12, hour: 9)
        try participant.complete(on: -7, hour: 9)
        try participant.complete(on: -2, hour: 9)
        try await participant.device.new.connect(to: OnDeviceSchedulerBackend(subject: "Patient/b", persistence: .inMemory))
        try await participant.migrate()
        #expect(participant.occurrences.isEmpty)
        try await participant.device.new.connect(to: first)
        try await participant.migrate()
        #expect(participant.occurrences == ["first -12 done", "ecg -7 done", "ecg -2 done", "ecg 3 open"])
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Outcome {
    /// Why the user skipped the task, as an app would store it.
    @Property var reason: String?
}
