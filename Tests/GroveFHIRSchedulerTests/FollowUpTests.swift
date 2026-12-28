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
import struct ModelsR4.CodeableConcept
import Testing


/// Tests tasks that follow other tasks, and skipping, as an app sees them.
///
/// The rules for the dates are in the shared cases (`OccurrenceCaseTests`) and in `FollowUpSimulationTests`.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct FollowUpTests {
    /// A scheduler with an ECG that is due every 5 days after the last one, and a survey 3 days after a walking test.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class Device {
        static let set = "https://example.org/my-app/task-sets/main"

        let clock: FHIRSchedulerTests.Clock
        let scheduler: FHIRScheduler

        /// The tasks in January 2027, such as "ecg 11 open".
        var tasks: [String] {
            scheduler.occurrences(in: "2027-01-01"..."2027-01-31").map { "\($0.id.task.value) \($0.date.day) \($0.state)" }
        }

        init(_ now: String = "2027-01-04T10:00:00Z") async throws {
            let clock = try FHIRSchedulerTests.Clock(now)
            self.clock = clock
            scheduler = FHIRScheduler(
                identifierSystem: "https://example.org/my-app/tasks",
                backend: OnDeviceSchedulerBackend(persistence: .inMemory),
                environment: FHIRScheduler.Environment(now: { clock.now }, timeZone: { clock.timeZone })
            )
        }

        func register(_ tasks: TaskDefinition..., revision: Int = 1) async throws {
            try await scheduler.register(tasks, as: Self.set, revision: revision)
        }

        func occurrence(_ task: String, _ day: Int) throws -> TaskOccurrence {
            try #require(scheduler.occurrences(on: LocalDate(year: 2027, month: 1, day: day) ?? "2027-01-01").first { $0.id.task.value == task })
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func ecg(days: Int = 5, policy: TaskDefinition.CompletionPolicy = .anytime) -> [TaskDefinition] {
        [
            TaskDefinition(id: "first", title: "First ECG", schedule: .once(on: "2027-01-04"), completionPolicy: policy),
            TaskDefinition(
                id: "ecg",
                title: "ECG",
                schedule: .once(at: "12:00", starting: .after([.init(task: "first", days: days), .init(task: "ecg", days: days)])),
                completionPolicy: policy
            )
        ]
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpAppearsAndDisappears() async throws {
        let device = try await Device()
        let ecg = Self.ecg()
        try await device.register(ecg[0], ecg[1])
        #expect(device.tasks == ["first 4 open"])
        try await device.scheduler.complete(device.occurrence("first", 4))
        #expect(device.tasks == ["first 4 done", "ecg 9 open"])
        try await device.scheduler.undoCompletion(of: device.occurrence("first", 4))
        #expect(device.tasks == ["first 4 open"])

        try await device.scheduler.complete(device.occurrence("first", 4))
        device.clock.now += 6 * 86_400
        try await device.scheduler.complete(device.occurrence("ecg", 9))
        #expect(device.tasks == ["first 4 done", "ecg 9 done", "ecg 15 open"])
        // One that is done stays, also if the first one is undone.
        try await device.scheduler.undoCompletion(of: device.occurrence("first", 4))
        #expect(device.tasks == ["first 4 open", "ecg 9 done", "ecg 15 open"])
        #expect(try device.occurrence("ecg", 9).title == "ECG")
        #expect(device.scheduler.issues.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func skipping() async throws {
        let device = try await Device()
        // The policy only limits when the user can do a task.
        let ecg = Self.ecg(policy: .during)
        try await device.register(ecg[0], ecg[1])
        let reason = CodeableConcept(text: "No Apple Watch")
        let first = try device.occurrence("first", 4)
        try await device.scheduler.skip(first, reason: reason)
        #expect(device.tasks == ["first 4 skipped", "ecg 9 open"])
        #expect(try device.occurrence("first", 4).statusReason == reason)
        #expect(try device.occurrence("first", 4).completions.isEmpty)
        // It is skipped already, so nothing is written.
        try await device.scheduler.skip(first, reason: nil)
        #expect(try device.occurrence("first", 4).skips.count == 1)

        // The user can still do it. The follow-up counts from when they skipped it, so it doesn't move.
        device.clock.now += 3600
        try await device.scheduler.complete(first)
        #expect(device.tasks == ["first 4 done", "ecg 9 open"])
        // Skipping something that is done has no effect.
        try await device.scheduler.skip(first)
        #expect(try device.occurrence("first", 4).skips.count == 1)
        try await device.scheduler.undoCompletion(of: first)
        #expect(device.tasks == ["first 4 skipped", "ecg 9 open"])
        try await device.scheduler.undoSkipping(first)
        #expect(device.tasks == ["first 4 open"])
        #expect(try device.occurrence("first", 4).statusReason == nil)
        try await device.scheduler.undoSkipping(first)
        #expect(device.scheduler.issues.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func skippedOccurrenceOfATaskThatHasMovedCanBeUndone() async throws {
        let device = try await Device()
        try await device.register(TaskDefinition(id: "walk", title: "Walk", schedule: .once(on: "2027-01-10")))
        try await device.scheduler.skip(device.occurrence("walk", 10))
        try await device.register(TaskDefinition(id: "walk", title: "Walk 2", schedule: .once(on: "2027-01-12")), revision: 2)
        #expect(device.tasks == ["walk 10 skipped", "walk 12 open"])
        #expect(try device.occurrence("walk", 10).title == "Walk")
        try await device.scheduler.undoSkipping(device.occurrence("walk", 10))
        #expect(device.tasks == ["walk 12 open"])
    }

    /// The user still sees the occurrence, for example because they are choosing a reason, but the task doesn't have it any more.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func occurrenceThatHasDisappearedIsNotSkipped() async throws {
        let device = try await Device()
        let ecg = Self.ecg()
        try await device.register(ecg[0], ecg[1])
        try await device.scheduler.complete(device.occurrence("first", 4))
        let shown = try device.occurrence("ecg", 9)
        try await device.scheduler.undoCompletion(of: device.occurrence("first", 4))
        device.clock.now += 86_400
        try await device.scheduler.complete(device.occurrence("first", 4))
        try await device.scheduler.skip(shown)
        #expect(device.tasks == ["first 4 done", "ecg 10 open"])
        // What the user has really done is kept.
        try await device.scheduler.complete(shown)
        #expect(device.tasks == ["first 4 done", "ecg 9 done", "ecg 10 open"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func skippingNeedsTheRightUser() async throws {
        let device = try await Device()
        try await device.register(Self.ecg()[0])
        let occurrence = try device.occurrence("first", 4)
        device.scheduler.disconnect()
        await #expect(throws: FHIRScheduler.CompletionError.notConnected) {
            try await device.scheduler.skip(occurrence)
        }
        await #expect(throws: FHIRScheduler.CompletionError.notConnected) {
            try await device.scheduler.undoSkipping(occurrence)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func versionHasTheTriggers() async throws {
        let device = try await Device()
        let ecg = Self.ecg()
        try await device.register(ecg[0], ecg[1])
        try await device.scheduler.complete(device.occurrence("first", 4))
        let system = "https://example.org/my-app/tasks"
        let version = try #require(device.occurrence("ecg", 9).version)
        #expect(version.schedule.start == .after([.init(task: "first", system: system, days: 5), .init(task: "ecg", system: system, days: 5)]))
        #expect(version.schedule.end == .never)
        #expect(version.schedule.times == ["12:00"])
    }

    // MARK: Definitions

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func invalidDefinitions() throws {
        func problem(_ schedule: TaskSchedule) -> String? {
            do {
                try TaskDefinition(id: "x", title: "x", schedule: schedule).validate()
                return nil
            } catch {
                return error.description
            }
        }
        let after = TaskSchedule.Start.after("y", days: 3)
        #expect(problem(.once(at: "09:00", starting: after)) == nil)
        #expect(problem(.once(starting: .after("x", days: 1))) == nil)
        #expect(problem(.once(starting: .after("y", days: 0))) == nil)
        #expect(problem(TaskSchedule(rhythm: .once, start: after, end: .on("2027-12-31"))) == nil)
        let invalid: [(TaskSchedule, String)] = [
            (.once(starting: .after("x", days: 0)), "itself"),
            (.once(starting: .after([])), "at least one"),
            (.once(starting: .after([.init(task: "y", days: 1), .init(task: "y", days: 2)])), "twice"),
            (.once(starting: .after("a b", days: 1)), "ASCII"),
            (.once(starting: .after("y", days: -1)), "-1 days"),
            (.once(starting: .after("y", days: 3_000_000_000)), "3000000000 days"),
            (.daily(starting: after), "due once"),
            (TaskSchedule(rhythm: .once, start: after, end: .after(occurrences: 3)), "number of occurrences"),
            (TaskSchedule(rhythm: .once, times: ["09:00", "10:00"], start: after), "one time"),
            (TaskSchedule(rhythm: .once, duration: .seconds(60), start: after), "whole day")
        ]
        for (schedule, text) in invalid {
            #expect(problem(schedule)?.contains(text) == true, "\(schedule): \(problem(schedule) ?? "valid")")
        }
    }
}
