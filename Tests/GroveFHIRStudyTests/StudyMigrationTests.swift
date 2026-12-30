//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import Grove
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
@testable import GroveFHIRStudy
import GroveHealthKit
@_spi(APISupport) @_spi(TestingSupport) import GroveScheduler
import GroveSchedulerMigration
@testable import GroveStudy
import GroveStudyDefinition
import GroveTesting
import SwiftData
import Testing


private actor TestStandard: Standard, HealthKitConstraint {
    func handleNewSamples<Sample>(
        _ addedSamples: some Collection<Sample>,
        ofType sampleType: SampleType<Sample>
    ) async -> HealthKitAnchorCommitAction? {
        nil
    }

    func handleDeletedObjects<Sample>(
        _ deletedObjects: some Collection<HKDeletedObject>,
        ofType sampleType: SampleType<Sample>,
        deletedAfter: Date?
    ) async -> HealthKitAnchorCommitAction? {
        nil
    }
}


/// Keeps everything in memory, but can't store any completions until it is repaired.
@available(iOS 18, macOS 15, watchOS 11, *)
private actor BackendWithoutCompletions: FHIRScheduler.Backend {
    struct Failure: Error {}

    private let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
    private var isBroken = true

    nonisolated var subject: String {
        backend.subject
    }

    nonisolated var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        backend.updates
    }

    func repair() {
        isBroken = false
    }

    func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
        guard !isBroken || changes.allSatisfy({ $0.reference.hasPrefix("ServiceRequest/") }) else {
            throw Failure()
        }
        return try await backend.save(changes)
    }

    func catchUp() async throws -> FHIRScheduler.Snapshot {
        try await backend.catchUp()
    }
}


/// Users who have taken part in a study with `StudyManager`. It always uses the current time, so all dates are relative to today.
@Suite(.serialized, .timeLimit(.minutes(5)))
@MainActor
struct StudyMigrationTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    final class Device {
        let old: Scheduler
        let manager: StudyManager
        let new: FHIRScheduler
        let migration = SchedulerMigration()
        let today = LocalDate(.now)

        /// The tasks in the old scheduler until in 3 weeks, such as `110 -4 done` with the number of the schedule.
        var oldEvents: [String] {
            get throws {
                try old.queryEvents(for: Self.date(-100)..<Self.date(22)).map { event in
                    let schedule = event.task.id.split(separator: ".").last.flatMap { UUID(uuidString: String($0)) }
                    return describe(schedule, LocalDate(event.occurrence.start), isDone: event.isCompleted)
                }
            }
        }

        /// - Parameter directory: Where the old data is stored. Another device with the same directory is the app after it was started again.
        init(_ backend: any FHIRScheduler.Backend = OnDeviceSchedulerBackend(persistence: .inMemory), directory: URL? = nil) {
            old = Scheduler(persistence: directory.map { .onDisk(directory: $0) } ?? .inMemory)
            let store = directory.map { ModelConfiguration(url: $0.appending(component: "GroveStudy.sqlite")) }
            manager = store.map { StudyManager(modelConfiguration: $0) } ?? StudyManager(persistence: .inMemory)
            new = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: backend)
            withDependencyResolution(standard: TestStandard()) {
                old
                manager
                new
                migration
            }
        }

        static func date(_ days: Int) -> Date {
            let calendar = Calendar.current
            return calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: .now)) ?? .now
        }

        func newOccurrences(enrollment: Int = 1) -> [String] {
            new.occurrences(in: today.adding(days: -100)...today.adding(days: 21)).compactMap { occurrence in
                let id = StudyTaskOrigin(occurrence)
                return id?.enrollment == enrollment ? describe(id?.schedule, occurrence.date, isDone: occurrence.state == .done) : nil
            }
        }

        private func describe(_ schedule: UUID?, _ date: LocalDate, isDone: Bool) -> String {
            let number = (100...199).first { TestStudy.uuid($0) == schedule } ?? 0
            let days = (-200...200).first { today.adding(days: $0) == date } ?? 999
            return "\(number) \(days)" + (isDone ? " done" : "")
        }

        func completeOldEvents(_ schedule: Int) throws {
            for event in try old.queryEvents(for: Self.date(-100)..<Date.now) where event.task.id.hasSuffix(TestStudy.uuid(schedule).uuidString) {
                try event.complete()
            }
        }
    }

    /// A task every 2 weeks, one that is due once, and an ECG that leads to another one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    func study(_ change: (inout TestStudy) -> Void = { _ in }) throws -> StudyBundle {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Every 2 weeks", nil)])
        try study.addArticle(2, ["en-US": ("Once", nil)])
        try study.addArticle(3, ["en-US": ("ECG", nil)])
        study.addSchedule(110, of: 1, .repeated(.weekly(interval: 2, weekday: nil, hour: 0)))
        study.addSchedule(120, of: 2, .once(.event(.activation, time: .midnight)))
        study.addSchedule(130, of: 3, .once(.event(.activation, time: .midnight)))
        study.addSchedule(131, of: 3, .once(.event(.completedTask(componentId: TestStudy.uuid(3)), offsetInDays: 5, time: .midnight)))
        change(&study)
        return try study.bundle()
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func everythingMoves(isECGDone: Bool) async throws {
        let device = Device()
        let study = try study()
        // The user joined 18 days ago, and has installed the app again today.
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        #expect(try device.oldEvents == ["110 -18", "110 -4", "120 0", "130 0", "110 10"].sorted { $0.numbers.day < $1.numbers.day })
        try device.completeOldEvents(110)
        try device.completeOldEvents(120)
        if isECGDone {
            try device.completeOldEvents(130)
            // `StudyManager` starts to listen a moment after it was created, and creates the next one a moment after the completion.
            for _ in 0..<1000 where try !device.oldEvents.contains("131 5") {
                try await _Concurrency.Task.sleep(for: .milliseconds(5))
            }
        }

        let participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
        #expect(try await device.migration.register(study, for: participation) == .done)
        // What was done stays done, also if its day is another one now.
        let ecg = isECGDone ? ["130 -18 done", "131 5"] : ["130 -18"]
        #expect(device.newOccurrences() == (["110 -18 done", "120 -18 done", "110 -4 done", "110 10"] + ecg).sorted { $0.numbers < $1.numbers })
        #expect(device.new.issues.isEmpty)
        #expect(try device.oldEvents.isEmpty)
        #expect(try device.migration.unimportedOutcomes().isEmpty)

        // From now on, the new scheduler creates the next one.
        if !isECGDone {
            let occurrence = try #require(device.new.occurrences(on: device.today.adding(days: -18)).last)
            try await device.new.complete(occurrence)
            #expect(device.newOccurrences().filter { $0.hasPrefix("13") } == ["130 -18 done", "131 5"])
        }
    }

    /// The study gets a task together with the new scheduler. The user has never seen it, so they haven't missed it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func taskThatIsNewInTheStudy(hasOldData: Bool) async throws {
        let device = Device()
        if hasOldData {
            try await device.manager.enroll(in: study(), enrollmentDate: Device.date(-18))
        }
        let newStudy = try study { $0.addSchedule(140, of: 1, .repeated(.weekly(weekday: nil, hour: 0))) }
        #expect(try await device.migration.register(newStudy, for: StudyParticipation(joinedOn: device.today.adding(days: -18))) == .done)
        // Without old data, nobody knows that the task is new. It counts from the enrollment then, like all others.
        let expected = hasOldData ? ["140 3", "140 10", "140 17"] : ["140 -18", "140 -11", "140 -4", "140 3", "140 10", "140 17"]
        #expect(device.newOccurrences().filter { $0.hasPrefix("140") } == expected)
        #expect(device.newOccurrences().filter { $0.hasPrefix("110") } == ["110 -18", "110 -4", "110 10"])
    }

    /// The study has other tasks now, so nothing in the old scheduler has the id of one of them. But it shows that the user has taken part before.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func studyThatHasReplacedAllItsTasks() async throws {
        let device = Device()
        try await device.manager.enroll(in: study(), enrollmentDate: Device.date(-18))
        var newStudy = TestStudy()
        newStudy.revision = 2
        try newStudy.addArticle(1, ["en-US": ("New", nil)])
        newStudy.addSchedule(150, of: 1, .repeated(.weekly(weekday: nil, hour: 0)))
        #expect(try await device.migration.register(newStudy.bundle(), for: StudyParticipation(joinedOn: device.today.adding(days: -18))) == .done)
        #expect(device.newOccurrences() == ["150 3", "150 10", "150 17"])
    }

    /// The tasks have moved, and the study gets another one. `StudyManager` can learn this first, and registers the task in the old scheduler.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func taskThatTheStudyGetsLater(isManagerFirst: Bool) async throws {
        let device = Device()
        let participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
        try await device.manager.enroll(in: study(), enrollmentDate: Device.date(-18))
        #expect(try await device.migration.register(study(), for: participation) == .done)
        let newStudy = try study { study in
            study.revision = 2
            study.addSchedule(140, of: 1, .repeated(.weekly(weekday: nil, hour: 0)))
        }
        if isManagerFirst {
            try await device.manager.informAboutStudies([newStudy])
            #expect(try device.oldEvents.contains("140 -18"))
        }
        #expect(try await device.migration.register(newStudy, for: participation) == .done)
        #expect(device.newOccurrences().filter { $0.hasPrefix("140") } == ["140 3", "140 10", "140 17"])
        #expect(try device.oldEvents.isEmpty)
    }

    /// The user has left and joined again before this device is updated. Nothing in between was missed.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resumingBeforeTheFirstMigration() async throws {
        let device = Device()
        let study = try study()
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-60))
        try device.completeOldEvents(120)
        var participation = StudyParticipation(joinedOn: device.today.adding(days: -60))
        participation.leave(on: device.today.adding(days: -30))
        participation.rejoin(on: device.today.adding(days: -5), .resume)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(device.newOccurrences() == ["120 -60 done", "130 -60", "110 -4", "110 10"])
    }

    /// The tasks end, but nothing is imported. The app can find that out before it deletes the old data.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func userWhoHasLeft() async throws {
        let device = Device()
        let study = try study()
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        try device.completeOldEvents(110)
        var participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
        participation.leave(on: device.today)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(device.newOccurrences().isEmpty)
        #expect(try device.migration.unimportedOutcomes().count == 2)
        // They are still there if the user comes back.
        participation.rejoin(on: device.today, .resume)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(device.newOccurrences().filter { $0.hasSuffix("done") } == ["110 -18 done", "110 -4 done"])
    }

    /// The registration never happens, so nothing is imported either, although another device has registered the study.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func userLeavesBeforeTheMigrationReachesTheServer() async throws {
        let server = TestServer()
        let study = try study()
        let backend = await ManualServerBackend(server: server)
        await backend.setSendsBeforeCatchingUp(true)
        let device = Device(backend)
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        try device.completeOldEvents(110)
        var participation = StudyParticipation(joinedOn: device.today.adding(days: -18))

        let otherBackend = await ManualServerBackend(server: server)
        let otherScheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: otherBackend)
        try await otherScheduler.connect(to: otherBackend)
        try await otherScheduler.register(study, for: participation)
        await otherBackend.send()

        await backend.setOnline(false)
        #expect(try await device.migration.register(study, for: participation) == .waiting)
        participation.leave(on: device.today)
        #expect(try await device.migration.register(study, for: participation) == .waiting)
        await backend.setOnline(true)
        for _ in 0..<3 {
            await device.new.refresh()
            await backend.send()
        }
        #expect(device.newOccurrences().allSatisfy { !$0.hasSuffix("done") })
        #expect(try device.migration.unimportedOutcomes().count == 2)
    }

    /// The tasks are registered, but what the user has done can't be stored before they leave.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func userLeavesBeforeTheImportWorks() async throws {
        let backend = BackendWithoutCompletions()
        let device = Device(backend)
        let study = try study()
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        try device.completeOldEvents(110)
        var participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
        await #expect(throws: BackendWithoutCompletions.Failure.self) {
            try await device.migration.register(study, for: participation)
        }
        #expect(!device.newOccurrences().isEmpty)
        await backend.repair()
        participation.leave(on: device.today)
        #expect(try await device.migration.register(study, for: participation) == .done)
        await device.new.refresh()
        #expect(device.newOccurrences().allSatisfy { !$0.hasSuffix("done") })
        #expect(try device.migration.unimportedOutcomes().count == 2)
    }

    /// A task on a certain date was for the enrollment in which it was due. The old scheduler doesn't show it any more either.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true], [false, true])
    func taskOnADateBeforeStartingOver(isDone: Bool, hasMovedBefore: Bool) async throws {
        let device = Device()
        let calendar = Calendar(identifier: .gregorian)
        let study = try study { study in
            study.addSchedule(140, of: 1, .once(.date(calendar.dateComponents([.year, .month, .day], from: Device.date(-30)))))
        }
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-60))
        if isDone {
            try device.completeOldEvents(140)
        }
        var participation = StudyParticipation(joinedOn: device.today.adding(days: -60))
        if hasMovedBefore {
            #expect(try await device.migration.register(study, for: participation) == .done)
            #expect(device.newOccurrences().contains(isDone ? "140 -30 done" : "140 -30"))
        }
        participation.rejoin(on: device.today.adding(days: -10), .startOver)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(!device.newOccurrences(enrollment: 2).contains { $0.hasPrefix("140") })
        #expect(try device.oldEvents.isEmpty)
        #expect(device.newOccurrences(enrollment: 2).contains("120 -10"))
    }

    /// A device that hasn't been used since the user started over still has old data.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func oldCompletionsDoNotCountAfterStartingOver() async throws {
        let device = Device()
        let study = try study()
        try await device.manager.enroll(in: study, enrollmentDate: Device.date(-18))
        try device.completeOldEvents(110)
        let outcomes = try device.old.queryAllOutcomes().count
        #expect(outcomes == 2)

        var participation = StudyParticipation(joinedOn: device.today.adding(days: -18))
        participation.rejoin(on: device.today.adding(days: 1), .startOver)
        #expect(try await device.migration.register(study, for: participation) == .done)
        #expect(device.newOccurrences(enrollment: 2) == ["110 1", "120 1", "130 1", "110 15"])
        #expect(try device.oldEvents.isEmpty)
        #expect(try device.migration.unimportedOutcomes().count == outcomes)
    }
}


extension String {
    /// The numbers in the description of an event.
    fileprivate var numbers: (day: Int, schedule: Int) {
        let parts = split(separator: " ").compactMap { Int($0) }
        return (parts[1], parts[0])
    }
}
#endif
