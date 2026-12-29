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
import GroveFHIRSchedulerTesting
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
    /// How the walk changes after the user has done it early.
    enum WalkChange: CaseIterable {
        /// It follows a check-in, and the user does another one. So the walk gets another date.
        case otherDate
        /// The user does the next check-in half a minute after the walk.
        case otherDateRightAfterwards
        /// It is due once, and the study changes its text.
        case text
        /// It is due every day, and the study changes its text.
        case textOfDailyWalk
        /// It is due every day, and the study changes its text. In the new scheduler, it follows itself.
        case textOfDailyWalkThatFollowsItselfNow
        /// It is due every day, and the study changes its text half a minute later.
        case textOfDailyWalkRightAfterwards
    }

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

        init(
            joinedOn day: Int,
            firstDueOn dueDay: Int? = nil,
            backend: any FHIRScheduler.Backend = OnDeviceSchedulerBackend(persistence: .inMemory),
            persistence: Scheduler.PersistenceConfiguration = .inMemory
        ) throws {
            device = Device(backend, persistence: persistence) { $0.reason.map { CodeableConcept(text: FHIRPrimitive(FHIRString($0))) } }
            try device.createOldTask("first", since: day, .once(at: Device.date(dueDay ?? day + 1, hour: 12)))
        }

        /// A participant whose app was started again.
        init(device: Device) {
            self.device = device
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

        /// Changes something about a task, as a new revision of the study does. The event stays the same.
        func update(_ id: String = "ecg", on day: Int) throws {
            let task = try #require(try device.old.queryTasks(for: Device.date(-1000)..<Device.date(1000), predicate: #Predicate { $0.id == id }).last)
            _ = try device.old.createOrUpdateTask(
                id: id,
                title: "Title \(day)",
                instructions: "Instructions",
                schedule: task.schedule,
                effectiveFrom: Device.date(day, hour: 3),
                shadowedOutcomesHandling: .delete
            )
        }

        func migrate(_ others: TaskDefinition...) async throws {
            let first = try #require(try device.old.queryTasks(for: Device.date(-1000)..<Device.date(1000), predicate: #Predicate { $0.id == "first" }).first)
            try await migrate(others, firstDueOn: LocalDate(first.schedule.startDate))
        }

        /// - Parameter date: The day of the first ECG, which a study knows from the enrollment.
        func migrate(_ others: [TaskDefinition] = [], firstDueOn date: LocalDate) async throws {
            let ecg = TaskSchedule.once(at: "12:00", starting: .after([.init(task: "first", days: days), .init(task: "ecg", days: days)]))
            let tasks = [TaskDefinition("first", .once(on: date, at: "12:00")), TaskDefinition("ecg", ecg)]
            #expect(try await device.migration.register(tasks + others, as: Device.set, revision: 1) == .done)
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

    /// The user did the first ECG before its day, and then its text changed, which deletes its outcome. Both schedulers show it as open again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func firstECGWhoseTextHasChanged() async throws {
        let participant = try Participant(joinedOn: -4, firstDueOn: 3)
        try participant.complete("first", on: -2, hour: 9)
        try participant.update("first", on: -1)
        #expect(try participant.device.old.context.fetch(.init(predicate: #Predicate<Outcome> { _ in true })).isEmpty)
        try await participant.migrate()
        #expect(participant.occurrences == ["first 3 open"])
        // The series goes on as soon as the user has done it again.
        let occurrence = try #require(participant.device.new.occurrences(on: participant.device.today.adding(days: 3)).first)
        try await participant.device.new.complete(occurrence)
        #expect(participant.occurrences == ["first 3 done", "ecg 5 open"])
    }

    /// Both tasks get a new event whenever one of them is done, but the user has only done one of them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func twoTasksThatFollowEachOther() async throws {
        let device = Device()
        func createNext(after day: Int) throws {
            // `StudyManager` creates them one after another.
            for (index, (id, days)) in [("noon", 5), ("evening", 14)].enumerated() {
                _ = try device.old.createOrUpdateTask(
                    id: id,
                    title: "Title",
                    instructions: "Instructions",
                    schedule: .once(at: Device.date(day + days, hour: 12)),
                    effectiveFrom: Device.date(day, hour: 9).addingTimeInterval(Double(index) / 100),
                    shadowedOutcomesHandling: .delete
                )
            }
        }
        try createNext(after: -13)
        // The one at noon was done on day -8 and on day -3.
        try createNext(after: -8)
        try createNext(after: -3)
        let triggers = { (days: Int) in TaskSchedule.Start.after([.init(task: "noon", days: days), .init(task: "evening", days: days)]) }
        #expect(try await device.migrate(
            TaskDefinition("noon", .once(at: "12:00", starting: triggers(5))),
            TaskDefinition("evening", .once(at: "12:00", starting: triggers(14)))
        ) == .done)
        let done = device.new.occurrences(in: device.today.adding(days: -100)...device.today.adding(days: 100)).filter { $0.state == .done }
        #expect(done.map { "\($0.id.task.value) \($0.date.dayNumber - device.today.dayNumber)" } == ["noon -8", "noon -3"])
    }

    /// The user has started over on another device, while this one still had the old release.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [9, 13])
    func ecgAfterStartingOver(hour: Int) async throws {
        let participant = try Participant(joinedOn: -13)
        try participant.complete("first", on: -12, hour: 13)
        try participant.complete(on: -7, hour: 13)
        try participant.complete(on: -2, hour: hour)
        let today = participant.device.today
        let triggers = TaskSchedule.Start.after([.init(task: "first", days: 5), .init(task: "ecg", days: 5)])
        let status = try await participant.device.migration.register(
            [TaskDefinition("first", .once(on: today.adding(days: -4), at: "12:00")), TaskDefinition("ecg", .once(at: "12:00", starting: triggers))],
            as: Device.set,
            revision: 1,
            run: 1,
            renamed: [:],
            of: MovingEnrollment(idPrefix: "", number: 2, start: today.adding(days: -5)),
            afterEnding: [],
            preparation: nil
        )
        #expect(status == .done)
        // Only the ECG of day -2 belongs to the new enrollment. It doesn't matter whether the old scheduler has deleted its outcome.
        #expect(participant.occurrences.filter { $0.hasPrefix("ecg") } == ["ecg -2 done", "ecg 3 open"])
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
    func firstECGThatWasSkippedEarly() async throws {
        let participant = try Participant(joinedOn: -9, firstDueOn: -4)
        try participant.complete("first", on: -8, hour: 18, reason: "noWatch")
        try participant.complete(on: -3, hour: 18)
        try await participant.migrate()
        // The next one counts from the day of the first one now. The user has done it early then, so it isn't missed.
        #expect(participant.occurrences == ["first -4 skipped", "ecg 1 done", "ecg 2 open"])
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

    /// The study has changed the ECG twice. The user hasn't done the one that was due before that.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatRepeatedInBetween() async throws {
        let participant = try Participant(joinedOn: -7)
        try participant.device.createOldTask("ecg", since: -6, .once(at: Device.date(2, hour: 12)))
        try participant.device.createOldTask("ecg", since: -5, .daily(hour: 12, minute: 0, startingAt: Device.date(-5)))
        try participant.device.createOldTask("ecg", since: -3, .once(at: Device.date(1, hour: 12)))
        try await participant.migrate()
        #expect(participant.occurrences == ["first -6 open"])
    }

    /// The old scheduler deletes an outcome that has moved already, because the text of its task has changed.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func outcomeThatIsDeletedAfterItHasMoved(isUndone: Bool) async throws {
        let participant = try Participant(joinedOn: -4, firstDueOn: 3)
        try participant.complete("first", on: -2, hour: 9, reason: "noWatch")
        try await participant.migrate()
        #expect(participant.occurrences == ["first 3 skipped", "ecg 8 open"])
        if isUndone {
            let occurrence = try #require(participant.device.new.occurrences(on: participant.device.today.adding(days: 3)).first)
            try await participant.device.new.undoSkipping(occurrence)
        }
        try participant.update("first", on: -1)
        #expect(try participant.device.old.context.fetch(.init(predicate: #Predicate<Outcome> { _ in true })).isEmpty)
        try await participant.migrate()
        #expect(participant.occurrences == (isUndone ? ["first 3 open"] : ["first 3 skipped", "ecg 8 open"]))
    }

    /// The user skipped the ECG on the day of the last one, so the old scheduler created no other one, and the outcome stayed until after the migration.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func eventWhoseOutcomeWasImportedIsNotRestored(isUndone: Bool) async throws {
        let participant = try Participant(joinedOn: -3)
        try participant.complete("first", on: -2, hour: 13)
        try participant.complete(on: -2, hour: 15, reason: "noWatch")
        try await participant.migrate()
        #expect(participant.occurrences == ["first -2 done", "ecg 3 skipped", "ecg 8 open"])
        if isUndone {
            let occurrence = try #require(participant.device.new.occurrences(on: participant.device.today.adding(days: 3)).first)
            try await participant.device.new.undoSkipping(occurrence)
        }
        // Something else that the ECG follows creates another one, which deletes the outcome.
        try participant.device.createOldTask("ecg", since: -1, .once(at: Device.date(4, hour: 12)))
        #expect(try participant.device.old.context.fetch(.init(predicate: #Predicate<Outcome> { _ in true })).count == 1)
        try await participant.migrate()
        #expect(participant.occurrences == (isUndone ? ["first -2 done", "ecg 3 open"] : ["first -2 done", "ecg 3 skipped", "ecg 8 open"]))

        // An app that has gone back to the old scheduler for a while.
        try participant.device.old.showMovedTasksAgain()
        try participant.complete(on: 4, hour: 9)
        try await participant.migrate()
        let next = isUndone ? ["ecg 3 open", "ecg 4 done", "ecg 9 open"] : ["ecg 3 skipped", "ecg 8 done", "ecg 9 open"]
        #expect(participant.occurrences == ["first -2 done"] + next)
    }

    /// The ECG was a daily task before the study changed it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatRepeatedBefore() async throws {
        let participant = try Participant(joinedOn: -13)
        try participant.device.createOldTask("ecg", since: -20, .daily(hour: 12, minute: 0, startingAt: Device.date(-20)))
        try participant.complete("first", on: -12, hour: 9)
        try participant.complete(on: -7, hour: 9)
        try participant.complete(on: -2, hour: 9)
        try await participant.migrate()
        #expect(participant.occurrences == ["first -12 done", "ecg -7 done", "ecg -2 done", "ecg 3 open"])
    }

    /// The ECG moves in a later release than the walk. The walk is deleted by then, so nothing tells that it was the walk that led to another ECG.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(1, false), (2, false), (2, true)])
    func followUpThatMovesLaterThanItsTrigger(startsBefore: Int, isRecordDamaged: Bool) async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let walk = TaskDefinition("walk", .daily(at: "06:00"))
        let ecg = TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: "walk", days: 5), .init(task: "ecg", days: 5)])))
        for start in 0..<(startsBefore + 3) {
            if isRecordDamaged, start == startsBefore {
                try Data("{".utf8).write(to: directory.appending(component: "moved-tasks.json"))
            }
            let device = Device(backend, persistence: .onDisk(directory: directory))
            if start == 0 {
                try device.createOldTask("walk", since: -14, .daily(hour: 6, minute: 0, startingAt: Device.date(-14)))
                for day in [-13, -10] {
                    try device.completeOldEvents("walk", on: day)
                    let outcome = try #require(try device.old.queryAllOutcomes().first { LocalDate($0.occurrenceStartDate) == device.today.adding(days: Int64(day)) })
                    outcome.setValue(forKey: \.completionDate, to: Device.date(day, hour: 6))
                    try device.old.createOrUpdateTask(
                        id: "ecg",
                        title: "Title",
                        instructions: "Instructions",
                        schedule: .once(at: Device.date(day + 5, hour: 12)),
                        effectiveFrom: Device.date(day, hour: 6)
                    )
                }
                try device.old.context.save()
            }
            if start < startsBefore {
                try await device.migrate(walk)
            } else {
                try await device.migrate(walk, ecg, revision: 2)
                #expect(device.newOccurrences.filter { $0.hasSuffix("done") } == ["walk -13 06:00 done", "walk -10 06:00 done"])
            }
        }
    }

    /// The user does a walk at 9:00 that is due at noon, which leads to another ECG. At 10:00, the walk changes, and the old scheduler deletes its outcome.
    ///
    /// Nothing tells any more that it was the walk that led to another ECG, and not an ECG that was done early.
    ///
    /// - Parameters:
    ///   - change: How the walk changes.
    ///   - movesLater: Whether the ECG only moves after the walk has moved and was deleted.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: WalkChange.allCases, [false, true])
    func walkWhoseOutcomeWasDeletedByAChange(change: WalkChange, movesLater: Bool) async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let isDaily = [.textOfDailyWalk, .textOfDailyWalkThatFollowsItselfNow, .textOfDailyWalkRightAfterwards].contains(change)
        let hasOtherDate = change == .otherDate || change == .otherDateRightAfterwards
        let isRightAfterwards = change == .otherDateRightAfterwards || change == .textOfDailyWalkRightAfterwards
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            try device.createWalks(isDaily: isDaily)
            let schedule: GroveScheduler::Schedule = isDaily
                ? .daily(hour: 12, minute: 0, startingAt: Device.date(-8))
                : .once(at: Device.date(hasOtherDate ? -5 : -6, hour: 12))
            let date = isRightAfterwards ? Device.date(-6, hour: 9).addingTimeInterval(30) : Device.date(-6, hour: 10)
            try device.update("walk", title: hasOtherDate ? "Title" : "Walk", schedule, at: date)
            #expect(try device.old.queryAllOutcomes().count == 1)
        }
        let walkSchedule: TaskSchedule = switch change {
        case .otherDate, .otherDateRightAfterwards: .once(at: "12:00", starting: .after("check-in", days: 1))
        case .text: .once(on: LocalDate(.now).adding(days: -6), at: "12:00")
        case .textOfDailyWalk, .textOfDailyWalkRightAfterwards: .daily(at: "12:00")
        case .textOfDailyWalkThatFollowsItselfNow: .once(at: "12:00", starting: .after(["check-in", "walk"].map { .init(task: $0, days: 3) }))
        }
        let tasks = [TaskDefinition("check-in", .daily(at: "10:00")), TaskDefinition("walk", walkSchedule)]
        if movesLater {
            for _ in 0..<2 {
                let device = Device(backend, persistence: .onDisk(directory: directory))
                try await device.migration.register(tasks, as: Device.set, revision: 1)
            }
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        let ecg = TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: "walk", days: 5), .init(task: "ecg", days: 5)])))
        try await device.migration.register(tasks + [ecg], as: Device.set, revision: 2)
        #expect(device.newOccurrences.contains { $0.hasPrefix("ecg") })
        #expect(!device.newOccurrences.contains { $0.hasPrefix("ecg") && $0.hasSuffix("done") })
    }

    /// The user has done an ECG early, and the walk changes on another day. So it can only have been the ECG.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func ecgIsRestoredIfTheWalkChangesOnAnotherDay() async throws {
        let device = Device()
        try device.createWalks(isDaily: true, isSecondDone: false)
        try device.update("walk", title: "Walk", .daily(hour: 12, minute: 0, startingAt: Device.date(-8)), at: Device.date(-5, hour: 10))
        let ecg = TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: "walk", days: 5), .init(task: "ecg", days: 5)])))
        try await device.migrate(TaskDefinition("walk", .daily(at: "12:00")), ecg)
        #expect(device.newOccurrences.filter { $0.hasPrefix("ecg") } == ["ecg -3 12:00 done", "ecg -1 12:00"])
    }

    /// The user has done an ECG early, and the walk changes an hour later. But the walk was not still to come on that day, so it can only have been the ECG.
    ///
    /// - Parameter isWholeDay: Whether the walk takes the whole day, or is due after midnight where it was created.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func ecgIsRestoredIfTheWalkIsOver(isWholeDay: Bool) async throws {
        let device = Device()
        // The next day begins there at noon.
        let offset = TimeZone.current.secondsFromGMT(for: Device.date(-6))
        let timeZone = try #require(TimeZone(secondsFromGMT: offset + (offset > 0 ? -12 : 12) * 3600))
        var calendar = Calendar.current
        if !isWholeDay {
            calendar.timeZone = timeZone
        }
        let schedule = GroveScheduler::Schedule(
            startingAt: Device.date(-9),
            duration: isWholeDay ? .allDay : .hours(1),
            recurrence: .daily(calendar: calendar, hours: [isWholeDay ? 12 : 1], minutes: [0])
        )
        try device.createWalks(isDaily: true, isSecondDone: false, schedule: schedule)
        try device.update("walk", title: "Walk", schedule, at: Device.date(-6, hour: 10))
        let ecg = TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: "walk", days: 5), .init(task: "ecg", days: 5)])))
        try await device.migrate(TaskDefinition("walk", .daily()), ecg)
        #expect(device.newOccurrences.filter { $0.hasPrefix("ecg") && $0.hasSuffix("done") }.count == 1)
    }

    /// The ECG and a survey follow each other, but the survey doesn't follow itself. So if both get a new event, the user has done the ECG.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func ecgIsRestoredIfTheOtherTaskFollowsIt() async throws {
        let device = Device()
        try device.createWalks(isDaily: true, isSecondDone: false)
        for (index, day) in [-8, -6].enumerated() {
            let date = Device.date(day, hour: index == 0 ? 13 : 9).addingTimeInterval(0.01)
            try device.update("survey", .once(at: Device.date(day + 6, hour: 12)), at: date)
        }
        try await device.migrate(
            TaskDefinition("walk", .daily(at: "12:00")),
            TaskDefinition("ecg", .once(at: "12:00", starting: .after(["walk", "survey", "ecg"].map { .init(task: $0, days: 5) }))),
            TaskDefinition("survey", .once(at: "12:00", starting: .after("ecg", days: 6)))
        )
        #expect(device.newOccurrences.filter { $0.hasPrefix("ecg") } == ["ecg -3 12:00 done", "ecg -1 12:00"])
    }

    /// The tasks have moved, and then the study changes something about them. The old versions of the ECG don't fit the new rules, so nothing is made up from them.
    ///
    /// - Parameters:
    ///   - ecgID: The old id of the ECG since then. It changes with the component.
    ///   - walkID: The old id of the walk since then.
    ///   - trigger: What the ECG follows since then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [("b.ecg", "a.walk", "test"), ("a.ecg", "b.walk", "walk"), ("a.ecg", "a.walk", "test"), ("b.ecg", "b.walk", "test")])
    func followUpThatHasChangedSince(ecgID: String, walkID: String, trigger: String) async throws {
        let device = Device()
        try device.createOldTask("a.walk", since: -14, .daily(hour: 6, minute: 0, startingAt: Device.date(-14)))
        for day in [-13, -10] {
            try device.completeOldEvents("a.walk", on: day)
            let outcome = try #require(try device.old.queryAllOutcomes().first { LocalDate($0.occurrenceStartDate) == LocalDate(Device.date(day)) })
            outcome.setValue(forKey: \.completionDate, to: Device.date(day, hour: 6))
            try device.old.createOrUpdateTask(
                id: "a.ecg",
                title: "Title",
                instructions: "Instructions",
                schedule: .once(at: Device.date(day + 5, hour: 12)),
                effectiveFrom: Device.date(day, hour: 6)
            )
        }
        let walk = TaskDefinition("walk", .daily(at: "06:00"))
        for (revision, trigger, renamed) in [(1, "walk", ["a.walk": "walk", "a.ecg": "ecg"]), (2, trigger, [walkID: "walk", ecgID: "ecg"])] {
            let ecg = TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: trigger, days: 5), .init(task: "ecg", days: 5)])))
            let test = TaskDefinition("test", .daily(at: "07:00"))
            try await device.migrate(walk, ecg, test, renamed: renamed, revision: revision)
            #expect(device.newOccurrences.filter { $0.hasSuffix("done") } == ["walk -13 06:00 done", "walk -10 06:00 done"])
        }
    }

    /// The next ECG is still on the screen when it moves, and the user does it before its time. The old scheduler deletes the outcome before it is imported.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func ecgThatIsDoneEarlyOnAnOpenScreen() async throws {
        let participant = try Participant(joinedOn: -5)
        try participant.complete("first", on: -4, hour: 9)
        let old = participant.device.old
        let event = try #require(try old.queryEvents(for: Device.date(1)..<Device.date(2)).first { $0.task.id == "ecg" })
        try await participant.migrate()
        #expect(participant.occurrences == ["first -4 done", "ecg 1 open"])
        try event.complete(ignoreCompletionPolicy: true)
        try old.createOrUpdateTask(
            id: "ecg",
            title: "Title",
            instructions: "Instructions",
            schedule: .once(at: Device.date(5, hour: 12)),
            shadowedOutcomesHandling: .delete
        )
        #expect(try old.queryAllOutcomes().count == 1)
        for _ in 0..<1000 where participant.occurrences.count < 3 {
            try await Swift::Task.sleep(for: .milliseconds(5))
        }
        #expect(participant.occurrences == ["first -4 done", "ecg 1 done", "ecg 5 open"])
    }

    /// A survey is skipped on an open screen, and that is imported. Then the old scheduler deletes the outcome, and the survey must not count as done.
    ///
    /// - Parameter oldID: The old id of the survey. If it is empty, FHIR can't express it, so the import can't recognize the version.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: ["survey", ""])
    func skippedSurveyIsNotRestoredAfterItWasImported(oldID: String) async throws {
        let device = Device { $0.reason.map { CodeableConcept(text: FHIRPrimitive(FHIRString($0))) } }
        try device.old.createOrUpdateTask(
            id: oldID,
            title: "Title",
            instructions: "Instructions",
            schedule: .once(at: Device.date(0, hour: 12)),
            effectiveFrom: .distantPast
        )
        let event = try #require(try device.old.queryEvents(for: Device.date(0)..<Device.date(1)).first)
        let survey = TaskDefinition("survey", .once(on: device.today, at: "12:00"))
        try await device.migrate(survey, renamed: [oldID: "survey"])
        try event.complete(ignoreCompletionPolicy: true) { $0.reason = "noTime" }
        for _ in 0..<1000 where device.new.occurrences(on: device.today).first?.state != .skipped {
            try await Swift::Task.sleep(for: .milliseconds(5))
        }
        let context = try device.old.context
        try device.old.queryAllOutcomes().forEach(context.delete)
        try context.save()
        try await device.migrate(survey, renamed: [oldID: "survey"])
        #expect(device.new.occurrences(on: device.today).map(\.state) == [.skipped])
    }

    /// A survey is done on an open screen, and the study moves it before the app has imported that. The completion keeps its time.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionKeepsItsTimeIfTheStudyMovesTheTask() async throws {
        let device = Device()
        try device.createOldTask("survey", since: -3, .once(at: Device.date(2, hour: 12)))
        let event = try #require(try device.old.queryEvents(for: Device.date(2)..<Device.date(3)).first)
        let survey = TaskDefinition("survey", .once(on: device.today.adding(days: 2), at: "12:00"))
        try await device.migrate(survey)
        let doneAt = Date.now
        try event.complete(ignoreCompletionPolicy: true)
        try device.old.createOrUpdateTask(
            id: "survey",
            title: "Title",
            instructions: "Instructions",
            schedule: .once(at: Device.date(3, hour: 12)),
            effectiveFrom: .now.addingTimeInterval(3600),
            shadowedOutcomesHandling: .delete
        )
        #expect(try device.old.queryAllOutcomes().isEmpty)
        try await device.migrate(survey)
        let completion = try #require(device.new.occurrences(on: device.today.adding(days: 2)).first?.completions.first)
        #expect(abs(completion.completedAt.timeIntervalSince(doneAt)) < 60)
    }

    /// The walk was deleted, and the app still registers it in both schedulers. Only what was deleted counts, and not when the last deletion was.
    ///
    /// - Parameter hasMoveDate: Whether the old scheduler had the walk when it moved. Otherwise, it was only hidden.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func deletingAnEmptyTaskChangesNothing(hasMoveDate: Bool) async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let walk = TaskDefinition("walk", .daily(at: "06:00"))
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            try device.old.updateMovedTasks { movedTasks in
                let date = Device.date(-20)
                movedTasks.insert("walk", MovedTasks.Move(newID: "walk", set: Device.set, date: hasMoveDate ? date : nil, hiddenSince: date))
                movedTasks.delete("walk", lastDoneAt: Device.date(-15))
            }
            // The user has done the first ECG early.
            for (day, dueDay) in [(-15, -10), (-11, -6)] {
                try device.old.createOrUpdateTask(
                    id: "ecg",
                    title: "Title",
                    instructions: "Instructions",
                    schedule: .once(at: Device.date(dueDay, hour: 12)),
                    effectiveFrom: Device.date(day, hour: 6)
                )
            }
            try device.old.context.save()
        }
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            let schedule = GroveScheduler::Schedule.daily(hour: 6, minute: 0, startingAt: Device.date(0))
            try device.createOldTask("walk", since: 0, schedule)
            // The user doesn't see it, so nobody can have done it before this change.
            try device.update("walk", title: "Walk", schedule, at: Device.date(0, hour: 5))
            try await device.migrate(walk)
            #expect(try device.old.queryAllTasks().allSatisfy { $0.id == "ecg" })
            #expect(device.old.movedTasks.lastDeletedOutcomes == ["walk": Device.date(-15)])
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        let ecg = TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: "walk", days: 5), .init(task: "ecg", days: 5)])))
        try await device.migrate(walk, ecg, revision: 2)
        #expect(device.newOccurrences.first { $0.hasPrefix("ecg") } == "ecg -10 12:00 done")
    }

    /// The device was locked when the app was launched, so the old scheduler shows a moved ECG until its record can be read.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func ecgThatIsDoneWhileTheRecordCannotBeRead() async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        do {
            let participant = try Participant(joinedOn: -5, backend: backend, persistence: .onDisk(directory: directory))
            try participant.complete("first", on: -4, hour: 9)
            try await participant.migrate()
            try participant.device.old.context.save()
        }
        let file = directory.appending(component: "moved-tasks.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        let device = Device(backend, persistence: .onDisk(directory: directory))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        let event = try #require(try device.old.queryEvents(for: Device.date(1)..<Device.date(2)).first { $0.task.id == "ecg" })
        let firstVersion = event.task.effectiveFrom
        try event.complete(ignoreCompletionPolicy: true)
        #expect(device.old.movedTasks.moves["ecg"]?.restoredEvents.keys.contains(firstVersion) == true)
        #expect(try device.old.queryEvents(for: Device.date(1)..<Device.date(2)).isEmpty)
    }

    /// A release has gone back to the old scheduler after the first ECG was deleted there. What the user has done since then moves like everything else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func ecgsAfterGoingBackToTheOldScheduler() async throws {
        let participant = try Participant(joinedOn: -14)
        let old = participant.device.old
        try old.updateMovedTasks { movedTasks in
            movedTasks.insert("first", MovedTasks.Move(newID: "first", set: Device.set, date: Device.date(-30)))
            movedTasks.delete("first", lastDoneAt: Device.date(-20))
        }
        try old.showMovedTasksAgain()
        try participant.complete("first", on: -13, hour: 18)
        try participant.complete(on: -8, hour: 9)
        try participant.complete(on: -3, hour: 9)
        try await participant.migrate()
        #expect(participant.occurrences == ["first -13 done", "ecg -8 done", "ecg -3 done", "ecg 2 open"])
    }

    /// The server refuses the ECG that the old scheduler has deleted. Only the old versions still tell that the user has done it, so they have to stay.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func restoredCompletionThatTheServerRefuses() async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let server = SimulatedServer()
        await server.refuse { if case .complete = $0 { true } else { false } }
        let backend = await SimulatedServerBackend(server: server, isOnline: true)
        for start in 0..<5 {
            let participant: Participant
            if start == 0 {
                participant = try Participant(joinedOn: -9, backend: backend, persistence: .onDisk(directory: directory))
                try participant.complete("first", on: -8, hour: 9)
                try participant.complete(on: -3, hour: 9)
                try participant.device.old.context.save()
            } else {
                participant = Participant(device: Device(backend, persistence: .onDisk(directory: directory)))
            }
            if start == 3 {
                await server.refuse(nil)
            }
            try await participant.migrate(firstDueOn: participant.device.today.adding(days: -8))
            for _ in 0..<3 {
                await backend.send()
                await participant.device.new.refresh()
            }
            #expect(try participant.device.old.queryAllTasks().isEmpty == (start == 4), "start \(start)")
            if start >= 3 {
                #expect(participant.occurrences == ["first -8 done", "ecg -3 done", "ecg 2 open"])
            }
            participant.device.new.disconnect()
        }
    }

    /// The old scheduler deletes the outcomes first and then the tasks, and the app can be closed in between. The versions that are left look as if the old
    /// scheduler had deleted the outcomes because the user did an ECG early.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletionThatWasInterrupted() async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let participant = try Participant(joinedOn: -14, backend: backend, persistence: .onDisk(directory: directory))
        try participant.complete("first", on: -13, hour: 18, reason: "noWatch")
        try participant.complete(on: -8, hour: 18, reason: "noWatch")
        try participant.complete(on: -3, hour: 9)
        try await participant.migrate()
        let occurrences = ["first -13 skipped", "ecg -8 skipped", "ecg -3 done", "ecg 2 open"]
        #expect(participant.occurrences == occurrences)
        let old = participant.device.old
        try old.updateMovedTasks { movedTasks in
            movedTasks.delete("first", lastDoneAt: .now)
            movedTasks.delete("ecg", lastDoneAt: .now)
        }
        let context = try old.context
        try old.queryAllOutcomes().forEach(context.delete)
        try context.save()

        let restarted = Participant(device: Device(backend, persistence: .onDisk(directory: directory)))
        #expect(try !restarted.device.old.queryAllTasks().isEmpty)
        try await restarted.migrate(firstDueOn: restarted.device.today.adding(days: -13))
        #expect(restarted.occurrences == occurrences)
        #expect(try restarted.device.old.queryAllTasks().isEmpty)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Outcome {
    /// Why the user skipped the task, as an app would store it.
    @Property var reason: String?
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Device {
    /// Creates a new version of an old task at any point in time, as `StudyManager` does.
    fileprivate func update(_ id: String, title: String.LocalizationValue = "Title", _ schedule: GroveScheduler::Schedule, at date: Date) throws {
        try old.createOrUpdateTask(
            id: id,
            title: title,
            instructions: "Instructions",
            schedule: schedule,
            effectiveFrom: date,
            shadowedOutcomesHandling: .delete
        )
    }

    /// A user does a walk 8 days ago after it was due, and something 6 days ago at 9:00 that was still to come. Both lead to an ECG 5 days later.
    ///
    /// - Parameters:
    ///   - isDaily: Whether the walk is due every day, or once.
    ///   - schedule: Another schedule of the walk.
    ///   - isSecondDone: Whether the second one was the walk. Otherwise, it was the ECG, and the old scheduler has deleted its outcome.
    fileprivate func createWalks(isDaily: Bool, isSecondDone: Bool = true, schedule: GroveScheduler::Schedule? = nil) throws {
        let dailyAtNoon = GroveScheduler::Schedule.daily(hour: 12, minute: 0, startingAt: Self.date(-8))
        try createOldTask("walk", since: -8, schedule ?? (isDaily ? dailyAtNoon : .once(at: Self.date(-8, hour: 12))))
        for (day, hour) in [(-8, 13), (-6, 9)] {
            if day == -8 || isSecondDone {
                try completeOldEvents("walk", on: day)
                let outcome = try #require(try old.queryAllOutcomes().first { LocalDate($0.occurrenceStartDate) == LocalDate(Self.date(day)) })
                outcome.setValue(forKey: \.completionDate, to: Self.date(day, hour: hour))
            }
            try update("ecg", .once(at: Self.date(day + 5, hour: 12)), at: Self.date(day, hour: hour))
            if day == -8, !isDaily {
                try update("walk", .once(at: Self.date(-6, hour: 12)), at: Self.date(-7, hour: 10))
            }
        }
        try old.context.save()
    }
}
