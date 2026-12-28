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
import ModelsR4
import Testing


/// Several devices of one user that register, complete and undo tasks in a random order, with and without a connection.
@Suite(.enabled(if: FirestoreEmulator.isRunning, "These tests need the Firestore emulator."), .timeLimit(.minutes(1)))
@MainActor
struct SeveralDevicesTests {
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

    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private struct Phone {
        let user: String
        let device: Device
        private(set) var scheduler: FHIRScheduler
        private(set) var isOnline = true

        init(user: String) throws {
            self.user = user
            device = try Device()
            scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: device.backend(for: user))
        }

        mutating func setOnline(_ isOnline: Bool) async throws {
            self.isOnline = isOnline
            if isOnline {
                try await device.goOnline()
            } else {
                try await device.goOffline()
            }
        }

        /// Closes the app and starts it again.
        mutating func restart() async throws {
            scheduler.disconnect()
            try await device.restart(online: isOnline)
            scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: device.backend(for: user))
            await scheduler.refresh()
        }
    }

    private static let set = "https://example.org/set"
    /// How many histories are tested. `GROVE_SCHEDULER_SIMULATIONS` sets another number.
    nonisolated private static let numberOfHistories = ProcessInfo.processInfo.environment["GROVE_SCHEDULER_SIMULATIONS"].flatMap { UInt64($0) } ?? 12

    /// The tasks of a revision. Every revision has another title, and some have other tasks.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func tasks(in revision: Int) -> [TaskDefinition] {
        (["a", "b", "c"].enumerated().filter { !(revision + $0.offset).isMultiple(of: 3) }).map { _, id in
            TaskDefinition(id: id, title: TaskDefinition.Text("\(id) \(revision)"), schedule: .daily(at: "09:00"), completionPolicy: .anytime)
        }
    }

    /// Everything that the user sees on a day.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func description(of scheduler: FHIRScheduler, on date: LocalDate) -> [String] {
        scheduler.occurrences(on: date).map { "\($0.id.task.value) \($0.title.text) \($0.completions.map(\.id).sorted())" }.sorted()
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 1...numberOfHistories)
    func devicesAgreeInTheEnd(seed: UInt64) async throws { // swiftlint:disable:this cyclomatic_complexity function_body_length
        var random = Generator(state: seed)
        let user = "random-\(UUID().uuidString)"
        let today = LocalDate(.now)
        var phones = [try Phone(user: user), try Phone(user: user), try Phone(user: user)]
        var newest = 1
        var log: [String] = []
        /// The completions that the user has made, and whether they are undone.
        var completions: [String: Bool] = [:]
        for _ in 0..<25 {
            let index = Int.random(in: phones.indices, using: &random)
            let phone = phones[index]
            switch Int.random(in: 0..<10, using: &random) {
            case 0, 1:
                try await phones[index].setOnline(!phone.isOnline)
                log.append("\(index) online: \(phones[index].isOnline)")
            case 2, 3:
                newest += Int.random(in: 0...1, using: &random)
                let revision = Int.random(in: max(newest - 1, 1)...newest, using: &random)
                let status = try await phone.scheduler.register(Self.tasks(in: revision), as: Self.set, revision: revision)
                log.append("\(index) registers \(revision): \(status)")
            case 4, 5, 6:
                guard let occurrence = phone.scheduler.occurrences(on: today).randomElement(using: &random) else {
                    continue
                }
                let completion = try await phone.scheduler.complete(occurrence)
                completions[completion.id] = completions[completion.id] ?? false
                log.append("\(index) completes \(occurrence.id.task.value)")
            case 7:
                guard let occurrence = phone.scheduler.occurrences(on: today).filter({ !$0.completions.isEmpty }).randomElement(using: &random) else {
                    continue
                }
                for completion in occurrence.completions {
                    completions[completion.id] = true
                }
                try await phone.scheduler.undoCompletion(of: occurrence)
                log.append("\(index) undoes \(occurrence.id.task.value)")
            case 8:
                try await phones[index].restart()
                log.append("\(index) restarts")
            default:
                await phone.scheduler.refresh()
                log.append("\(index) refreshes")
            }
        }
        // In the end, all devices are online and have the newest version of the app.
        for index in phones.indices {
            try await phones[index].setOnline(true)
        }
        for _ in 0..<2 {
            for phone in phones {
                while try await phone.scheduler.register(Self.tasks(in: newest), as: Self.set, revision: newest) != .done || !phone.scheduler.pendingChanges.isEmpty {
                    try await _Concurrency.Task.sleep(for: .milliseconds(20))
                }
            }
        }
        for phone in phones {
            #expect(await phone.scheduler.refresh())
        }
        let expected = Set(Self.tasks(in: newest).map(\.title.text))
        let shown = phones.map { Self.description(of: $0.scheduler, on: today) }
        #expect(Set(shown).count == 1, "\(shown) after \(log)")
        for phone in phones {
            let open = phone.scheduler.occurrences(on: today).filter(\.completions.isEmpty)
            #expect(Set(open.map(\.title.text)).isSubset(of: expected), "\(log)")
            #expect(Set(phone.scheduler.occurrences(on: today).map(\.id)).count == phone.scheduler.occurrences(on: today).count, "\(log)")
            // Tomorrow, nothing is done yet, so exactly the newest tasks are there.
            #expect(phone.scheduler.occurrences(on: today.adding(days: 1)).map(\.title.text).sorted() == expected.sorted(), "\(log)")
            // Nothing that the user did is lost, and nothing that they took back returns.
            #expect(phone.scheduler.issues.isEmpty, "\(phone.scheduler.issues) after \(log)")
            #expect(
                Set(phone.scheduler.occurrences(on: today).flatMap(\.completions).map(\.id)) == Set(completions.filter { !$0.value }.keys),
                "\(log)"
            )
        }
        for phone in phones {
            phone.scheduler.disconnect()
        }
    }
}
