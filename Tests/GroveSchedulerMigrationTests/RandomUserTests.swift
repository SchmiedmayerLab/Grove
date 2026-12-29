//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRScheduler
@_spi(APISupport) @_spi(TestingSupport) @testable import GroveScheduler
@testable import GroveSchedulerMigration
import SwiftData
import Testing


/// Tests "Tasks that follow others" in `docs/fhir-scheduler/migration.md` with random users. Everything that they have done is known.
///
/// The old scheduler deletes many of their completions. The migration has to restore some of them, and must never make one up.
@Suite(.serialized, .timeLimit(.minutes(5)))
@MainActor
struct RandomUserTests {
    /// What the ECG follows, besides itself.
    enum Walk: CaseIterable {
        case afterCheckIn
        case afterCheckInAndItself
        case afterCheckInAndECG
        case once
        case daily
        case dailyForTheWholeDay

        /// The ids of the tasks that the walk follows.
        var triggers: [String] {
            switch self {
            case .afterCheckIn: ["check-in"]
            case .afterCheckInAndItself: ["check-in", "walk"]
            case .afterCheckInAndECG: ["check-in", "ecg"]
            case .once, .daily, .dailyForTheWholeDay: []
            }
        }

        /// The first schedule of the walk in the old scheduler, or `nil` if it follows others.
        ///
        /// - Parameters:
        ///   - firstDay: The first day of a walk that is due every day, relative to today.
        ///   - day: The day of a walk that is due once.
        @available(iOS 18, macOS 15, watchOS 11, *)
        @MainActor
        func oldSchedule(since firstDay: Int, on day: Int) throws -> GroveScheduler::Schedule? {
            switch self {
            case .afterCheckIn, .afterCheckInAndItself, .afterCheckInAndECG: nil
            case .once: .once(at: Device.date(day, hour: 12))
            case .daily: .daily(hour: 12, minute: 0, startingAt: Device.date(firstDay))
            case .dailyForTheWholeDay: try Device.wholeDays(startingOn: firstDay, every: 1)
            }
        }

        /// The schedule of the walk in the new scheduler.
        ///
        /// - Parameters:
        ///   - date: The date of a walk that is due once.
        ///   - days: The number of days after the tasks that it follows.
        @available(iOS 18, macOS 15, watchOS 11, *)
        func newSchedule(on date: LocalDate, days: Int) -> TaskSchedule {
            switch self {
            case .afterCheckIn, .afterCheckInAndItself, .afterCheckInAndECG:
                .once(at: "12:00", starting: .after(triggers.map { .init(task: $0, days: days) }))
            case .once: .once(on: date, at: "12:00")
            case .daily: .daily(at: "12:00")
            case .dailyForTheWholeDay: .daily()
            }
        }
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

    /// A user with a check-in every day, a walk, and an ECG that follows the walk and itself.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class User {
        let device: Device
        /// The new definitions of the tasks, the ECG last.
        let tasks: [TaskDefinition]
        /// The numbers of days from one task to another, by the ids of both.
        private let days: [String: [String: Int]]
        /// When the user has done ECGs.
        private(set) var ecgs: [Date] = []
        private var numberOfTexts = 0
        private var generator: Generator

        init(_ walk: Walk, device: Device, seed: UInt64) throws {
            var generator = Generator(state: seed)
            let walkDays = Int.random(in: 1...4, using: &generator)
            let ecgDays = Int.random(in: 2...6, using: &generator)
            let firstDay = Int.random(in: -30 ... -10, using: &generator)
            let walkDay = firstDay + Int.random(in: 1...8, using: &generator)
            self.device = device
            self.generator = generator
            self.days = ["walk": Dictionary(uniqueKeysWithValues: walk.triggers.map { ($0, walkDays) }), "ecg": ["walk": ecgDays, "ecg": ecgDays]]
            self.tasks = [
                TaskDefinition("check-in", .daily(at: "10:00")),
                TaskDefinition("walk", walk.newSchedule(on: device.today.adding(days: walkDay), days: walkDays)),
                TaskDefinition("ecg", .once(at: "12:00", starting: .after(["walk", "ecg"].map { .init(task: $0, days: ecgDays) })))
            ]
            try update("check-in", .daily(hour: 10, minute: 0, startingAt: Device.date(firstDay)), at: Device.date(firstDay))
            if let schedule = try walk.oldSchedule(since: firstDay, on: walkDay) {
                try update("walk", schedule, at: Device.date(firstDay))
            }
            for day in firstDay ..< 0 {
                // Whatever happens within a minute counts as the same moment, so everything is at least 2 minutes apart.
                let minutes = (0..<4).map { 360 * $0 + Int.random(in: 0..<358, using: &self.generator) }
                for minute in minutes where Bool.random(using: &self.generator) {
                    try act(on: day, at: Device.date(day).addingTimeInterval(TimeInterval(minute * 60)))
                }
            }
            try device.old.context.save()
        }

        /// Does one of the tasks, or changes the text of one.
        private func act(on day: Int, at date: Date) throws {
            let id = ["check-in", "walk", "walk", "ecg", "ecg"].randomElement(using: &generator) ?? "ecg"
            guard let task = try latestVersion(of: id), task.effectiveFrom < date else {
                return
            }
            guard Int.random(in: 0..<4, using: &generator) > 0 else {
                numberOfTexts += 1
                try update(id, task.schedule, at: date)
                return
            }
            let range = task.schedule.recurrence == nil ? .distantPast ..< .distantFuture : Device.date(day)..<Device.date(day + 1)
            guard let event = try device.old.queryEvents(for: task, in: range).first(where: { !$0.isCompleted }) else {
                return
            }
            let outcome = try event.complete(ignoreCompletionPolicy: true)
            outcome.setValue(forKey: \.completionDate, to: date)
            if id == "ecg" {
                ecgs.append(date)
            }
            // This is what `StudyManager` does when it notices the outcome. It creates the next events one after another.
            for (index, (followUp, triggers)) in days.shuffled(using: &generator).enumerated() {
                if let days = triggers[id] {
                    try update(followUp, .once(at: Device.date(day + days, hour: 12)), at: date.addingTimeInterval(TimeInterval(index + 1) / 100))
                }
            }
        }

        private func latestVersion(of id: String) throws -> GroveScheduler::Task? {
            try device.old.context.fetch(FetchDescriptor(predicate: #Predicate<GroveScheduler::Task> { $0.id == id && $0.nextVersion == nil })).first
        }

        private func update(_ id: String, _ schedule: GroveScheduler::Schedule, at date: Date) throws {
            try device.old.createOrUpdateTask(
                id: id,
                title: "Title \(numberOfTexts)",
                instructions: "Instructions",
                schedule: schedule,
                effectiveFrom: date,
                shadowedOutcomesHandling: .delete
            )
        }
    }

    /// - Parameter movesLater: Whether the ECG only moves after the other tasks have moved and were deleted.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Walk.allCases, [false, true])
    func nothingIsMadeUp(walk: Walk, movesLater: Bool) async throws {
        var numberOfRestoredECGs = 0
        for seed in 0..<UInt64(5) {
            // The old scheduler can still use it after this test.
            let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
            let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
            var device = Device(backend, persistence: .onDisk(directory: directory))
            let user = try User(walk, device: device, seed: seed)
            let numberOfOutcomes = try device.old.queryAllOutcomes().count { $0.task.id == "ecg" }
            // The walk can't move without the ECG if it follows it.
            if movesLater, walk != .afterCheckInAndECG {
                for _ in 0..<2 {
                    device = Device(backend, persistence: .onDisk(directory: directory))
                    try await device.migration.register(user.tasks.dropLast(), as: Device.set, revision: 1)
                }
                device = Device(backend, persistence: .onDisk(directory: directory))
            }
            try await device.migration.register(user.tasks, as: Device.set, revision: 2)
            let completions = device.new.occurrences(in: device.today.adding(days: -100)...device.today.adding(days: 100))
                .filter { $0.id.task.value == "ecg" }
                .flatMap(\.completions)
            for completion in completions {
                #expect(user.ecgs.contains { abs($0.timeIntervalSince(completion.completedAt)) < 1 }, "Seed \(seed): nobody did an ECG at \(completion.completedAt)")
            }
            #expect(completions.count >= numberOfOutcomes, "Seed \(seed)")
            numberOfRestoredECGs += completions.count - numberOfOutcomes
        }
        // If the walks are deleted first, nothing tells any more what led to the ECGs before that.
        #expect(numberOfRestoredECGs > 0 || movesLater)
    }
}
