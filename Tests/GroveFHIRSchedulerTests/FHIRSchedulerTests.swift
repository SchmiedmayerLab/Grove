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
import class ModelsR4.Reference
import Observation
import Synchronization
import Testing


/// Tests what an app sees, mostly with several devices that share a simulated server.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct FHIRSchedulerTests {
    /// The time and the time zone of a device.
    @available(iOS 18, macOS 15, watchOS 11, *)
    final class Clock: Sendable {
        private let state: Mutex<(now: Date, timeZone: TimeZone)>

        var now: Date {
            get { state.withLock { $0.now } }
            set { state.withLock { $0.now = newValue } }
        }

        var timeZone: TimeZone {
            get { state.withLock { $0.timeZone } }
            set { state.withLock { $0.timeZone = newValue } }
        }

        init(_ text: String) throws {
            state = Mutex((try Date(text, strategy: .iso8601), .gmt))
        }
    }

    /// A device whose scheduler is connected to a server.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    struct Device {
        let backend: ManualServerBackend
        let scheduler: FHIRScheduler

        /// The state of the occurrences on 5 January 2027.
        var states: [TaskOccurrence.State] {
            scheduler.occurrences(on: "2027-01-05").map(\.state)
        }

        var occurrence: TaskOccurrence {
            get throws {
                try #require(scheduler.occurrences(on: "2027-01-05").first)
            }
        }

        init(_ server: TestServer, _ clock: Clock, isOnline: Bool = true) async {
            backend = await ManualServerBackend(server: server, isOnline: isOnline)
            scheduler = FHIRSchedulerTests.makeScheduler(clock)
            scheduler.startConnecting(to: backend)
        }

        @discardableResult
        func register(_ tasks: [TaskDefinition] = [FHIRSchedulerTests.task()], revision: Int = 1, run: Int = 1) async throws -> FHIRScheduler.TaskSetStatus {
            let status = try await scheduler.setTasks(tasks, of: .main, revision: revision, run: run)
            await backend.send()
            return status
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    fileprivate static let set = "https://example.org/my-app/tasks/task-sets/main"

    @available(iOS 18, macOS 15, watchOS 11, *)
    fileprivate static func makeScheduler(_ clock: Clock, backend: (any FHIRScheduler.Backend)? = nil) -> FHIRScheduler {
        let environment = FHIRScheduler.Environment(now: { clock.now }, timeZone: { clock.timeZone }, connectionTimeout: .milliseconds(50))
        return FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", backend: backend, environment: environment)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    fileprivate static func task(
        _ id: String = "bp",
        title: TaskDefinition.Text = "Measure your blood pressure",
        _ schedule: TaskSchedule = .daily(at: "09:00"),
        policy: TaskDefinition.CompletionPolicy = .anytime
    ) -> TaskDefinition {
        TaskDefinition(id: id, title: title, schedule: schedule, completionPolicy: policy)
    }

    /// Waits until a condition is true, and records an issue if that takes too long.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool) async rethrows {
        let end = ContinuousClock.now + .seconds(20)
        while try await !condition() {
            guard ContinuousClock.now < end else {
                Issue.record("The condition never became true.", sourceLocation: sourceLocation)
                return
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: One device

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registeringCompletingAndUndoing() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T08:00:00Z"), backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        #expect(!scheduler.isConnected)
        #expect(try await scheduler.setTasks([Self.task(), Self.task("walk", title: "Take a walk", .daily())], of: .main, revision: 1) == .done)
        #expect(scheduler.isCaughtUp)
        let occurrences = scheduler.occurrences(in: "2027-01-01"..."2027-01-06")
        #expect(occurrences.map(\.id.task.value) == ["walk", "bp", "walk", "bp"])
        #expect(occurrences.map(\.date) == ["2027-01-05", "2027-01-05", "2027-01-06", "2027-01-06"])
        let occurrence = try #require(occurrences.last)
        #expect(occurrence.title == "Measure your blood pressure")
        #expect(occurrence.time == "09:00")

        let result = Reference(reference: "Observation/1")
        let completion = try await scheduler.complete(occurrence, result: result)
        #expect(completion.results == [result])
        #expect(scheduler.occurrence(occurrence.id)?.state == .done)
        #expect(scheduler.occurrence(occurrence.id)?.completions == [completion])
        #expect(try await scheduler.undoCompletion(of: occurrence) == [result])
        #expect(scheduler.occurrence(occurrence.id)?.state == .open)
        #expect(try await scheduler.undoCompletion(of: occurrence).isEmpty)
        #expect(scheduler.issues.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionPolicy() async throws {
        let clock = try Clock("2027-01-05T08:59:59Z")
        let scheduler = Self.makeScheduler(clock, backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        let schedule = TaskSchedule.daily(at: "09:00", lasting: .minutes(30))
        try await scheduler.setTasks(TaskDefinition.CompletionPolicy.allCases.map { Self.task($0.rawValue, schedule, policy: $0) }, of: .main, revision: 1)
        func allowed(on date: LocalDate) -> Set<String> {
            Set(scheduler.occurrences(on: date).filter { $0.completionPolicy.allowsCompletion(of: $0, at: clock.now, in: clock.timeZone) }.map(\.id.task.value))
        }
        #expect(allowed(on: "2027-01-05") == ["anytime", "same-day"])
        #expect(allowed(on: "2027-01-06") == ["anytime"])
        clock.now += 1
        #expect(allowed(on: "2027-01-05") == ["anytime", "same-day", "after-start", "same-day-after-start", "during"])
        clock.now += 1800
        #expect(allowed(on: "2027-01-05") == ["anytime", "same-day", "after-start", "same-day-after-start"])
        clock.now += 86_400
        #expect(allowed(on: "2027-01-05") == ["anytime", "after-start"])

        let during = try #require(scheduler.occurrences(on: "2027-01-05").first { $0.id.task.value == "during" })
        await #expect(throws: FHIRScheduler.CompletionError.notAllowedNow) {
            try await scheduler.complete(during)
        }
        #expect(scheduler.occurrence(during.id)?.state == .open)
    }

    /// The user still sees an occurrence of the version before.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionPolicyOfTheCurrentVersionCounts() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T08:00:00Z"), backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        func occurrence(_ policy: TaskDefinition.CompletionPolicy, revision: Int) async throws -> TaskOccurrence {
            try await scheduler.setTasks([Self.task("bp", .daily(at: "09:00", lasting: .minutes(30)), policy: policy)], of: .main, revision: revision)
            return try #require(scheduler.occurrences(on: "2027-01-05").first)
        }
        let first = try await occurrence(.anytime, revision: 1)
        let second = try await occurrence(.during, revision: 2)
        await #expect(throws: FHIRScheduler.CompletionError.notAllowedNow) {
            try await scheduler.complete(first)
        }
        _ = try await occurrence(.anytime, revision: 3)
        try await scheduler.complete(second)
        #expect(scheduler.occurrence(second.id)?.state == .done)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completingAgainOnlyWritesNewResults() async throws {
        let clock = try Clock("2027-01-05T09:00:00Z")
        let scheduler = Self.makeScheduler(clock, backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        try await scheduler.setTasks([Self.task(policy: .sameDay)], of: .main, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        // Two taps at the same time.
        async let first = scheduler.complete(occurrence)
        async let second = scheduler.complete(occurrence)
        let completion = try await first
        #expect(try await second == completion)
        clock.now += 86_400
        #expect(try await scheduler.complete(occurrence) == completion)
        // A new result is stored, also if the policy wouldn't allow completing the occurrence any more.
        let result = Reference(reference: "QuestionnaireResponse/1")
        let withResult = try await scheduler.complete(occurrence, result: result)
        #expect(withResult.id != completion.id)
        #expect(try await scheduler.complete(occurrence, result: result) == withResult)
        #expect(scheduler.occurrence(occurrence.id)?.completions.map(\.id) == [completion.id, withResult.id])
        // Undoing takes back all of them.
        #expect(try await scheduler.undoCompletion(of: occurrence) == [result])
        #expect(scheduler.occurrence(occurrence.id)?.state == .open)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func doneOccurrenceStaysAfterTheTaskMovedToAnotherTime() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T10:00:00Z"), backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        try await scheduler.setTasks([Self.task(title: "Old", .daily(at: "09:00", lasting: .minutes(30)))], of: .main, revision: 1)
        let old = try #require(scheduler.occurrences(on: "2027-01-05").first)
        try await scheduler.complete(old)
        try await scheduler.setTasks([Self.task(title: "New", .daily(at: "14:00"))], of: .main, revision: 2)
        let occurrences = scheduler.occurrences(on: "2027-01-05")
        #expect(occurrences.map(\.title) == ["Old", "New"])
        #expect(occurrences.map(\.state) == [.done, .open])
        #expect(occurrences.first?.end(in: .gmt) == TimeZone.gmt.start(of: "2027-01-06"))
        // It disappears when it is undone, because no version creates it any more.
        try await scheduler.undoCompletion(of: old)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["New"])
        // The user can still have the old occurrence on the screen. What they did isn't lost.
        try await scheduler.complete(old)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["Old", "New"])
    }

    /// Every completion points to the version that the user saw, also if the task has changed in the meantime (D3).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionPointsToTheVersionThatTheUserSaw() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T10:00:00Z"), backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        try await scheduler.setTasks([Self.task(title: "Old")], of: .main, revision: 1)
        let seen = try #require(scheduler.occurrences(on: "2027-01-05").first)
        try await scheduler.setTasks([Self.task(title: "New")], of: .main, revision: 2)
        try await scheduler.complete(seen)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["Old"])
        #expect(scheduler.occurrences(on: "2027-01-06").map(\.title) == ["New"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionStaysAfterTravelling() async throws {
        let clock = try Clock("2027-01-05T09:00:00Z")
        let scheduler = Self.makeScheduler(clock, backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        try await scheduler.setTasks([Self.task("walk", .daily())], of: .main, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        let completion = try await scheduler.complete(occurrence)
        #expect(completion.resource.executionPeriod?.end?.value?.description == "2027-01-05T09:00:00Z")
        clock.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        #expect(scheduler.occurrence(occurrence.id)?.state == .done)
        #expect(scheduler.occurrence(occurrence.id)?.start(in: clock.timeZone) == (try Date("2027-01-05T08:00:00Z", strategy: .iso8601)))
        let next = try #require(scheduler.occurrences(on: "2027-01-06").first)
        #expect(try await scheduler.complete(next).resource.executionPeriod?.end?.value?.description == "2027-01-05T01:00:00-08:00")
    }

    /// The user can set the clock back. FHIR doesn't allow a change before the resource was written.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingIsNeverBeforeTheCompletion() async throws {
        let clock = try Clock("2027-01-05T09:00:00Z")
        let backend = ControllableBackend()
        let scheduler = Self.makeScheduler(clock, backend: backend)
        try await scheduler.setTasks([Self.task()], of: .main, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        try await scheduler.complete(occurrence)
        clock.now -= 3600
        try await scheduler.undoCompletion(of: occurrence)
        guard case .undo(_, let time) = await backend.saved.last?.first else {
            Issue.record("The completion wasn't undone.")
            return
        }
        #expect(time.description == "2027-01-05T09:00:00Z")
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func invalidTaskSetsAreRefused() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T09:00:00Z"), backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        let invalid = [
            Self.task("a b"), Self.task(""), Self.task("ä"), Self.task(title: ""), Self.task("x", .daily(every: 0)),
            TaskDefinition(id: "x", title: TaskDefinition.Text("x", language: "en"), instructions: "y", schedule: .daily()),
            TaskDefinition(id: "x", title: "x", category: TaskDefinition.Category(system: "not a uri", code: "x"), schedule: .daily()),
            TaskDefinition(id: "x", title: "x", category: TaskDefinition.Category(system: "https://example.org", code: ""), schedule: .daily()),
            TaskDefinition(id: "x", title: "x", category: TaskDefinition.Category(system: "https://example.org", code: " a"), schedule: .daily()),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), userInfo: ["not a key": 1]),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), userInfo: ["": 1]),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), userInfo: ["key": .decimal(.nan)]),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), userInfo: ["key": .json("{")]),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), userInfo: .init { $0["key", as: Double.self] = .infinity }),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), component: "not a uri"),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), component: "https://example.org/q|1 0"),
            TaskDefinition(id: "x", title: "x", schedule: .daily(), component: "https://example.org/ä"),
            TaskDefinition(id: "x", title: "x", instructions: "", schedule: .daily()),
            Self.task(title: TaskDefinition.Text("x", translations: ["de": ""])), Self.task(title: TaskDefinition.Text("x", translations: ["": "y"])),
            Self.task(title: TaskDefinition.Text("x", language: "en_US")), Self.task(title: TaskDefinition.Text("x", language: "")),
            Self.task("x", .daily(at: "09:00", lasting: .seconds(3_000_000_000)))
        ]
        for task in invalid {
            await #expect(throws: FHIRScheduler.InvalidTaskSet.self, "\(task)") {
                try await scheduler.setTasks([task], of: .main, revision: 1)
            }
        }
        await #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
            try await scheduler.setTasks([Self.task(), Self.task()], of: .main, revision: 1)
        }
        for (set, revision, run) in [("a b", 1, 1), ("https://example.org/ä", 1, 1), ("", 1, 1), (Self.set, -1, 1), (Self.set, 1, 0)] {
            await #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
                try await scheduler.setTasks([Self.task()], of: FHIRScheduler.TaskSet(set), revision: revision, run: run)
            }
            await #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
                try await scheduler.end(FHIRScheduler.TaskSet(revision < 0 ? "" : set), run: run, on: "2027-01-05")
            }
        }
        #expect(throws: Never.self) {
            try FHIRScheduler.TaskSetRevision(set: Self.set, run: Int(Int32.max), revision: 0).validate([], in: "https://example.org/my-app/tasks")
        }
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
    }

    /// What the user has done keeps the values that it had then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func occurrencesHaveTheValuesOfTheirVersion() async throws {
        let clock = try Clock("2027-01-05T09:00:00Z")
        let scheduler = Self.makeScheduler(clock, backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        var task = Self.task()
        task.userInfo = ["device": "cuff"]
        try await scheduler.setTasks([task], of: .main, revision: 1)
        try await scheduler.complete(#require(scheduler.occurrences(on: "2027-01-05").first))
        clock.now += 86_400
        task.userInfo = ["device": "watch", "attempts": 3]
        try await scheduler.setTasks([task], of: .main, revision: 2)
        let versions = scheduler.occurrences(in: "2027-01-05"..."2027-01-06").map(\.version)
        #expect(versions.map(\.?.userInfo) == [["device": "cuff"], ["device": "watch", "attempts": 3]])
        #expect(versions.last??.userInfo["device"]?.string == "watch")
        #expect(versions.last??.userInfo["attempts"]?.integer == 3)
        #expect(versions.last??.userInfo["attempts"]?.decimal == 3)
        #expect(versions.last??.userInfo["attempts"]?.string == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func reportsProblemsWithTheTaskSet() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T09:00:00Z"), backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        try await scheduler.setTasks([Self.task(title: "A")], of: .main, revision: 1)
        try await scheduler.setTasks([Self.task(title: "B")], of: .main, revision: 1)
        let task = TaskIdentifier(system: scheduler.identifierSystem, value: "bp")
        #expect(scheduler.issues == [.revisionNotIncreased(task: task, revision: 1)])
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["A"])
        try await scheduler.setTasks([Self.task(title: "B")], of: .main, revision: 2)
        #expect(scheduler.issues.isEmpty)
        try await scheduler.setTasks([Self.task(title: "B")], of: .init("https://example.org/other"), revision: 1)
        #expect(scheduler.issues == [.otherTaskSet(task: task, set: .main)])
    }

    /// The name of the app's own set is the same on every platform, and an app can also write it itself.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func mainTaskSet() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T09:00:00Z"), backend: OnDeviceSchedulerBackend(persistence: .inMemory))
        try await scheduler.setTasks([Self.task(title: "A")], of: .main, revision: 1)
        let version = try #require(scheduler.occurrences(on: "2027-01-05").first?.version)
        #expect(try FHIRScheduler.TaskSetRevision.registration(of: version.serviceRequest)?.set == "https://example.org/my-app/tasks/task-sets/main")
        try await scheduler.setTasks([Self.task(title: "B")], of: FHIRScheduler.TaskSet(Self.set), revision: 2)
        #expect(scheduler.issues.isEmpty)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["B"])
    }

    // MARK: Connecting

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func tasksAppearAsSoonAsTheServerIsReached() async throws {
        let server = TestServer()
        let device = await Device(server, try Clock("2027-01-05T09:00:00Z"), isOnline: false)
        #expect(try await device.register() == .waiting)
        #expect(!device.scheduler.isCaughtUp)
        #expect(device.states.isEmpty)
        #expect(await device.backend.numberOfCalls == 0)
        await device.backend.setOnline(true)
        await eventually { device.states == [.open] }
        #expect(device.scheduler.isCaughtUp)
        #expect(device.scheduler.issues.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registeringBeforeAUserSignsIn() async throws {
        let scheduler = Self.makeScheduler(try Clock("2027-01-05T09:00:00Z"))
        #expect(try await scheduler.setTasks([Self.task()], of: .main, revision: 1) == .waiting)
        #expect(await !scheduler.refresh())
        try await scheduler.connect(to: OnDeviceSchedulerBackend(subject: "Patient/1", persistence: .inMemory))
        await eventually { scheduler.occurrences(on: "2027-01-05").count == 1 }
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        #expect(occurrence.version?.serviceRequest.subject.reference?.value?.string == "Patient/1")

        scheduler.disconnect()
        #expect(!scheduler.isConnected)
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
        await #expect(throws: FHIRScheduler.CompletionError.notConnected) {
            try await scheduler.complete(occurrence)
        }
        // The task set belonged to the first user, for example to their study.
        try await scheduler.connect(to: OnDeviceSchedulerBackend(subject: "Patient/2", persistence: .inMemory))
        #expect(scheduler.isConnected)
        #expect(await scheduler.refresh())
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func reinstalledAppGetsEverythingBack() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let device = await Device(server, clock)
        try await device.register()
        try await device.scheduler.complete(try device.occurrence)
        await device.backend.send()
        clock.now += 3 * 86_400
        let reinstalled = await Device(server, clock)
        try await reinstalled.register()
        #expect(reinstalled.states == [.done])
        #expect(reinstalled.scheduler.occurrences(in: "2027-01-01"..."2027-01-08").count == 4)
        #expect(await reinstalled.backend.numberOfCalls == 0)
    }

    // MARK: Several devices

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func devicesThatRegisterAtTheSameTimeWriteOneVersion() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let devices = [await Device(server, clock), await Device(server, clock)]
        for device in devices {
            #expect(try await device.scheduler.setTasks([Self.task()], of: .main, revision: 1) == .done)
            // Otherwise, both would write exactly the same, and the server wouldn't have to refuse anything.
            clock.now += 1
        }
        for device in devices {
            await device.backend.send()
        }
        #expect(await server.resources().count == 1)
        for device in devices {
            await device.backend.pull()
            await eventually { device.scheduler.pendingChanges.isEmpty }
            #expect(device.states == [.open])
            #expect(device.scheduler.issues.isEmpty)
        }
    }

    /// Both devices decided before they knew about the other one. The older app has to give in, and the newer one has to try again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newerAppWinsAlsoIfTheOlderOneWasFaster() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let old = await Device(server, clock)
        let new = await Device(server, clock)
        try await old.register([Self.task(title: "1")], revision: 1)
        await eventually { new.states == [.open] }
        clock.now += 2 * 86_400
        try await old.scheduler.setTasks([Self.task(title: "2")], of: .main, revision: 2)
        try await new.scheduler.setTasks([Self.task(title: "3")], of: .main, revision: 3)
        await old.backend.send()
        await new.backend.send()
        // The new app sees that its changes had no effect, and registers again.
        await eventually {
            await new.backend.send()
            await old.backend.send()
            return [old, new].allSatisfy { $0.scheduler.occurrences(on: "2027-01-07").map(\.title) == ["3"] && $0.scheduler.pendingChanges.isEmpty }
        }
        #expect(new.scheduler.issues.isEmpty)
        #expect(old.scheduler.issues.isEmpty)
        #expect(old.scheduler.occurrences(in: "2027-01-05"..."2027-01-08").map(\.title) == ["1", "1", "3", "3"])
    }

    /// The table in "Undoing a completion" of `docs/fhir-scheduler/behavior.md`.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completingAndUndoingOnSeveralDevices() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let first = await Device(server, clock)
        let second = await Device(server, clock)
        try await first.register()
        await eventually { second.states == [.open] }

        // Both complete the occurrence while they are offline.
        try await first.scheduler.complete(try first.occurrence, result: Reference(reference: "Observation/1"))
        clock.now += 60
        try await second.scheduler.complete(try second.occurrence, result: Reference(reference: "Observation/2"))
        await second.backend.send()
        await first.backend.send()
        try await eventually { try first.occurrence.completions.count == 2 && second.occurrence.completions.count == 2 }
        #expect(first.states == [.done])
        #expect(try first.occurrence.completions == second.occurrence.completions)
        #expect(try second.occurrence.completions.first?.results.first?.reference?.value?.string == "Observation/1")

        // One of them undoes it while the other one is offline.
        await second.backend.setOnline(false)
        #expect(try await first.scheduler.undoCompletion(of: try first.occurrence).count == 2)
        await first.backend.send()
        #expect(first.states == [.open])
        #expect(second.states == [.done])
        // On the other one, it still looks done. Completing it again without a new result writes nothing.
        try await second.scheduler.complete(try second.occurrence)
        await second.backend.setOnline(true)
        await eventually { second.states == [.open] }

        // One undoes it again, and the other one completes it where it was still open.
        await second.backend.setOnline(false)
        try await first.scheduler.complete(try first.occurrence)
        try await first.scheduler.undoCompletion(of: try first.occurrence)
        await first.backend.send()
        try await second.scheduler.complete(try second.occurrence)
        await second.backend.setOnline(true)
        await second.backend.send()
        await eventually { first.states == [.done] && second.states == [.done] }
        #expect(first.scheduler.issues.isEmpty)
        #expect(second.scheduler.issues.isEmpty)
    }

    /// Both devices undo the same completion. The second call has no effect, but nothing went wrong.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingOnTwoDevicesIsNotAProblem() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let first = await Device(server, clock)
        let second = await Device(server, clock)
        try await first.register()
        try await first.scheduler.complete(try first.occurrence)
        await first.backend.send()
        await eventually { second.states == [.done] }
        for device in [first, second] {
            try await device.scheduler.undoCompletion(of: try device.occurrence)
            // Otherwise, both would write exactly the same, and the server wouldn't have to refuse anything.
            clock.now += 1
        }
        await first.backend.send()
        await second.backend.send()
        await eventually { second.scheduler.pendingChanges.isEmpty }
        #expect(second.states == [.open])
        #expect(second.scheduler.issues.isEmpty)
    }

    /// Both devices skip the occurrence while they are offline. If one skip stayed, the occurrence wouldn't be open again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingTakesBackTheSkipsOfAllDevices() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let first = await Device(server, clock)
        let second = await Device(server, clock)
        try await first.register()
        await eventually { second.states == [.open] }
        try await first.scheduler.skip(first.occurrence)
        try await second.scheduler.skip(second.occurrence)
        await first.backend.send()
        await second.backend.send()
        try await eventually { try second.occurrence.skips.count == 2 }
        try await second.scheduler.undoSkipping(second.occurrence)
        #expect(second.states == [.open])
        await second.backend.send()
        await eventually { first.states == [.open] }
        #expect((first.scheduler.issues + second.scheduler.issues).isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func viewsLearnAboutChangesFromOtherDevices() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let first = await Device(server, clock)
        let second = await Device(server, clock)
        try await first.register()
        await eventually { second.states == [.open] }
        try await first.scheduler.complete(try first.occurrence)
        await withCheckedContinuation { continuation in
            withObservationTracking {
                _ = second.states
            } onChange: {
                continuation.resume()
            }
            Task {
                await first.backend.send()
            }
        }
        await eventually { second.states == [.done] }
    }

    // MARK: Waiting for the server

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registeringWaitsUntilEarlierChangesAreConfirmed() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let device = await Device(server, clock)
        #expect(try await device.scheduler.setTasks([Self.task(title: "1")], of: .main, revision: 1) == .done)
        #expect(await device.backend.numberOfCalls == 1)
        // The server hasn't confirmed the first version yet.
        #expect(try await device.scheduler.setTasks([Self.task(title: "2")], of: .main, revision: 2) == .waiting)
        #expect(await device.backend.numberOfCalls == 1)
        #expect(device.scheduler.occurrences(on: "2027-01-05").map(\.title) == ["1"])
        await device.backend.send()
        await eventually { device.scheduler.occurrences(on: "2027-01-05").map(\.title) == ["2"] }
        #expect(await device.backend.numberOfCalls == 2)
    }

    /// A completion that hasn't been sent doesn't keep tasks from being registered.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registeringDoesNotWaitForCompletions() async throws {
        let device = await Device(TestServer(), try Clock("2027-01-05T09:00:00Z"))
        try await device.register()
        try await device.scheduler.complete(try device.occurrence)
        await eventually { device.scheduler.pendingChanges.allSatisfy { $0.hasPrefix("Task/") } }
        #expect(try await device.scheduler.setTasks([Self.task(title: "2")], of: .main, revision: 2) == .done)
    }

    /// If the server refuses the same changes twice, trying again doesn't help.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changesThatTheServerNeverAllowsAreReported() async throws {
        let server = TestServer()
        let device = await Device(server, try Clock("2027-01-05T09:00:00Z"))
        await server.refuse { $0.reference.hasPrefix("ServiceRequest/") }
        try await device.scheduler.setTasks([Self.task()], of: .main, revision: 1)
        await eventually {
            await device.backend.send()
            return !device.scheduler.issues.isEmpty
        }
        #expect(device.scheduler.issues.count == 1)
        guard case .refused(let changes, _) = device.scheduler.issues.first else {
            Issue.record("The refused changes aren't reported.")
            return
        }
        #expect(changes.count == 1)
        for _ in 0..<5 {
            await device.backend.send()
            await device.scheduler.refresh()
        }
        #expect(await device.backend.numberOfCalls == 2)
        #expect(device.states.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedCompletionIsReported() async throws {
        let server = TestServer()
        let device = await Device(server, try Clock("2027-01-05T09:00:00Z"))
        try await device.register()
        await server.refuse { $0.reference.hasPrefix("Task/") }
        let completion = try await device.scheduler.complete(try device.occurrence)
        #expect(device.states == [.done])
        await device.backend.send()
        await eventually { device.states == [.open] && !device.scheduler.issues.isEmpty }
        guard case .refused(let changes, _) = device.scheduler.issues.first else {
            Issue.record("The refused completion isn't reported.")
            return
        }
        #expect(changes == [.complete(completion.resource)])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func refusedSkipIsReported(isUndone: Bool) async throws {
        let server = TestServer()
        let device = await Device(server, try Clock("2027-01-05T09:00:00Z"))
        try await device.register()
        try await device.scheduler.skip(device.occurrence)
        let id = try #require(device.occurrence.skips.first?.id)
        if isUndone {
            await device.backend.send()
            try await device.scheduler.undoSkipping(device.occurrence)
        }
        #expect(device.states == [isUndone ? .open : .skipped])
        await server.refuse { $0.reference.hasPrefix("Task/") }
        await device.backend.send()
        await eventually { device.states == [isUndone ? .skipped : .open] && !device.scheduler.issues.isEmpty }
        guard case .refused(let changes, _) = device.scheduler.issues.first else {
            Issue.record("The refused change isn't reported.")
            return
        }
        #expect(changes.map(\.fingerprint) == ["\(isUndone ? "undo" : "skip") Task/\(id)"])
    }

    // MARK: Leaving and joining again

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endingAndResumingATaskSet() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let device = await Device(server, clock)
        let offline = await Device(server, clock)
        let task = Self.task("walk", .daily(every: 2))
        try await device.register([task])
        await eventually { offline.scheduler.occurrences(on: "2027-01-05").count == 1 }
        await offline.backend.setOnline(false)

        clock.now += 4 * 86_400 // 9 January
        try await device.scheduler.end(.main, run: 1, on: "2027-01-08")
        await device.backend.send()
        #expect(device.scheduler.occurrences(in: "2027-01-01"..."2027-02-01").map(\.date) == ["2027-01-05", "2027-01-07"])

        clock.now += 86_400 // 10 January
        try await device.register([task], run: 2)
        let expected: [LocalDate] = ["2027-01-05", "2027-01-07", "2027-01-11", "2027-01-13"]
        #expect(device.scheduler.occurrences(in: "2027-01-01"..."2027-01-14").map(\.date) == expected)

        // The other device learns about all of it at once. It has to do the same in the same order.
        #expect(try await offline.scheduler.end(.main, run: 1, on: "2027-01-08") == .waiting)
        #expect(try await offline.scheduler.setTasks([task], of: .main, revision: 1, run: 2) == .waiting)
        await offline.backend.setOnline(true)
        await eventually { offline.scheduler.occurrences(in: "2027-01-01"..."2027-01-14").map(\.date) == expected }
        #expect(await offline.backend.numberOfCalls == 0)
    }

    /// The end of the first run is refused while the second one is being registered. It still has to come first, with its own date.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedEndRunsBeforeTheNextRun() async throws {
        let server = TestServer()
        let clock = try Clock("2027-01-05T09:00:00Z")
        let device = await Device(server, clock)
        try await device.register()
        clock.now += 9 * 86_400 // 14 January
        #expect(try await device.scheduler.end(.main, run: 1, on: "2027-01-07") == .done)
        let isFirst = Mutex(true)
        await server.refuse { _ in
            isFirst.withLock { isFirst in
                defer { isFirst = false }
                return isFirst
            }
        }
        await device.backend.setSendsBeforeCatchingUp(true)
        _ = try await device.scheduler.setTasks([Self.task()], of: .main, revision: 1, run: 2)
        await eventually {
            await device.backend.send()
            return device.scheduler.pendingChanges.isEmpty && device.scheduler.occurrences(on: "2027-01-14").count == 1
        }
        let dates = device.scheduler.occurrences(in: "2027-01-01"..."2027-01-15").map(\.date)
        #expect(dates == ["2027-01-05", "2027-01-06", "2027-01-14", "2027-01-15"])
        #expect(device.scheduler.issues.isEmpty)
    }

    /// The user leaves the study while the registration is still waiting for the server.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endingCancelsAWaitingRegistration() async throws {
        let device = await Device(TestServer(), try Clock("2027-01-05T09:00:00Z"), isOnline: false)
        #expect(try await device.register() == .waiting)
        #expect(try await device.scheduler.end(.main, run: 1, on: "2027-01-05") == .waiting)
        await device.backend.setOnline(true)
        await eventually { device.scheduler.isCaughtUp }
        await device.scheduler.refresh()
        #expect(await device.backend.numberOfCalls == 0)
        #expect(device.states.isEmpty)
    }

    // MARK: Other authors

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func reportsWhatItDoesNotSupport() async throws {
        let server = TestServer()
        let device = await Device(server, try Clock("2027-01-05T09:00:00Z"))
        try await device.register()
        let json = #"""
        {
            "resourceType": "ServiceRequest", "id": "newer", "status": "active", "intent": "order", "code": {"text": "New"},
            "identifier": [{"system": "https://example.org/my-app/tasks", "value": "bp"}], "subject": {"reference": "Patient/x"},
            "occurrenceTiming": {"repeat": {"boundsPeriod": {"start": "2027-01-06"}, "frequency": 1, "period": 6, "periodUnit": "h"}},
            "authoredOn": "2027-01-05T08:00:00Z"
        }
        """#
        await server.write(try LosslessJSONValue(parsing: Data(json.utf8)))
        await server.push()
        await eventually { !device.scheduler.issues.isEmpty }
        guard case .unsupported(let resource) = device.scheduler.issues.first else {
            Issue.record("The resource isn't reported.")
            return
        }
        #expect(resource.reference == "ServiceRequest/newer")
        #expect(resource.task?.value == "bp")
        #expect(device.scheduler.occurrences(in: "2027-01-05"..."2027-01-08").map(\.date) == ["2027-01-05"])
        // The app leaves the task alone from now on.
        try await device.register([Self.task(title: "2")], revision: 2)
        #expect(await server.resources().count == 2)
    }
}
