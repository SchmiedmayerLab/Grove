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


/// Devices with different app versions register tasks, and the user completes some of them.
@available(iOS 18, macOS 15, watchOS 11, *)
struct RegistrationHistory {
    let seed: UInt64
    let withServer: Bool
    var hasStringCatalogs = false

    func run() throws -> [String] {
        var generator = SeededGenerator(seed: seed)
        var world = SimulatedWorld(
            revisions: SimulatedWorld.randomRevisions(using: &generator),
            devices: SimulatedWorld.randomDevices(using: &generator)
        )
        for _ in 0..<Int.random(in: 5..<30, using: &generator) {
            if hasStringCatalogs, generator.chance(0.3) {
                let device = Int.random(in: world.devices.indices, using: &generator)
                world.devices[device].release = Int.random(in: 1...3, using: &generator)
            }
            try step(&world, using: &generator)
        }
        try world.settle { world, device in
            world.devices[device].wantsToRegister = true
            try world.sync(device)
        }
        return world.problems()
    }

    private func step(_ world: inout SimulatedWorld, using generator: inout SeededGenerator) throws { // swiftlint:disable:this cyclomatic_complexity
        let device = Int.random(in: world.devices.indices, using: &generator)
        let name = generator.pick(SimulatedWorld.taskNames)
        let day = world.today(on: device).adding(days: generator.pick([0, 0, 0, -1, 1]))
        switch Int.random(in: 0..<100, using: &generator) {
        case 0..<28:
            world.hours += generator.pick([1, 3, 6, 12, 24, 24, 48, 120])
        case 28..<36:
            world.devices[device].isOnline = false
        case 36..<44:
            world.devices[device].isOnline = true
            try world.sync(device)
        case 44..<58:
            world.devices[device].wantsToRegister = true
            try world.sync(device)
            // The second time, there is nothing left to do.
            let numberOfCalls = world.log.count
            world.devices[device].wantsToRegister = true
            try world.sync(device)
            if world.log.count != numberOfCalls {
                throw Violation("Registering again changes something.")
            }
        case 58..<66:
            if world.devices[device].isOnline {
                try world.register(on: device, limit: Int.random(in: 0..<3, using: &generator))
            } else {
                world.devices[device].wantsToRegister = true
            }
        case 66..<76:
            world.devices[device].revision = max(world.devices[device].revision, Int.random(in: 1...6, using: &generator))
            world.devices[device].wantsToRegister = true
            try world.sync(device)
        case 76..<78:
            world.devices[device].revision = max(world.devices[device].revision, Int.random(in: 1...6, using: &generator))
            try world.reinstall(device)
        case 78..<80:
            world.devices[device].utcOffset = generator.pick([-11, -8, 0, 1, 9, 14])
        case 80..<86:
            if withServer {
                try world.changeOnServer(name, adapt: generator.chance(0.67), copiesMark: generator.chance(0.3))
            }
        case 86..<95:
            try world.complete(name, on: day, on: device)
        default:
            try world.undo(name, on: day, on: device)
        }
    }
}
