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


/// A participant leaves a study and joins it again with the same tasks, while some of the devices are offline.
@available(iOS 18, macOS 15, watchOS 11, *)
struct EnrollmentHistory {
    /// What the server stores about the participant.
    private struct Enrollment {
        var run = 1
        var isActive = true
        /// The dates on which earlier runs ended.
        var ends: [Int: LocalDate] = [:]
    }

    let seed: UInt64

    func run() throws -> [String] {
        var generator = SeededGenerator(seed: seed)
        var world = SimulatedWorld(
            revisions: SimulatedWorld.randomRevisions(using: &generator),
            devices: SimulatedWorld.randomDevices(using: &generator)
        )
        var enrollment = Enrollment()
        // What each device knows about the enrollment, which can be out of date.
        var known = world.devices.map { _ in Enrollment() }
        for _ in 0..<Int.random(in: 8..<34, using: &generator) {
            let device = Int.random(in: world.devices.indices, using: &generator)
            switch Int.random(in: 0..<100, using: &generator) {
            case 0..<28:
                world.hours += generator.pick([1, 3, 6, 12, 24, 24, 48, 120])
            case 28..<36:
                world.devices[device].isOnline = false
            case 36..<62:
                world.devices[device].isOnline = generator.chance(0.6) || world.devices[device].isOnline
                if world.devices[device].isOnline, generator.chance(0.85) {
                    known[device] = enrollment
                }
                try startApp(on: device, known[device], in: &world)
            case 62..<72:
                world.devices[device].revision = max(world.devices[device].revision, Int.random(in: 1...6, using: &generator))
                try startApp(on: device, known[device], in: &world)
            case 72..<80 where world.devices[device].isOnline && enrollment.isActive:
                enrollment.isActive = false
                enrollment.ends[enrollment.run] = world.today(on: device)
                known[device] = enrollment
                try startApp(on: device, enrollment, in: &world)
            case 80..<88 where world.devices[device].isOnline && !enrollment.isActive:
                enrollment.isActive = true
                enrollment.run += 1
                known[device] = enrollment
                try startApp(on: device, enrollment, in: &world)
            default:
                let day = world.today(on: device).adding(days: generator.pick([0, 0, -1, 1]))
                try world.complete(generator.pick(SimulatedWorld.taskNames), on: day, on: device)
            }
        }
        try world.settle { world, device in
            try startApp(on: device, enrollment, in: &world)
        }
        guard !enrollment.isActive else {
            return world.problems()
        }
        let versions = SchedulerState(world.server.snapshot(generation: 0)).histories.values.flatMap(\.versions)
        return versions.contains { $0.status == .active } ? ["A task is still active after leaving."] : []
    }

    /// Does what the app has to do whenever it starts.
    private func startApp(on device: Int, _ enrollment: Enrollment, in world: inout SimulatedWorld) throws {
        world.devices[device].wantsToRegister = false
        try world.sync(device)
        for (run, end) in enrollment.ends.sorted(by: { $0.key < $1.key }) {
            try world.end(run: run, on: end, on: device)
        }
        if enrollment.isActive {
            world.devices[device].run = enrollment.run
            world.devices[device].wantsToRegister = true
            try world.sync(device)
        }
    }
}
