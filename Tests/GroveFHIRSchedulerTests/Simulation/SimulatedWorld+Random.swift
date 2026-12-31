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


@available(iOS 18, macOS 15, watchOS 11, *)
extension SimulatedWorld {
    static func randomDevices(using generator: inout SeededGenerator) -> [Device] {
        (0..<Int.random(in: 2...4, using: &generator)).map { _ in
            Device(utcOffset: generator.pick([-11, -8, 0, 1, 9, 14]), revision: 1)
        }
    }

    /// Six revisions of a task set, in which tasks appear, change, disappear and come back.
    static func randomRevisions(using generator: inout SeededGenerator) -> [Int: [TaskDefinition]] {
        var revisions: [Int: [TaskDefinition]] = [:]
        var previous: [String: TaskDefinition] = [:]
        var last: [String: TaskDefinition] = [:]
        for revision in 1...6 {
            var current: [String: TaskDefinition] = [:]
            for name in taskNames {
                if let task = previous[name] {
                    if generator.chance(0.8) {
                        current[name] = generator.chance(0.44) ? task : changed(task, using: &generator)
                    }
                } else if generator.chance(revision == 1 ? 0.7 : 0.4) {
                    let new = TaskDefinition(id: name, title: "v0", schedule: .daily(), completionPolicy: .anytime)
                    current[name] = generator.chance(0.5) ? last[name] ?? new : changed(new, using: &generator)
                }
            }
            last.merge(current) { $1 }
            previous = current
            revisions[revision] = current.values.sorted { $0.id < $1.id }
        }
        return revisions
    }

    private static func changed(_ task: TaskDefinition, using generator: inout SeededGenerator) -> TaskDefinition {
        var task = task
        for _ in 0..<generator.pick([1, 1, 2]) {
            switch generator.pick([0, 1, 2, 3]) {
            case 0:
                task.title = TaskDefinition.Text("v\(Int.random(in: 0..<4, using: &generator))")
            case 1:
                task.schedule.rhythm = generator.pick([.daily(every: 1), .daily(every: 1), .daily(every: 2), .weekly(every: 1, weekdays: []), .weekly(every: 2, weekdays: []), .once])
            case 2:
                task.schedule.end = generator.pick([.never, .never, .on(day(Int.random(in: 5..<60, using: &generator)))])
            default:
                let date = day(Int.random(in: 5..<45, using: &generator))
                task.schedule.start = generator.pick([.whenRegistered, .whenRegistered, .on(date), .initially(date)])
            }
        }
        if task.schedule.rhythm == .once {
            task.schedule.end = .never
        }
        return task
    }
}
