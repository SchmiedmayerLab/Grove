//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


import Foundation
package import GroveFHIRScheduler
import Testing


/// Several devices of one user that register, complete and undo tasks in a random order, with and without a connection.
///
/// Every backend with a server has to pass this.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
package enum SeveralDevices {
    /// A device with an app. All devices share a server.
    @MainActor
    package protocol Device: AnyObject {
        var isOnline: Bool { get }

        func setOnline(_ isOnline: Bool) async throws

        /// Creates the backend when the app starts. The one from an earlier start isn't used any more.
        func start() async throws -> any FHIRScheduler.Backend
    }

    @MainActor
    private struct Phone {
        let device: any Device
        private(set) var scheduler: FHIRScheduler

        init(device: any Device) async throws {
            self.device = device
            self.scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: try await device.start())
        }

        /// Closes the app and starts it again.
        mutating func restart() async throws {
            scheduler.disconnect()
            scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: try await device.start())
            await scheduler.refresh()
        }
    }

    private static let set = "https://example.org/set"

    /// The tasks of a revision. Every revision has another title, and some have other tasks.
    private static func tasks(in revision: Int) -> [TaskDefinition] {
        (["a", "b", "c"].enumerated().filter { !(revision + $0.offset).isMultiple(of: 3) }).map { _, id in
            TaskDefinition(id: id, title: TaskDefinition.Text("\(id) \(revision)"), schedule: .daily(at: "09:00"), completionPolicy: .anytime)
        }
    }

    /// Everything that the user sees on a day.
    private static func description(of scheduler: FHIRScheduler, on date: LocalDate) -> [String] {
        scheduler.occurrences(on: date).map { "\($0.id.task.value) \($0.title.text) \($0.completions.map(\.id).sorted())" }.sorted()
    }

    /// Checks that all devices show the same in the end, and that nothing that the user did is lost.
    package static func checkRandomHistory(seed: UInt64, devices: [any Device]) async throws {
        // swiftlint:disable:previous cyclomatic_complexity function_body_length
        var random = SeededGenerator(seed: seed)
        let today = LocalDate(.now)
        var phones: [Phone] = []
        for device in devices {
            phones.append(try await Phone(device: device))
        }
        var newest = 1
        var log: [String] = []
        /// The completions that the user has made, and whether they are undone.
        var completions: [String: Bool] = [:]
        for _ in 0..<25 {
            let index = Int.random(in: phones.indices, using: &random)
            let phone = phones[index]
            switch Int.random(in: 0..<10, using: &random) {
            case 0, 1:
                try await phone.device.setOnline(!phone.device.isOnline)
                log.append("\(index) online: \(phone.device.isOnline)")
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
                try await phone.scheduler.undoCompletion(of: occurrence) { current in
                    // This includes a completion that another device has made in the meantime.
                    for completion in current.completions {
                        completions[completion.id] = true
                    }
                    return true
                }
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
            try await phones[index].device.setOnline(true)
        }
        for _ in 0..<2 {
            for phone in phones {
                let tasks = Self.tasks(in: newest)
                while try await phone.scheduler.register(tasks, as: Self.set, revision: newest) != .done || !phone.scheduler.pendingChanges.isEmpty {
                    try await _Concurrency.Task.sleep(for: .milliseconds(20))
                }
            }
        }
        for phone in phones {
            // A request can still get lost.
            while !(await phone.scheduler.refresh()) {
                try await _Concurrency.Task.sleep(for: .milliseconds(20))
            }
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
