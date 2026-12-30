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
import Synchronization
import Testing


/// Several devices of a user who takes part in a study.
///
/// The time limit is long, because all tests share the main actor, and it includes the time in which a test waits for the others.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct StudyRegistrationTests {
    /// The current date on all devices.
    @available(iOS 18, macOS 15, watchOS 11, *)
    final class Today: Sendable {
        private let date: Mutex<String>

        var now: Date {
            let date = date.withLock { $0 }
            return (try? Date("\(date)T12:00:00Z", strategy: .iso8601)) ?? .distantPast
        }

        init(_ date: String) {
            self.date = Mutex(date)
        }

        func set(_ date: String) {
            self.date.withLock { $0 = date }
        }
    }

    /// An app on one of the user's devices.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    struct App {
        let backend: ManualServerBackend
        let scheduler: FHIRScheduler

        /// The tasks that are due between two dates, such as `1 10 2027-01-05 done` with the enrollment and the number of the schedule.
        var occurrences: [String] {
            scheduler.occurrences(in: "2027-01-01"..."2027-03-31").map { occurrence in
                let id = StudyTaskOrigin(occurrence)
                let schedule = (100...199).first { TestStudy.uuid($0) == id?.schedule }
                return "\(id?.enrollment ?? 0) \(schedule ?? 0) \(occurrence.date) \(occurrence.state)"
            }
        }

        init(_ server: TestServer, _ today: Today, in timeZone: TimeZone = .gmt) async throws {
            backend = await ManualServerBackend(server: server)
            await backend.setSendsBeforeCatchingUp(true)
            scheduler = FHIRScheduler(
                identifierSystem: "https://example.org/tasks",
                environment: FHIRScheduler.Environment(now: { today.now }, timeZone: { timeZone }, retryDelay: { _ in .milliseconds(1) })
            )
            try await scheduler.connect(to: backend)
        }

        /// Registers a study as an app does when it starts, and waits until the server has everything.
        func start(_ study: StudyBundle, _ participation: StudyParticipation) async throws {
            var status = try await scheduler.register(study, for: participation)
            for _ in 0..<1000 where status == .waiting {
                await backend.send()
                status = try await scheduler.register(study, for: participation)
            }
            #expect(status == .done)
            await backend.send()
            #expect(scheduler.issues.isEmpty)
        }

        /// Receives what other devices have done.
        func update() async {
            #expect(await scheduler.refresh())
        }

        func complete(_ schedule: Int, on date: LocalDate) async throws {
            let occurrence = try #require(scheduler.occurrences(on: date).first { StudyTaskOrigin($0)?.schedule == TestStudy.uuid(schedule) })
            _ = try await scheduler.complete(occurrence)
            await backend.send()
        }
    }

    /// A study with a task every 2 weeks and one that is due once, 6 days after the enrollment.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func study(revision: UInt = 1, _ change: (inout TestStudy) throws -> Void = { _ in }) throws -> StudyBundle {
        var study = TestStudy()
        study.revision = revision
        try study.addArticle(1, ["en-US": ("Every 2 weeks", nil)])
        try study.addArticle(2, ["en-US": ("Once", nil)])
        study.addSchedule(110, of: 1, .repeated(.weekly(interval: 2, weekday: nil, hour: 6)))
        study.addSchedule(120, of: 2, .once(.event(.activation, offsetInDays: 6)))
        try change(&study)
        return try study.bundle()
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func allDevicesShowTheSame() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let (phone, tablet) = (try await App(server, today), try await App(server, today))
        let participation = StudyParticipation(joinedOn: "2027-01-05")
        try await phone.start(study(), participation)
        try await phone.complete(110, on: "2027-01-05")
        let calls = await tablet.backend.numberOfCalls
        try await tablet.start(study(), participation)
        #expect(await tablet.backend.numberOfCalls == calls)
        let expected = [
            "1 110 2027-01-05 done", "1 120 2027-01-11 open", "1 110 2027-01-19 open", "1 110 2027-02-02 open", "1 110 2027-02-16 open",
            "1 110 2027-03-02 open", "1 110 2027-03-16 open", "1 110 2027-03-30 open"
        ]
        #expect(phone.occurrences == expected)
        #expect(tablet.occurrences == expected)
        // The app has been installed again.
        #expect(try await App(server, today).occurrences == expected)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resuming() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let app = try await App(server, today)
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study(), participation)
        try await app.complete(110, on: "2027-01-05")

        today.set("2027-01-08")
        participation.leave(on: "2027-01-08")
        try await app.start(study(), participation)
        #expect(app.occurrences == ["1 110 2027-01-05 done"])

        // The rhythm stays the same, and the task that would have been due in the meantime doesn't come back.
        today.set("2027-02-20")
        participation.rejoin(on: "2027-02-20", .resume)
        try await app.start(study(), participation)
        #expect(app.occurrences == ["1 110 2027-01-05 done", "1 110 2027-03-02 open", "1 110 2027-03-16 open", "1 110 2027-03-30 open"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func startingOver() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let app = try await App(server, today)
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study(), participation)
        try await app.complete(110, on: "2027-01-05")
        today.set("2027-01-12")
        try await app.complete(120, on: "2027-01-11")

        // The user has installed the app again, and it lets them start over.
        today.set("2027-03-05")
        participation.rejoin(on: "2027-03-05", .startOver)
        let newInstallation = try await App(server, today)
        try await newInstallation.start(study(), participation)
        let expected = [
            "1 110 2027-01-05 done", "1 120 2027-01-11 done", "1 110 2027-01-19 open", "1 110 2027-02-02 open", "1 110 2027-02-16 open",
            "1 110 2027-03-02 open", "2 110 2027-03-05 open", "2 120 2027-03-11 open", "2 110 2027-03-19 open"
        ]
        #expect(newInstallation.occurrences == expected)
        await app.update()
        #expect(app.occurrences == expected)
    }

    /// The ECGs of the new enrollment only follow each other, also if another device doesn't know yet that the user has started over.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpsAfterStartingOver() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let (phone, tablet) = (try await App(server, today), try await App(server, today))
        let study = try study { study in
            try study.addArticle(3, ["en-US": ("ECG", nil)])
            study.addSchedule(130, of: 3, .once(.event(.enrollment)))
            study.addSchedule(131, of: 3, .once(.event(.completedTask(componentId: TestStudy.uuid(3)), offsetInDays: 5)))
        }
        func ecgs(_ app: App) -> [String] {
            app.occurrences.filter { $0.contains(" 130 ") || $0.contains(" 131 ") }
        }
        let old = StudyParticipation(joinedOn: "2027-01-05")
        try await phone.start(study, old)
        try await tablet.start(study, old)
        try await phone.complete(130, on: "2027-01-05")
        #expect(ecgs(phone) == ["1 130 2027-01-05 done", "1 131 2027-01-10 open"])
        await tablet.update()

        today.set("2027-03-05")
        var new = old
        new.rejoin(on: "2027-03-05", .startOver)
        try await phone.start(study, new)
        // The ECG that the user did in January doesn't lead to one in the new enrollment.
        #expect(ecgs(phone) == ["1 130 2027-01-05 done", "1 131 2027-01-10 open", "2 130 2027-03-05 open"])
        // Neither does one that this device still adds to the earlier enrollment.
        try await tablet.complete(131, on: "2027-01-10")
        await phone.update()
        let earlier = ["1 130 2027-01-05 done", "1 131 2027-01-10 done"]
        #expect(ecgs(phone) == earlier + ["2 130 2027-03-05 open"])

        try await phone.complete(130, on: "2027-03-05")
        #expect(ecgs(phone) == earlier + ["2 130 2027-03-05 done", "2 131 2027-03-10 open"])
        try await tablet.start(study, new)
        #expect(ecgs(tablet) == ecgs(phone))
        today.set("2027-03-10")
        try await tablet.complete(131, on: "2027-03-10")
        await phone.update()
        #expect(ecgs(phone) == earlier + ["2 130 2027-03-05 done", "2 131 2027-03-10 done", "2 131 2027-03-15 open"])
        #expect(ecgs(tablet) == ecgs(phone))
    }

    /// The app is closed before it has ended the earlier enrollment, and another device doesn't know yet that it is over.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func earlierEnrollmentNeverStaysActive() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let (phone, tablet) = (try await App(server, today), try await App(server, today))
        let old = StudyParticipation(joinedOn: "2027-01-05")
        try await phone.start(study(), old)
        try await tablet.start(study(), old)

        today.set("2027-01-20")
        var new = old
        new.rejoin(on: "2027-01-20", .startOver)
        try await phone.start(study(), new)
        // This device adds a task to the earlier enrollment.
        let newerStudy = try study(revision: 2) { study in
            try study.addArticle(3, ["en-US": ("New", nil)])
            study.addSchedule(130, of: 3, .repeated(.weekly(weekday: nil, hour: 6)))
        }
        try await tablet.start(newerStudy, old)
        await phone.update()
        #expect(phone.occurrences.contains { $0.hasPrefix("1 130") })
        try await phone.start(study(), new)
        #expect(!phone.occurrences.contains { $0.hasPrefix("1 130") })
        try await tablet.start(newerStudy, new)
        await phone.update()
        #expect(tablet.occurrences == phone.occurrences)
        #expect(tablet.occurrences.filter { $0.hasPrefix("1") } == ["1 110 2027-01-05 open", "1 120 2027-01-11 open", "1 110 2027-01-19 open"])
        #expect(tablet.occurrences.contains { $0.hasPrefix("2 130") })
    }

    /// The tasks count from the day of the enrollment, whenever a device registers them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: ["2027-01-03", "2027-01-04", "2027-02-20"])
    func registeringLate(on date: String) async throws {
        let server = TestServer()
        let today = Today(date)
        let app = try await App(server, today)
        let participation = StudyParticipation(joinedOn: "2027-01-03")
        let expected = [
            "1 121 2027-01-03 open", "1 110 2027-01-03 open", "1 120 2027-01-09 open", "1 110 2027-01-17 open", "1 110 2027-01-31 open",
            "1 110 2027-02-14 open", "1 110 2027-02-28 open", "1 110 2027-03-14 open", "1 110 2027-03-28 open"
        ]
        try await app.start(study { $0.addSchedule(121, of: 2, .once(.event(.enrollment))) }, participation)
        #expect(app.occurrences == expected)

        // A task that the study gets later has never been there before, so the user hasn't missed it.
        today.set("2027-03-01")
        try await app.start(study(revision: 2) { study in
            study.addSchedule(121, of: 2, .once(.event(.enrollment)))
            study.addSchedule(130, of: 2, .once(.event(.enrollment)))
            study.addSchedule(131, of: 2, .repeated(.weekly(interval: 2, weekday: nil, hour: 9)))
        }, participation)
        #expect(app.occurrences.filter { !$0.hasPrefix("1 13") } == expected)
        #expect(app.occurrences.filter { $0.hasPrefix("1 13") } == ["1 131 2027-03-14 open", "1 131 2027-03-28 open"])
    }

    /// The study has removed a task before the user joined, but one of their devices still has the old version of the study.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func outdatedDeviceAddsNothingToThePast() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let participation = StudyParticipation(joinedOn: "2027-01-05")
        let phone = try await App(server, today)
        try await phone.start(study(revision: 2), participation)
        let expected = phone.occurrences

        today.set("2027-02-20")
        let tablet = try await App(server, today)
        try await tablet.start(study { study in
            study.addSchedule(130, of: 2, .repeated(.daily(hour: 9)))
            study.addSchedule(131, of: 2, .once(.event(.enrollment)))
        }, participation)
        #expect(tablet.occurrences.first { $0.hasPrefix("1 13") } == "1 130 2027-02-20 open")
        await phone.update()
        try await phone.start(study(revision: 2), participation)
        #expect(phone.occurrences == expected)
    }

    /// The app was closed before it had registered all tasks.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registeringTheRestLater() async throws {
        let server = TestServer()
        let today = Today("2027-01-03")
        let app = try await App(server, today)
        let participation = StudyParticipation(joinedOn: "2027-01-03")
        try await app.start(study(), participation)
        let complete = app.occurrences
        let versions = try await app.backend.catchUp().serviceRequests
        let otherBackend = await ManualServerBackend(server: TestServer())
        try await otherBackend.save([.create(#require(versions.first))])
        await otherBackend.send()

        today.set("2027-01-20")
        try await app.scheduler.connect(to: otherBackend)
        #expect(app.occurrences.count < complete.count)
        #expect(try await app.scheduler.register(study(), for: participation) == .done)
        #expect(app.occurrences == complete)
    }

    /// Someone who has a break has nothing to do during it, but everything since the day on which they came back.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resumingIsRegisteredLate() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let app = try await App(server, today)
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        let study = try study { $0.addSchedule(121, of: 2, .repeated(.daily(hour: 9))) }
        try await app.start(study, participation)
        participation.leave(on: "2027-01-07")
        participation.rejoin(on: "2027-01-10", .resume)
        today.set("2027-01-12")
        try await app.start(study, participation)
        // What was due once since they came back is there too, also if its day is over.
        #expect(app.occurrences.contains("1 120 2027-01-11 open"))
        let days = app.occurrences.filter { $0.hasPrefix("1 121") }.prefix(5)
        #expect(days == ["1 121 2027-01-05 open", "1 121 2027-01-06 open", "1 121 2027-01-10 open", "1 121 2027-01-11 open", "1 121 2027-01-12 open"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endThatIsKnownInAdvance() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let app = try await App(server, today)
        var participation = StudyParticipation(joinedOn: "2027-01-05", until: "2027-02-02")
        try await app.start(study(), participation)
        let all = ["1 110 2027-01-05 open", "1 120 2027-01-11 open", "1 110 2027-01-19 open"]
        #expect(app.occurrences == all)
        today.set("2027-02-02")
        try await app.start(study(), participation)
        #expect(app.occurrences == all)

        // An end that is set later is no mistake of the app. It applies when the day has come, or with the next revision of the study.
        let appWithoutEnd = try await App(TestServer(), today)
        today.set("2027-01-05")
        var laterEnd = StudyParticipation(joinedOn: "2027-01-05")
        try await appWithoutEnd.start(study(), laterEnd)
        laterEnd.leave(on: "2027-02-02")
        try await appWithoutEnd.start(study(), laterEnd)
        #expect(appWithoutEnd.occurrences.count == 8)
        try await appWithoutEnd.start(study(revision: 2), laterEnd)
        #expect(appWithoutEnd.occurrences == all)

        // Leaving earlier is possible.
        let otherApp = try await App(TestServer(), today)
        today.set("2027-01-05")
        try await otherApp.start(study(), participation)
        today.set("2027-01-10")
        participation.leave(on: "2027-01-10")
        try await otherApp.start(study(), participation)
        #expect(otherApp.occurrences == ["1 110 2027-01-05 open"])
    }

    // MARK: Calls at the same time

    /// Starts to register a study, and returns while its files are being read.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func startRegistering(
        _ study: StudyBundle,
        _ participation: StudyParticipation,
        with scheduler: FHIRScheduler
    ) async -> Task<FHIRScheduler.TaskSetStatus, any Error> {
        let numberOfPreparations = scheduler.numberOfPreparations
        let call = Task {
            try await scheduler.register(study, for: participation)
        }
        while scheduler.numberOfPreparations == numberOfPreparations {
            await Task.yield()
        }
        return call
    }

    /// The study of a user must never end up in the data of the next one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func userSignsOutWhileTheStudyIsRead(hasLeftBefore: Bool) async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        var participation = StudyParticipation(joinedOn: "2027-01-01")
        if hasLeftBefore {
            participation.leave(on: "2027-01-02")
            participation.rejoin(on: "2027-01-03", .startOver)
        }
        let call = try await startRegistering(study(), participation, with: app.scheduler)
        app.scheduler.disconnect()
        let nextServer = TestServer()
        let nextBackend = await ManualServerBackend(server: nextServer)
        try await app.scheduler.connect(to: nextBackend)
        #expect(try await call.value == .cancelled)
        #expect(await app.scheduler.refresh())
        await nextBackend.send()
        #expect(app.occurrences.isEmpty)
        #expect(await nextBackend.numberOfCalls == 0)
    }

    /// The end of the last enrollment waits for the server when the user signs out.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func userSignsOutWhileAnEarlierEnrollmentEnds() async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        var participation = StudyParticipation(joinedOn: "2027-01-01")
        try await app.start(study(), participation)
        await app.backend.setOnline(false)
        participation.rejoin(on: "2027-01-05", .startOver)
        #expect(try await app.scheduler.register(study(), for: participation) == .waiting)
        let nextBackend = await ManualServerBackend(server: TestServer())
        try await app.scheduler.connect(to: nextBackend)
        #expect(await app.scheduler.refresh())
        #expect(app.occurrences.isEmpty)
        #expect(await nextBackend.numberOfCalls == 0)
    }

    /// The first call reads a large study, and the second one has nothing to read or is faster.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func laterCallCounts(hasLeft: Bool) async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        let large = try study { study in
            for number in 40..<80 {
                try study.addArticle(number, ["en-US": ("Title", nil), "de-DE": ("Titel", nil), "es-US": ("Título", nil)])
                study.addSchedule(100 + number, of: number, .repeated(.daily(hour: 9)))
            }
        }
        let small = try study(revision: 2)
        let earlier = await startRegistering(large, participation, with: app.scheduler)
        if hasLeft {
            participation.leave(on: "2027-01-05")
        }
        let later = await startRegistering(small, participation, with: app.scheduler)
        _ = try await (earlier.value, later.value)
        // Whatever is still waiting now has everything that it needs.
        for _ in 0..<3 {
            await app.backend.send()
            await app.update()
        }
        #expect(!app.occurrences.contains { $0.hasPrefix("1 14") })
        #expect(app.occurrences.isEmpty == hasLeft)
    }

    /// The app ends the task set itself while the study is read.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func appEndsTheTaskSetDirectly() async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        let call = try await startRegistering(study(), StudyParticipation(joinedOn: "2027-01-05"), with: app.scheduler)
        try await app.scheduler.end(StudyTasks.set(of: TestStudy.id), run: 1, on: "2027-01-05")
        #expect(try await call.value == .cancelled)
        #expect(app.occurrences.isEmpty)
    }

    /// A call that isn't valid has no effect, also not on another one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func invalidCallWhileTheStudyIsRead() async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        let set = StudyTasks.set(of: TestStudy.id)
        let call = try await startRegistering(study(), StudyParticipation(joinedOn: "2027-01-05"), with: app.scheduler)
        await #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
            try await app.scheduler.end(set, run: 0, on: "2027-01-05")
        }
        await #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
            try await app.scheduler.register([], as: set, revision: -1)
        }
        #expect(try await call.value == .done)
        #expect(!app.occurrences.isEmpty)
    }

    /// The device learns about an earlier departure while the first one is still waiting for the server.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func earliestDepartureCountsWhileOffline() async throws {
        let today = Today("2027-01-05")
        let app = try await App(TestServer(), today)
        let study = try study { $0.addSchedule(121, of: 2, .repeated(.daily(hour: 9))) }
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study, participation)
        today.set("2027-01-10")
        await app.backend.setOnline(false)
        participation.leave(on: "2027-01-10")
        #expect(try await app.scheduler.register(study, for: participation) == .waiting)
        participation.leave(on: "2027-01-08")
        #expect(try await app.scheduler.register(study, for: participation) == .waiting)
        await app.backend.setOnline(true)
        try await app.start(study, participation)
        #expect(app.occurrences.last == "1 121 2027-01-07 open")
    }

    /// The user has joined again where it is already the next day.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resumingWhereItIsStillTheDayBefore() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let app = try await App(server, today, in: #require(TimeZone(secondsFromGMT: -13 * 3600)))
        let study = try study { study in
            study.addSchedule(121, of: 2, .repeated(.daily(hour: 9)))
            study.addSchedule(122, of: 2, .repeated(.daily(hour: 10), offset: DateComponents(day: -10)))
        }
        var participation = StudyParticipation(joinedOn: "2027-01-04")
        try await app.start(study, participation)
        participation.leave(on: "2027-01-06")
        today.set("2027-01-20")
        #expect(app.scheduler.today == "2027-01-19")
        try await app.start(study, participation)
        participation.rejoin(on: "2027-01-20", .resume)
        try await app.start(study, participation)
        for schedule in [121, 122] {
            #expect(!app.occurrences.contains("1 \(schedule) 2027-01-19 open"))
            #expect(app.occurrences.contains("1 \(schedule) 2027-01-20 open"))
        }

        // The same applies to someone who joins for the first time.
        let newApp = try await App(TestServer(), today, in: #require(TimeZone(secondsFromGMT: -13 * 3600)))
        try await newApp.start(study, StudyParticipation(joinedOn: "2027-01-20"))
        #expect(!newApp.occurrences.contains { $0.contains("2027-01-19") })
        #expect(newApp.occurrences.contains("1 122 2027-01-20 open"))
    }

    /// It is still the day before on this device, but the next enrollment shows that the user has left in any case.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func earlierPeriodEndsTomorrow() async throws {
        let server = TestServer()
        let today = Today("2027-01-10")
        let app = try await App(server, today, in: #require(TimeZone(secondsFromGMT: -13 * 3600)))
        let study = try study { $0.addSchedule(121, of: 2, .repeated(.daily(hour: 9))) }
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study, participation)
        #expect(app.scheduler.today == "2027-01-09")
        participation = try StudyParticipation(periods: [
            StudyParticipation.Period(enrollment: 1, start: "2027-01-05", end: "2027-01-10"),
            StudyParticipation.Period(enrollment: 2, start: "2027-01-10")
        ])
        try await app.start(study, participation)
        #expect(app.occurrences.contains("1 121 2027-01-09 open"))
        #expect(!app.occurrences.contains("1 121 2027-01-10 open"))
        #expect(app.occurrences.contains("2 121 2027-01-10 open"))
    }

    /// The study's files may be there on another device. If this one can't read them, it must not end the tasks for all.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unreadableStudyChangesNothing() async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study(), participation)
        let occurrences = app.occurrences
        let broken = try study(revision: 2)
        try FileManager.default.removeItem(at: broken.bundleUrl.appending(path: "article/Article1+en-US.md"))
        await #expect(throws: (any Error).self) {
            try await app.scheduler.register(broken, for: participation)
        }
        #expect(app.occurrences == occurrences)

        // An earlier enrollment ends anyway, and so does the last one if the user leaves.
        participation.rejoin(on: "2027-01-05", .startOver)
        await #expect(throws: (any Error).self) {
            try await app.scheduler.register(broken, for: participation)
        }
        #expect(app.occurrences.isEmpty)
        participation.leave(on: "2027-01-05")
        try await app.start(broken, participation)
        #expect(app.occurrences.isEmpty)
    }

    /// A mistake in one schedule leaves the others as they are. As soon as a new revision has corrected it, its task is there.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func scheduleThatIsLeftOut() async throws {
        let server = TestServer()
        let today = Today("2027-01-05")
        let (phone, tablet) = (try await App(server, today), try await App(server, today))
        let participation = StudyParticipation(joinedOn: "2027-01-05")
        let otherApp = try await App(TestServer(), today)
        try await otherApp.start(study(), participation)
        let expected = otherApp.occurrences
        // The broken ones come first. One has a time that doesn't exist, and the other one follows something that isn't in the study.
        let broken = try study { study in
            try study.addArticle(3, ["en-US": ("Broken", nil)])
            study.addSchedule(130, of: 3, .repeated(.daily(hour: 24)))
            study.addSchedule(131, of: 3, .once(.event(.completedTask(componentId: TestStudy.uuid(9)), offsetInDays: 1)))
            study.schedules.reverse()
        }
        for app in [phone, tablet] {
            try await app.start(broken, participation)
            #expect(app.occurrences == expected)
        }

        today.set("2027-01-08")
        let corrected = try study(revision: 2) { study in
            try study.addArticle(3, ["en-US": ("Corrected", nil)])
            study.addSchedule(130, of: 3, .repeated(.weekly(weekday: nil, hour: 9)))
        }
        try await phone.start(corrected, participation)
        #expect(phone.occurrences.filter { !$0.hasPrefix("1 130") } == expected)
        #expect(phone.occurrences.first { $0.hasPrefix("1 130") } == "1 130 2027-01-12 open")
        // A device that doesn't have the new revision yet must not end the task that it can't express.
        await tablet.update()
        try await tablet.start(broken, participation)
        #expect(tablet.occurrences == phone.occurrences)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func removedComponent() async throws {
        let today = Today("2027-01-05")
        let app = try await App(TestServer(), today)
        let participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study(), participation)
        today.set("2027-01-20")
        var smaller = TestStudy()
        smaller.revision = 2
        try smaller.addArticle(1, ["en-US": ("Every 2 weeks", nil)])
        smaller.addSchedule(110, of: 1, .repeated(.weekly(interval: 2, weekday: nil, hour: 6)))
        let study = try smaller.bundle()
        try await app.start(study, participation)
        // The missed one stays in the history. An app can tell that the study doesn't have it any more.
        let occurrence = try #require(app.scheduler.occurrences(on: "2027-01-11").first)
        #expect(StudyTaskOrigin(occurrence)?.schedule == TestStudy.uuid(120))
        #expect(study.studyDefinition.component(for: occurrence, in: participation) == nil)
        #expect(try self.study().studyDefinition.component(for: occurrence, in: participation)?.id == TestStudy.uuid(2))
    }

    // MARK: What the user has to do

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func componentOfAnOccurrence() async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        let study = try study()
        try await app.start(study, participation)
        let own = TaskDefinition(id: "own", title: "Title", schedule: .daily(), component: TestStudy.uuid(1).canonicalURL)
        try await app.scheduler.register([own], as: .main, revision: 1)
        let occurrences = app.scheduler.occurrences(on: "2027-01-05")
        func components() -> [StudyDefinition.Component.ID?] {
            occurrences.map { study.studyDefinition.component(for: $0, in: participation)?.id }
        }
        // The first one is the app's own task, which doesn't come from the study.
        #expect(occurrences.map(\.id.task.value) == ["own", "study.1." + TestStudy.uuid(110).lowercase])
        #expect(components() == [nil, TestStudy.uuid(1)])
        #expect(StudyTaskOrigin(occurrences[0]) == nil)
        let origin = try #require(StudyTaskOrigin(occurrences[1]))
        #expect((origin.study, origin.enrollment) == (TestStudy.id, 1))
        #expect((origin.component, origin.schedule) == (TestStudy.uuid(1), TestStudy.uuid(110)))
        // The user can still look at it after a break, but not do a task of an enrollment that is over.
        participation.leave(on: "2027-01-06")
        participation.rejoin(on: "2027-01-08", .resume)
        #expect(components() == [nil, TestStudy.uuid(1)])
        participation.rejoin(on: "2027-01-09", .startOver)
        #expect(components() == [nil, nil])
    }

    /// Other platforms and apps rely on these codes, for example to choose an icon.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func storedCategories() async throws {
        let app = try await App(TestServer(), Today("2027-01-05"))
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Article", nil)])
        try study.addQuestionnaire(2, ["en-US": ("Questionnaire", nil)])
        let activeTask = StudyDefinition.CustomActiveTaskComponent.ActiveTask(identifier: "org.example.ecg", title: [.enUS: "ECG"])
        study.components.append(.customActiveTask(.init(id: TestStudy.uuid(3), activeTask: activeTask)))
        let scheduler = "https://grovealliance.org/fhir/scheduler/CodeSystem/grove-scheduler-task-category"
        var expected = [
            "Article": "\(scheduler) article",
            "Questionnaire": "\(scheduler) questionnaire",
            "ECG": "https://grovealliance.org/fhir/study/CodeSystem/active-task org.example.ecg"
        ]
        #if canImport(Darwin)
        study.components.append(.timedWalkingTest(.init(id: TestStudy.uuid(4), test: .sixMinuteWalkTest)))
        study.components.append(.timedWalkingTest(.init(id: TestStudy.uuid(5), test: .twelveMinuteRunTest)))
        expected["Six-Minute Walk Test"] = "\(scheduler) walking-test"
        expected["12-Minute Run Test"] = "\(scheduler) running-test"
        #endif
        for number in 1...study.components.count {
            study.addSchedule(100 + number, of: number, .repeated(.daily(hour: 9)))
        }
        try await app.start(study.bundle(), StudyParticipation(joinedOn: "2027-01-05"))
        let versions = try await app.backend.catchUp().serviceRequests
        let categories = versions.map { version in
            let codings = version.category?.flatMap { $0.coding ?? [] } ?? []
            let texts = codings.map { "\($0.system?.value?.url.absoluteString ?? "") \($0.code?.value?.string ?? "")" }
            return (version.code?.text?.value?.string ?? "", texts.joined(separator: ", "))
        }
        #expect(Dictionary(categories) { $0 + ", " + $1 } == expected)
    }

    /// It stays the same task. What the user has done still says what it was.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func scheduleThatGetsAnotherComponent() async throws {
        let today = Today("2027-01-05")
        let app = try await App(TestServer(), today)
        let participation = StudyParticipation(joinedOn: "2027-01-05")
        try await app.start(study { $0.addSchedule(130, of: 1, .repeated(.daily(hour: 9))) }, participation)
        try await app.complete(130, on: "2027-01-05")
        today.set("2027-01-06")
        let newStudy = try study(revision: 2) { $0.addSchedule(130, of: 2, .repeated(.daily(hour: 9))) }
        try await app.start(newStudy, participation)
        let occurrences = app.scheduler.occurrences(in: "2027-01-05"..."2027-01-06").filter { StudyTaskOrigin($0)?.schedule == TestStudy.uuid(130) }
        #expect(occurrences.map(\.state) == [.done, .open])
        #expect(occurrences.map { newStudy.studyDefinition.component(for: $0, in: participation)?.id } == [TestStudy.uuid(1), TestStudy.uuid(2)])
    }
}
