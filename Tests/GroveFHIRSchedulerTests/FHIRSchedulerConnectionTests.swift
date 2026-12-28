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
import struct ModelsR4.FHIRPrimitive
import struct ModelsR4.FHIRString
import class ModelsR4.Reference
import Testing


/// Tests the scheduler with backends that are slow, offline or fail, and with users who sign out while something is still running.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct FHIRSchedulerConnectionTests {
    enum EndOfConnecting: CaseIterable, Sendable {
        case dataCannotBeRead, userSignsOut, nextUserSignsIn, callerIsCancelled
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let set = "https://example.org/set"

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func makeScheduler(
        _ backend: (any FHIRScheduler.Backend)? = nil,
        now: String = "2027-01-05T09:00:00Z",
        timeZone: String = "GMT",
        retryDelay: Duration = .milliseconds(5)
    ) throws -> FHIRScheduler {
        let now = try Date(now, strategy: .iso8601)
        let timeZone = try #require(TimeZone(identifier: timeZone))
        let environment = FHIRScheduler.Environment(now: { now }, timeZone: { timeZone }, retryDelay: { _ in retryDelay })
        return FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: backend, environment: environment)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func task(_ id: String = "bp", title: TaskDefinition.Text = "Title", policy: TaskDefinition.CompletionPolicy = .anytime) -> TaskDefinition {
        TaskDefinition(id: id, title: title, schedule: .daily(), completionPolicy: policy)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool) async rethrows {
        for _ in 0..<5000 {
            if try await condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("The condition never became true.", sourceLocation: sourceLocation)
    }

    /// Gives everything that shouldn't happen a chance to happen.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    // MARK: Connecting

    /// The app can show the tasks right after it has connected the scheduler.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func tasksAreThereWhenConnectingHasFinished() async throws {
        let backend = ControllableBackend()
        try await Self.makeScheduler(backend).register([Self.task()], as: Self.set, revision: 1)
        let scheduler = try Self.makeScheduler()
        try await scheduler.connect(to: backend)
        #expect(scheduler.isConnected)
        #expect(scheduler.occurrences(on: "2027-01-05").count == 1)
    }

    /// Nobody waits forever for data that doesn't come.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: EndOfConnecting.allCases)
    func connectingEndsWithoutData(end: EndOfConnecting) async throws {
        let backend = ControllableBackend("Patient/1")
        await backend.setOnline(false)
        let scheduler = try Self.makeScheduler()
        var hasFinished = false
        let connecting = Task {
            defer {
                hasFinished = true
            }
            try await scheduler.connect(to: backend)
        }
        await settle()
        #expect(!hasFinished)
        #expect(scheduler.user == "Patient/1")
        switch end {
        case .dataCannotBeRead: await backend.loseConnection()
        case .userSignsOut: scheduler.disconnect()
        case .nextUserSignsIn: try await scheduler.connect(to: ControllableBackend("Patient/2"))
        case .callerIsCancelled: connecting.cancel()
        }
        if end == .dataCannotBeRead {
            try await connecting.value
        } else {
            await #expect(throws: CancellationError.self) {
                try await connecting.value
            }
        }
        #expect(scheduler.isConnected == (end == .nextUserSignsIn))
        // The scheduler only goes on without the caller if the user is still signed in.
        await backend.setOnline(true)
        guard end == .dataCannotBeRead || end == .callerIsCancelled else {
            await settle()
            #expect(scheduler.user != "Patient/1")
            return
        }
        #expect(await scheduler.refresh())
        #expect(scheduler.isConnected)
    }

    /// The app registers the tasks of a user right after it has connected the scheduler. If they have signed out by then, the next user must not get them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func tasksOfAUserWhoSignsOutWhileConnectingAreNotForTheNextOne() async throws {
        let first = ControllableBackend("Patient/1")
        await first.setOnline(false)
        let scheduler = try Self.makeScheduler()
        let signIn = Task {
            try await scheduler.connect(to: first)
            _ = try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        }
        await settle()
        scheduler.disconnect()
        _ = await signIn.result
        try await scheduler.connect(to: ControllableBackend("Patient/2"))
        await settle()
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
    }

    // MARK: Switching users

    /// A write that was started for one user never ends up with another one (B8).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionOfTheFirstUserIsNeverWrittenForTheSecond() async throws {
        let first = ControllableBackend("Patient/1")
        let second = ControllableBackend("Patient/2")
        let scheduler = try Self.makeScheduler(first)
        try await scheduler.register([Self.task(), Self.task("other")], as: Self.set, revision: 1)
        let occurrences = scheduler.occurrences(on: "2027-01-05")
        let done = try #require(occurrences.first)
        let open = try #require(occurrences.last)
        try await scheduler.complete(done, result: Reference(reference: "Observation/1"))
        // The first call is held back by the backend, and the others wait for it.
        await first.hold()
        let heldCall = Task { try await scheduler.complete(open) }
        await eventually { await first.numberOfHeldCalls > 0 }
        let waitingCalls = [
            Task { try await scheduler.complete(open, result: Reference(reference: "Observation/2")).id },
            Task { try await scheduler.undoCompletion(of: done).description }
        ]
        await settle()
        try await scheduler.connect(to: second)
        try await scheduler.register([Self.task(), Self.task("other")], as: Self.set, revision: 1)
        try await scheduler.complete(try #require(scheduler.occurrence(done.id)))
        await first.release()
        for call in waitingCalls {
            await #expect(throws: FHIRScheduler.CompletionError.notConnected) {
                try await call.value
            }
        }
        _ = await heldCall.result
        await settle()
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.state) == [.done, .open])
        #expect(await second.saved.count == 3)
        for case .complete(let resource) in await second.saved.joined() {
            #expect(resource.for?.reference?.value?.string == "Patient/2")
            #expect(resource.output == nil)
        }
        // An occurrence that is still on the screen belongs to the first user.
        try await scheduler.connect(to: ControllableBackend("Patient/3"))
        #expect(scheduler.isConnected)
        await #expect(throws: FHIRScheduler.CompletionError.unknownOccurrence) {
            try await scheduler.complete(open)
        }
    }

    /// Both users have the same task at the same time, and a view still shows the first user's.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func occurrenceOfTheFirstUserDoesNotChangeTheSecondUsersData() async throws {
        let scheduler = try Self.makeScheduler(ControllableBackend("Patient/1"))
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        let second = ControllableBackend("Patient/2")
        try await scheduler.connect(to: second)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        await #expect(throws: FHIRScheduler.CompletionError.unknownOccurrence) {
            try await scheduler.complete(occurrence, result: Reference(reference: "Observation/1"))
        }
        try await scheduler.complete(try #require(scheduler.occurrences(on: "2027-01-05").first))
        await #expect(throws: FHIRScheduler.CompletionError.unknownOccurrence) {
            try await scheduler.undoCompletion(of: occurrence)
        }
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.state) == [.done])
        #expect(await second.saved.count == 2)
    }

    /// Swift treats both references as equal, but they are two users with their own data.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func referencesOfUsersAreComparedCharacterByCharacter() async throws {
        let scheduler = try Self.makeScheduler(ControllableBackend("Patient/caf\u{E9}"))
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        try await scheduler.connect(to: ControllableBackend("Patient/cafe\u{301}"))
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        await #expect(throws: FHIRScheduler.CompletionError.unknownOccurrence) {
            try await scheduler.complete(occurrence)
        }
    }

    /// The version that a completion points to hasn't arrived yet, so the user sees the text of another one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionPointsToTheVersionThatWasShownInstead() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let shown = try #require(scheduler.occurrences(on: "2027-01-05").first)
        var json = try LosslessJSONValue(encoding: TaskOccurrence.Completion(of: shown, by: "Patient/x", at: .now, in: .gmt, result: nil).resource)
        json["focus"]?["reference"] = .string("ServiceRequest/missing")
        await backend.load(json)
        await eventually { scheduler.occurrence(shown.id)?.state == .done }
        let done = try #require(scheduler.occurrence(shown.id))
        #expect(done.version?.id == shown.version?.id)
        try await scheduler.undoCompletion(of: done)
        let completion = try await scheduler.complete(done)
        #expect(completion.resource.focus?.serviceRequestID == shown.version?.id)
    }

    /// The user signs out while the first of two completions is being undone.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingStopsWhenTheUserSignsOut() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        for result in ["Observation/1", "Observation/2"] {
            try await scheduler.complete(occurrence, result: Reference(reference: FHIRPrimitive(FHIRString(result))))
        }
        let numberOfCalls = await backend.saved.count
        await backend.hold()
        let undo = Task { try await scheduler.undoCompletion(of: occurrence).count }
        await eventually { await backend.numberOfHeldCalls > 0 }
        scheduler.disconnect()
        await backend.release()
        await #expect(throws: FHIRScheduler.CompletionError.notConnected) {
            try await undo.value
        }
        #expect(await backend.saved.count == numberOfCalls + 1)
    }

    /// The only version that has a text has an id that nothing can refer to. The new completion has to point somewhere else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionNeverPointsToAnInvalidID() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let shown = try #require(scheduler.occurrences(on: "2027-01-05").first)
        let first = try await scheduler.complete(shown, result: Reference(reference: "Observation/1"))
        let other = ControllableBackend()
        try await scheduler.connect(to: other)
        var version = try LosslessJSONValue(encoding: try #require(shown.version).serviceRequest)
        version["id"] = .string("bad_id")
        await other.load(version)
        await other.load(try LosslessJSONValue(encoding: first.resource))
        await eventually { scheduler.occurrence(shown.id)?.state == .done }
        try await scheduler.complete(try #require(scheduler.occurrence(shown.id)), result: Reference(reference: "Observation/2"))
        #expect(scheduler.occurrence(shown.id)?.completions.count == 2)
    }

    /// A backend that never answers only affects its own user.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func hangingBackendDoesNotBlockTheNextUser() async throws {
        let first = ControllableBackend("Patient/1")
        let scheduler = try Self.makeScheduler(first)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        await first.hold()
        let calls = [
            Task { _ = try? await scheduler.complete(occurrence) },
            Task { _ = try? await scheduler.register([Self.task(title: "2")], as: Self.set, revision: 2) }
        ]
        await eventually { await first.numberOfHeldCalls == 2 }
        scheduler.disconnect()
        try await scheduler.connect(to: ControllableBackend("Patient/2"))
        #expect(try await scheduler.register([Self.task()], as: Self.set, revision: 1) == .done)
        #expect(await scheduler.refresh())
        try await scheduler.complete(try #require(scheduler.occurrences(on: "2027-01-05").first))
        await first.release()
        for call in calls {
            await call.value
        }
        await settle()
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["Title"])
    }

    /// The answers for the first user arrive after they have signed out.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func lateAnswerDoesNotShowTheFirstUsersData() async throws {
        // The snapshots of the first backend have higher numbers, so the numbers alone don't help.
        let first = ControllableBackend("Patient/1", generation: 100)
        let scheduler = try Self.makeScheduler(first)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        try await scheduler.register([Self.task(title: "Changed")], as: Self.set, revision: 1)
        #expect(!scheduler.issues.isEmpty)
        await first.hold()
        let refresh = Task { await scheduler.refresh() }
        await eventually { await first.numberOfHeldCalls > 0 }
        scheduler.startConnecting(to: ControllableBackend("Patient/2"))
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
        #expect(scheduler.issues.isEmpty)
        await eventually { scheduler.isConnected }
        await first.release()
        #expect(await !refresh.value)
        await settle()
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
    }

    /// Task sets can belong to the user, such as the tasks of their study (assumption A22).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func signingOutForgetsTheTaskSets() async throws {
        let first = ControllableBackend("Patient/1")
        let scheduler = try Self.makeScheduler(first)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        await first.setOnline(false)
        #expect(try await scheduler.register([Self.task("waiting")], as: "https://example.org/waiting", revision: 1) == .waiting)
        scheduler.disconnect()
        await eventually { first.numberOfOpenStreams.withLock { $0 } == 0 }
        let second = ControllableBackend("Patient/2")
        try await scheduler.connect(to: second)
        #expect(scheduler.isConnected)
        // The finished task set would run again after a refusal.
        await second.refuse([.void(serviceRequest: "x", revision: FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: 1), change: UUID().uuidString)])
        await settle()
        #expect(await scheduler.refresh())
        #expect(await second.saved.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func callsThatAreOvertakenAreCancelled() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        await backend.hold()
        let first = Task { try await scheduler.register([Self.task(title: "1")], as: Self.set, revision: 1) }
        await eventually { await backend.numberOfHeldCalls > 0 }
        let second = Task { try await scheduler.register([Self.task(title: "2")], as: Self.set, revision: 2) }
        await settle()
        await backend.release()
        #expect(try await first.value == .cancelled)
        #expect(try await second.value == .done)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["2"])
        #expect(await backend.saved.count == 1)

        await backend.hold()
        let third = Task { try await scheduler.register([Self.task(title: "3")], as: Self.set, revision: 3) }
        await eventually { await backend.numberOfHeldCalls > 0 }
        scheduler.disconnect()
        await backend.release()
        #expect(try await third.value == .cancelled)
        #expect(await backend.saved.count == 1)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nothingIsWrittenBeforeTheStoredDataIsKnown() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        await backend.setOnline(false)
        scheduler.startConnecting(to: backend)
        await #expect(throws: FHIRScheduler.CompletionError.notConnected) {
            try await scheduler.complete(occurrence)
        }
        await #expect(throws: FHIRScheduler.CompletionError.notConnected) {
            try await scheduler.undoCompletion(of: occurrence)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func schedulerThatIsNotUsedAnyMoreIsReleased() async throws {
        let backend = ControllableBackend()
        weak var released: FHIRScheduler?
        do {
            let scheduler = try Self.makeScheduler(backend)
            released = scheduler
            try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        }
        await eventually { released == nil }
        await eventually { backend.numberOfOpenStreams.withLock { $0 } == 0 }
    }

    // MARK: Failures

    /// A device can be locked when the system starts the app, and a request can fail. The scheduler tries again by itself.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func triesAgainUntilTheBackendAnswers() async throws {
        let backend = ControllableBackend()
        await backend.setOnline(false)
        let scheduler = try Self.makeScheduler(backend)
        #expect(try await scheduler.register([Self.task()], as: Self.set, revision: 1) == .waiting)
        await backend.loseConnection()
        await eventually { scheduler.issues == [.disconnected(reason: "Lost")] }
        #expect(!scheduler.isConnected)
        await eventually { await backend.numberOfCatchUps > 3 }
        await backend.setOnline(true)
        await eventually { scheduler.occurrences(on: "2027-01-05").count == 1 }
        // The connection works again, so the issue is gone.
        #expect(scheduler.issues.isEmpty)
        // There is nothing left to try again.
        await settle()
        let numberOfCatchUps = await backend.numberOfCatchUps
        await settle()
        #expect(await backend.numberOfCatchUps == numberOfCatchUps)
    }

    /// Tasks can still be stored on the device when the connection is lost. The scheduler has to connect again anyway.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func connectsAgainIfTheConnectionIsLostWhileATaskIsStored() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        #expect(await scheduler.refresh())
        await backend.hold(onlySaves: true)
        let registration = Task { try await scheduler.register([Self.task()], as: Self.set, revision: 1) }
        await eventually { await backend.numberOfHeldCalls == 1 }
        let numberOfCatchUps = await backend.numberOfCatchUps
        await backend.loseConnection()
        await eventually { !scheduler.issues.isEmpty }
        await backend.release()
        #expect(try await registration.value == .done)
        await eventually { await backend.numberOfCatchUps > numberOfCatchUps }
    }

    /// The connection can be lost again before the scheduler has read the answer of the server.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func connectsAgainIfTheConnectionIsLostWhileItCatchesUp() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        await backend.hold()
        let refresh = Task { await scheduler.refresh() }
        await eventually { await backend.numberOfHeldCalls == 1 }
        await backend.loseConnection()
        await eventually { !scheduler.issues.isEmpty }
        await backend.release()
        #expect(await refresh.value)
        await eventually { await backend.numberOfCatchUps > 1 }
        // Now it is restored, so there is nothing left to try again. This can take a moment on a busy machine.
        await eventually {
            let numberOfCatchUps = await backend.numberOfCatchUps
            await settle()
            return await backend.numberOfCatchUps == numberOfCatchUps
        }
    }

    /// An answer for the last user must not make the scheduler forget that the next one has lost their connection.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func lateAnswerForTheLastUserDoesNotStopTheNextOneFromConnectingAgain() async throws {
        let (first, second) = (ControllableBackend("Patient/1"), ControllableBackend("Patient/2"))
        let scheduler = try Self.makeScheduler()
        try await scheduler.connect(to: first)
        await first.hold()
        let refresh = Task { await scheduler.refresh() }
        await eventually { await first.numberOfHeldCalls == 1 }
        try await scheduler.connect(to: second)
        await second.hold(onlySaves: true)
        let registration = Task { try await scheduler.register([Self.task()], as: Self.set, revision: 1) }
        await eventually { await second.numberOfHeldCalls == 1 }
        let numberOfCatchUps = await second.numberOfCatchUps
        await second.loseConnection()
        await eventually { !scheduler.issues.isEmpty }
        await first.release()
        // The refresh was for the first user.
        #expect(await !refresh.value)
        #expect(await second.numberOfCatchUps == numberOfCatchUps)
        await second.release()
        #expect(try await registration.value == .done)
        await eventually { await second.numberOfCatchUps > numberOfCatchUps }
    }

    /// If a completion and its undo are both refused, the app hears of both. The undo must not make the completion look as if it was stored.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusalsOfTheSameCompletionAreAllReported() async throws {
        let (stream, updates) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let scheduler = try Self.makeScheduler(retryDelay: .seconds(100))
        scheduler.startConnecting(to: UnreachableBackend(stream: stream))
        let completion = FHIRScheduler.Change.complete(try BackendContract.completion("c"))
        let undo = FHIRScheduler.Change.undo(task: "c", at: "2027-01-05T10:00:00+01:00")
        var store = ResourceStore()
        try store.apply([completion])
        try store.apply([undo])
        updates.yield(.refused([completion], reason: "1"))
        updates.yield(.snapshot(store.snapshot(generation: 1, unconfirmed: ["Task/c"])))
        await eventually { scheduler.isConnected }
        #expect(scheduler.issues.isEmpty)
        updates.yield(.refused([undo], reason: "2"))
        updates.yield(.snapshot(ResourceStore().snapshot(generation: 2)))
        await eventually { scheduler.issues == [.refused([completion], reason: "1"), .refused([undo], reason: "2")] }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func connectsLaterEvenIfNothingIsRegistered() async throws {
        let backend = ControllableBackend()
        await backend.setOnline(false)
        let scheduler = try Self.makeScheduler()
        scheduler.startConnecting(to: backend)
        await settle()
        await backend.loseConnection()
        await eventually { !scheduler.issues.isEmpty }
        await backend.setOnline(true)
        await eventually { scheduler.isConnected && scheduler.issues.isEmpty }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskSetThatCannotBeStoredIsThrownAndTriedAgain() async throws {
        let backend = ControllableBackend()
        await backend.setFailsToSave { _ in true }
        let scheduler = try Self.makeScheduler(backend)
        await #expect(throws: ControllableBackend.Failure.self) {
            try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        }
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
        await backend.setFailsToSave { _ in false }
        await eventually { scheduler.occurrences(on: "2027-01-05").count == 1 }
    }

    /// This backend sends a snapshot whenever it catches up. That must not make the scheduler try again without a pause.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func waitsBeforeTryingAgain() async throws {
        let backend = ControllableBackend()
        await backend.setFailsToSave { _ in true }
        let scheduler = try Self.makeScheduler(backend, retryDelay: .seconds(100))
        _ = try? await scheduler.register([Self.task()], as: Self.set, revision: 1)
        await backend.loseConnection()
        await backend.publish()
        await settle()
        #expect(await backend.numberOfCatchUps == 1)
        // The app can still try again at any time.
        await backend.setFailsToSave { _ in false }
        #expect(await scheduler.refresh())
        #expect(scheduler.occurrences(on: "2027-01-05").count == 1)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func retryDelayGrows() {
        let environment = FHIRScheduler.Environment()
        #expect((0..<8).map(environment.retryDelay) == [5, 10, 20, 40, 80, 160, 320, 320].map { .seconds($0) })
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskSetThatCannotBeStoredDoesNotBlockOthers() async throws {
        let backend = ControllableBackend()
        await backend.setFailsToSave { changes in
            changes.contains { $0.taskSet == "https://example.org/broken" }
        }
        let scheduler = try Self.makeScheduler(backend, retryDelay: .seconds(100))
        await #expect(throws: ControllableBackend.Failure.self) {
            try await scheduler.register([Self.task("broken")], as: "https://example.org/broken", revision: 1)
        }
        #expect(try await scheduler.register([Self.task()], as: Self.set, revision: 1) == .done)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.id.task.value) == ["bp"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionThatCannotBeStoredIsThrown() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        await backend.setFailsToSave { _ in true }
        await #expect(throws: ControllableBackend.Failure.self) {
            try await scheduler.complete(occurrence)
        }
        #expect(scheduler.occurrence(occurrence.id)?.state == .open)
        // The next call isn't blocked by the one that failed.
        await backend.setFailsToSave { _ in false }
        try await scheduler.complete(occurrence)
        #expect(scheduler.occurrence(occurrence.id)?.state == .done)
    }

    /// A view that disappears cancels its tasks. The registration goes on.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func cancelledCallerDoesNotCancelTheRegistration() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend, retryDelay: .seconds(100))
        await backend.hold()
        let caller = Task { try await scheduler.register([Self.task()], as: Self.set, revision: 1) }
        await eventually { await backend.numberOfHeldCalls > 0 }
        caller.cancel()
        await backend.release()
        _ = await caller.result
        #expect(scheduler.occurrences(on: "2027-01-05").count == 1)
    }

    // MARK: Waiting task sets

    /// A task set that is registered while another one is being stored needs its own look at the server (R11).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func everyRegistrationCatchesUpItself() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend, retryDelay: .seconds(100))
        await backend.hold(onlySaves: true)
        let first = Task { try await scheduler.register([Self.task("a"), Self.task("b")], as: Self.set, revision: 1) }
        await eventually { await backend.numberOfHeldCalls > 0 }
        // The first call is storing its tasks. The connection to the server is lost, and the app registers another set.
        await backend.setOnline(false)
        let second = Task { try await scheduler.register([Self.task("c")], as: "https://example.org/other", revision: 1) }
        await settle()
        await backend.release()
        #expect(try await first.value == .done)
        #expect(try await second.value == .waiting)
        #expect(await backend.saved.count == 2)
    }

    /// The server never allows the end of the first run. The second one must not end the old tasks with another date instead.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextRunWaitsIfTheServerNeverAllowsTheEndOfTheLastOne() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend, now: "2027-01-05T09:00:00Z")
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        await backend.setRefuses { changes in
            changes.contains {
                if case .void(_, let revision, _) = $0 { revision.revision == nil } else { false }
            }
        }
        _ = try await scheduler.end(Self.set, run: 1, on: "2027-01-05")
        #expect(try await scheduler.register([Self.task(title: "2")], as: Self.set, revision: 1, run: 2) == .waiting)
        await eventually { !scheduler.issues.isEmpty }
        await settle()
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["Title"])
        // It doesn't try again and again. Another task set isn't affected.
        let numberOfCatchUps = await backend.numberOfCatchUps
        await backend.publish()
        await settle()
        #expect(await backend.numberOfCatchUps == numberOfCatchUps)
        #expect(try await scheduler.register([Self.task("other")], as: "https://example.org/other", revision: 1) == .done)
        #expect(try await scheduler.register([Self.task(title: "2")], as: Self.set, revision: 1, run: 2) == .waiting)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == ["Title", "Title"])
        // Another device, which the server allows to do so, ends the first run. Now nothing is in the way of the second one.
        let version = try #require(scheduler.occurrences(on: "2027-01-05").first { $0.id.task.value == "bp" }?.version)
        await backend.setRefuses { _ in false }
        _ = try await backend.save([.void(serviceRequest: version.id, revision: FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: nil), change: UUID().uuidString)])
        #expect(await scheduler.refresh())
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title.text).sorted() == ["2", "Title"])
    }

    /// Ending a whole run isn't the same change as removing a task, even if both end the same version.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedRemovalDoesNotKeepARunFromEnding() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        await backend.setRefuses { changes in
            changes.contains {
                if case .void(_, let revision, _) = $0 { revision.revision != nil } else { false }
            }
        }
        try await scheduler.register([], as: Self.set, revision: 2)
        await eventually { !scheduler.issues.isEmpty }
        #expect(scheduler.occurrences(on: "2027-01-05").count == 1)
        #expect(try await scheduler.end(Self.set, run: 1, on: "2027-01-05") == .done)
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
    }

    /// The first call runs again before the second one, but its changes were made already.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func callsThatOverlapSayThatTheyAreDone() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        for run in 2..<12 {
            await backend.hold()
            async let end = scheduler.end(Self.set, run: run - 1, on: "2027-01-05")
            async let start = scheduler.register([Self.task()], as: Self.set, revision: 1, run: run)
            await eventually { await backend.numberOfHeldCalls > 0 }
            await backend.release()
            #expect(try await [end, start] == [.done, .done])
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endingARunKeepsTheRegistrationOfTheNextOne() async throws {
        let backend = ControllableBackend()
        await backend.setOnline(false)
        let scheduler = try Self.makeScheduler(backend, retryDelay: .seconds(100))
        #expect(try await scheduler.register([Self.task()], as: Self.set, revision: 1, run: 2) == .waiting)
        #expect(try await scheduler.end(Self.set, run: 1, on: "2027-01-05") == .waiting)
        await backend.setOnline(true)
        #expect(await scheduler.refresh())
        #expect(scheduler.occurrences(on: "2027-01-05").count == 1)
    }

    /// After a refusal, everything that the app did with the task set runs again, in the same order.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusalRunsAllOperationsOfTheSetAgain() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.end(Self.set, run: 1, on: "2027-01-03")
        try await scheduler.register([Self.task()], as: Self.set, revision: 1, run: 2)
        #expect(await backend.saved.count == 1)
        // A version of the first run arrives late, and changes of this device are refused at the same time.
        let id = RegistrationPlanner.versionID(
            subject: "Patient/x",
            task: TaskIdentifier(system: scheduler.identifierSystem, value: "late"),
            revision: FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: 1)
        )
        let planner = RegistrationPlanner(subject: "Patient/x", identifierSystem: scheduler.identifierSystem, today: "2027-01-01", now: "2027-01-01T08:00:00Z")
        let plan = planner.plan(registering: [Self.task("late")], as: FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: 1), in: SchedulerState())
        var store = ResourceStore()
        try store.apply(try #require(plan.units.first))
        await backend.load(try #require(store.json(of: "ServiceRequest/\(id)")))
        await backend.refuse([.void(serviceRequest: "x", revision: FHIRScheduler.TaskSetRevision(set: Self.set, run: 2, revision: 1), change: UUID().uuidString)])
        await eventually { scheduler.occurrences(in: "2027-01-01"..."2027-01-05").map(\.id.task.value) == ["late", "late", "bp"] }
        #expect(scheduler.occurrences(in: "2027-01-01"..."2027-01-05").map(\.date) == ["2027-01-01", "2027-01-02", "2027-01-05"])
    }

    // MARK: Completions

    /// References don't need an address. Two different ones without it are two results.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resultsThatOnlyHaveAnIdentifier() async throws {
        let scheduler = try Self.makeScheduler(OnDeviceSchedulerBackend(persistence: .inMemory))
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        let results = ["1", "2"].map { TaskIdentifier(system: "https://example.org/results", value: $0) }.map { Reference(identifier: $0.fhirIdentifier) }
        for result in results + results {
            try await scheduler.complete(occurrence, result: result)
        }
        #expect(scheduler.occurrence(occurrence.id)?.completions.flatMap(\.results).count == 2)
        // An address without a value, for example because it is only said to be missing, doesn't make two results equal either.
        let withoutValue = ["3", "4"].map { TaskIdentifier(system: "https://example.org/results", value: $0) }.map {
            Reference(identifier: $0.fhirIdentifier, reference: FHIRPrimitive(nil, id: "x"))
        }
        for result in withoutValue {
            try await scheduler.complete(occurrence, result: result)
        }
        #expect(scheduler.occurrence(occurrence.id)?.completions.flatMap(\.results).count == 4)
        #expect(try await Set(scheduler.undoCompletion(of: occurrence)) == Set(results + withoutValue))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [("cancelled", TaskOccurrence.State.skipped), ("failed", .failed)])
    func occurrenceThatAServerClosedCanBeCompleted(status: String, state: TaskOccurrence.State) async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        let json = #"""
        {
            "resourceType": "Task", "id": "server", "status": "\#(status)", "intent": "order", "for": {"reference": "Patient/x"},
            "extension": [{"url": "\#(SchedulerFormat.occurrenceURL)", "extension": [{"url": "date", "valueDate": "2027-01-05"}]}],
            "focus": {"reference": "ServiceRequest/x", "identifier": {"system": "https://example.org/tasks", "value": "bp"}},
            "authoredOn": "2027-01-05T08:00:00Z", "lastModified": "2027-01-05T08:00:00Z"
        }
        """#
        await backend.load(try LosslessJSONValue(parsing: Data(json.utf8)))
        await eventually { scheduler.occurrence(occurrence.id)?.state == state }
        try await scheduler.complete(occurrence)
        #expect(scheduler.occurrence(occurrence.id)?.state == .done)
        #expect(scheduler.occurrence(occurrence.id)?.isOpenIfUndone == false)
        try await scheduler.undoCompletion(of: occurrence)
        #expect(scheduler.occurrence(occurrence.id)?.state == state)
    }

    /// The user undoes a completion while the app is still storing another one with a result. The result must not get lost.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingDependsOnTheCurrentState() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-05").first)
        try await scheduler.complete(occurrence)
        let shown = try #require(scheduler.occurrence(occurrence.id))
        await backend.hold(onlySaves: true)
        async let result = scheduler.complete(shown, result: Reference(reference: "Observation/1"))
        await eventually { await backend.numberOfHeldCalls == 1 }
        async let undone = scheduler.undoCompletion(of: shown) { $0.completions.allSatisfy(\.results.isEmpty) }
        await settle()
        await backend.release()
        _ = try await result
        #expect(try await undone.isEmpty)
        #expect(scheduler.occurrence(occurrence.id)?.completions.count == 2)
    }

    /// A refused completion that is stored anyway is no problem.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedCompletionThatIsStoredIsIgnored() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        try await scheduler.register([Self.task()], as: Self.set, revision: 1)
        let completion = try await scheduler.complete(try #require(scheduler.occurrences(on: "2027-01-05").first))
        await backend.refuse([.complete(completion.resource)])
        await backend.publish()
        await settle()
        #expect(scheduler.issues.isEmpty)
    }

    /// The local date decides, not the one in UTC.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        ("Pacific/Kiritimati", "2027-01-05", "2027-01-05T10:00:00+14:00"),
        ("America/Los_Angeles", "2027-01-04", "2027-01-04T12:00:00-08:00")
    ])
    func timeZoneOfTheDevice(timeZone: String, today: String, authoredOn: String) async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend, now: "2027-01-04T20:00:00Z", timeZone: timeZone)
        try await scheduler.register([Self.task(policy: .sameDay)], as: Self.set, revision: 1)
        let occurrences = scheduler.occurrences(in: "2027-01-01"..."2027-01-06")
        let occurrence = try #require(occurrences.first)
        #expect(occurrence.date.description == today)
        #expect(occurrence.version?.serviceRequest.authoredOn?.value?.description == authoredOn)
        try await scheduler.complete(occurrence)
        await #expect(throws: FHIRScheduler.CompletionError.notAllowedNow) {
            try await scheduler.complete(occurrences[1])
        }
        try await scheduler.undoCompletion(of: occurrence)
        guard case .undo(_, let time) = await backend.saved.last?.first else {
            Issue.record("The completion wasn't undone.")
            return
        }
        #expect(time.description == authoredOn)
    }
}
