//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import Testing


/// Tests that tasks can move from another scheduler to Firestore, with the documented security rules.
@Suite(.enabled(if: FirestoreEmulator.isRunning, "These tests need the Firestore emulator."), .timeLimit(.minutes(1)))
@MainActor
struct EarlierSchedulerTests {
    /// Another scheduler, in which the user has done a task on each of the last 250 days.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class OtherScheduler: EarlierScheduler {
        static let numberOfDays = 250

        private(set) var numberOfImports = 0

        func adapt(_ definition: TaskDefinition, today: LocalDate) throws -> TaskDefinition {
            var definition = definition
            definition.firstDay = today.adding(days: -Self.numberOfDays)
            return definition
        }

        func completions(for user: String) throws -> [EarlierCompletion] {
            (1...Self.numberOfDays).map { day in
                let date = LocalDate(.now).adding(days: -day)
                let start = TimeZone.current.date(of: date, at: "09:00")
                return EarlierCompletion(
                    id: "\(user.split(separator: "/").last ?? "")-\(day)",
                    task: "bp",
                    date: date,
                    time: "09:00",
                    completedAt: start,
                    timeZone: .current,
                    origin: EarlierCompletion.Origin(task: "bp", effectiveFrom: start, start: start)
                )
            }
        }

        func didImport(_ completions: Set<String>, of tasks: Set<String>, isConfirmed: Bool) throws {
            numberOfImports += 1
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func tasksMoveToFirestoreAndToOtherDevices() async throws {
        let user = UUID().uuidString
        let phone = try Device()
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: phone.backend(for: user))
        let other = OtherScheduler()
        let tasks = [TaskDefinition(id: "bp", title: "Title", schedule: .daily(at: "09:00"), completionPolicy: .anytime)]
        #expect(try await scheduler.register(tasks, as: "https://example.org/set", revision: 1, run: 1, from: other) == .done)
        #expect(other.numberOfImports == 1)

        // The server has accepted everything, so another device gets it.
        let tablet = try Device()
        let otherScheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: tablet.backend(for: user))
        let today = LocalDate(.now)
        let end = ContinuousClock.now + .seconds(30)
        var numberOfCompletions = 0
        while numberOfCompletions < OtherScheduler.numberOfDays, ContinuousClock.now < end {
            await otherScheduler.refresh()
            numberOfCompletions = otherScheduler.occurrences(in: today.adding(days: -300)...today).count { $0.state == .done }
        }
        #expect(numberOfCompletions == OtherScheduler.numberOfDays)
        #expect(scheduler.issues.isEmpty)
        // The other device can get the changes before this one learns that the server has accepted them.
        while !scheduler.pendingChanges.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
    }
}
