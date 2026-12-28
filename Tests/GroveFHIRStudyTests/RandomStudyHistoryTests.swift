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


/// Lets a user with several devices take part in a study in random ways, and checks that all devices agree in the end.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct RandomStudyHistoryTests {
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

    /// The current time everywhere, as a number of hours since the beginning.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private final class Clock: Sendable {
        private let hours = Mutex(0)

        var now: Date {
            // It starts on Monday, 4 January 2027, at noon in Greenwich.
            Date(timeIntervalSince1970: 1_799_064_000 + Double(hours.withLock { $0 }) * 3600)
        }

        func advance(by hours: Int) {
            self.hours.withLock { $0 += hours }
        }
    }

    /// One of the user's devices, with the participation and the version of the study that it knows.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class Device {
        let backend: SimulatedServerBackend
        let timeZone: TimeZone
        private let clock: Clock
        private(set) var scheduler: FHIRScheduler
        var participation: StudyParticipation?
        var study: StudyBundle

        var today: LocalDate {
            LocalDate(clock.now, in: timeZone)
        }

        init(_ server: SimulatedServer, _ clock: Clock, _ study: StudyBundle, offset: Int) async throws {
            self.clock = clock
            self.study = study
            timeZone = try #require(TimeZone(secondsFromGMT: offset * 3600))
            backend = await SimulatedServerBackend(server: server)
            await backend.setSendsBeforeCatchingUp(true)
            scheduler = Self.makeScheduler(clock, timeZone)
            try await scheduler.connect(to: backend)
        }

        private static func makeScheduler(_ clock: Clock, _ timeZone: TimeZone) -> FHIRScheduler {
            FHIRScheduler(
                identifierSystem: "https://example.org/tasks",
                environment: FHIRScheduler.Environment(now: { clock.now }, timeZone: { timeZone }, retryDelay: { _ in .seconds(3600) })
            )
        }

        /// Starts the app again.
        func restart() async throws {
            scheduler.disconnect()
            scheduler = Self.makeScheduler(clock, timeZone)
            try await scheduler.connect(to: backend)
            try await register()
        }

        func register() async throws {
            if let participation {
                try await scheduler.register(study, for: participation)
                await backend.send()
            }
        }
    }

    /// Everything that is the same for all devices.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class World {
        private let clock = Clock()
        private let server = SimulatedServer()
        private let studies: [StudyBundle]
        private var devices: [Device] = []
        private var revision = 0
        private var participation: StudyParticipation?
        /// The occurrences that the user has completed.
        private var completed: Set<TaskOccurrence.ID> = []

        init(_ studies: [StudyBundle], using generator: inout Generator) async throws {
            self.studies = studies
            for _ in 0..<Int.random(in: 2...3, using: &generator) {
                let offset = [0, 0, 0, -8, 9].randomElement(using: &generator) ?? 0
                devices.append(try await Device(server, clock, studies[0], offset: offset))
            }
        }

        /// Does something random.
        func step(using generator: inout Generator) async throws {
            let device = devices.randomElement(using: &generator) ?? devices[0]
            switch Int.random(in: 0..<20, using: &generator) {
            case 0..<5:
                clock.advance(by: [1, 12, 24, 48, 168].randomElement(using: &generator) ?? 1)
            case 5, 6:
                await device.backend.setOnline(false)
            case 7, 8:
                await device.backend.setOnline(true)
                await device.backend.send()
            case 9..<12:
                await learn(device)
                try await device.restart()
            case 12:
                try await device.restart()
            case 13:
                revision = min(revision + 1, studies.count - 1)
            case 14:
                try await registerTwice(device)
            case 15, 16:
                let date = device.today.adding(days: Int.random(in: -1...2, using: &generator))
                if let occurrence = device.scheduler.occurrences(on: date).filter({ $0.state == .open }).randomElement(using: &generator) {
                    try await device.scheduler.complete(occurrence)
                    completed.insert(occurrence.id)
                    await device.backend.send()
                }
            default:
                try await changeParticipation(on: device, using: &generator)
            }
        }

        /// Gives a device the newest values, if it is online.
        private func learn(_ device: Device) async {
            if await device.backend.isOnline {
                device.participation = participation
                device.study = studies[revision]
            }
        }

        /// The app starts with what it has stored, and gets the newest values at the same time.
        private func registerTwice(_ device: Device) async throws {
            let (study, participation) = (device.study, device.participation)
            await learn(device)
            guard let participation, let newest = device.participation else {
                return
            }
            async let first = device.scheduler.register(study, for: participation)
            async let second = device.scheduler.register(device.study, for: newest)
            _ = try await (first, second)
            await device.backend.send()
        }

        private func changeParticipation(on device: Device, using generator: inout Generator) async throws {
            guard await device.backend.isOnline else {
                return
            }
            if var participation {
                if Bool.random(using: &generator) {
                    participation.leave(on: device.today)
                } else {
                    participation.rejoin(on: device.today, Bool.random(using: &generator) ? .resume : .startOver)
                }
                self.participation = participation
            } else {
                participation = StudyParticipation(joinedOn: device.today)
            }
            await learn(device)
            try await device.register()
        }

        /// Lets every device start twice with the newest values, and returns what is wrong then.
        func problems() async throws -> [String] {
            var problems: [String] = []
            // If the user has just left, it can still be the day before on another device. It adds tasks until then, which the others end again.
            if let end = participation?.periods.last?.end, devices.contains(where: { $0.today < end }) {
                clock.advance(by: 24)
            }
            for device in devices {
                await device.backend.setOnline(true)
                await device.backend.send()
            }
            for round in 1...2 {
                for device in devices {
                    await learn(device)
                    let numberOfCalls = await device.backend.numberOfCalls
                    try await device.restart()
                    // The first call can end a period, and the server has to confirm that before the next one begins.
                    try await device.register()
                    try await device.register()
                    if round == 2, await device.backend.numberOfCalls != numberOfCalls {
                        problems.append("another start changes something")
                    }
                    if !device.scheduler.issues.isEmpty {
                        problems.append("issues: \(device.scheduler.issues)")
                    }
                }
            }
            for device in devices {
                await device.scheduler.refresh()
            }

            let dates: ClosedRange<LocalDate> = "2026-12-01"..."2027-12-31"
            let occurrences = devices[0].scheduler.occurrences(in: dates)
            for device in devices.dropFirst() where device.scheduler.occurrences(in: dates).map(\.description) != occurrences.map(\.description) {
                problems.append("devices don't agree")
            }
            if Set(occurrences.filter { $0.state == .done }.map(\.id)) != completed {
                problems.append("completions are missing, or there are more")
            }
            return problems + (try await problemsFromTodayOn())
        }

        /// From today on, the open tasks have to be those that a user has who starts with the newest values.
        private func problemsFromTodayOn() async throws -> [String] {
            let today = devices.map(\.today).max() ?? devices[0].today
            let device = try await Device(SimulatedServer(), clock, studies[revision], offset: devices[0].timeZone.secondsFromGMT() / 3600)
            device.participation = participation
            try await device.register()
            let expected = Set(device.scheduler.occurrences(in: today..."2027-12-31").map(\.id)).subtracting(completed)
            let actual = Set(devices[0].scheduler.occurrences(in: today..."2027-12-31").filter { $0.state == .open }.map(\.id))
            return actual == expected ? [] : ["missing: \(expected.subtracting(actual)), too many: \(actual.subtracting(expected))"]
        }
    }

    /// Some revisions of a study. Every one adds, changes or removes schedules.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func studies(using generator: inout Generator) throws -> [StudyBundle] {
        typealias Definition = StudyDefinition.ComponentSchedule.ScheduleDefinition
        let definitions: [Definition] = [
            .repeated(.daily(hour: 9)),
            .repeated(.daily(interval: 3, hour: 6), offset: DateComponents(day: 1)),
            .repeated(.weekly(interval: 2, weekday: nil, hour: 9), offset: DateComponents(day: 3)),
            .repeated(.weekly(weekday: .thursday, hour: 6)),
            .repeated(.monthly(day: 31, hour: 9)),
            .once(.date(DateComponents(year: 2027, month: 1, day: 20))),
            .once(.event(.activation)),
            .once(.event(.activation, offsetInDays: 2)),
            .once(.event(.enrollment, offsetInDays: 14, time: .init(hour: 9)))
        ]
        var schedules: [Int: Definition] = [:]
        return try (1...4).map { revision in
            for _ in 0..<(revision == 1 ? 6 : 2) {
                let number = Int.random(in: 1...5, using: &generator)
                schedules[number] = revision > 1 && Bool.random(using: &generator) ? nil : definitions.randomElement(using: &generator)
            }
            var study = TestStudy()
            study.revision = UInt(revision)
            for number in 1...5 {
                try study.addArticle(number, ["en-US": (number == 2 ? "Title \(revision)" : "Title", nil)])
            }
            for (number, definition) in schedules.sorted(by: { $0.key < $1.key }) {
                study.addSchedule(100 + number, of: number, definition)
            }
            return try study.bundle()
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func allDevicesAgreeInTheEnd() async throws {
        let first = ProcessInfo.processInfo.environment["GROVE_FIRST_SEED"].flatMap(UInt64.init) ?? 0
        let count = ProcessInfo.processInfo.environment["GROVE_NUMBER_OF_SEEDS"].flatMap(UInt64.init) ?? 40
        var studies: [UInt64: [StudyBundle]] = [:]
        for seed in first..<(first + count) {
            // Creating a study is slow, so 10 seeds share one. It only depends on the seed, so that a single one can be tried again.
            let studySeed = seed / 10
            if studies[studySeed] == nil {
                var generator = Generator(state: ~studySeed)
                studies = [studySeed: try Self.studies(using: &generator)]
            }
            var generator = Generator(state: seed)
            let world = try await World(studies[studySeed] ?? [], using: &generator)
            for _ in 0..<Int.random(in: 10...40, using: &generator) {
                try await world.step(using: &generator)
            }
            let problems = try await world.problems()
            #expect(problems.isEmpty, "seed \(seed)")
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskOccurrence {
    fileprivate var description: String {
        "\(id) \(state) \(title.text) \(completions.map(\.id))"
    }
}
