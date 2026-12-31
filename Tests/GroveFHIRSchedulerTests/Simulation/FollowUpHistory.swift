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


/// A participant does a task that leads to itself again and again, such as an ECG every 5 days, and a survey that follows it. They also walk every 2 days, and
/// say later how that was.
///
/// They are late or early, skip some, leave the study and join it again, and the study changes. There must always be exactly one ECG to do, and nothing that
/// they have to do may disappear because they do something else.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FollowUpHistory {
    /// What can happen besides doing the tasks.
    struct Events: OptionSet {
        static let breaks = Events(rawValue: 1 << 0)
        static let otherDays = Events(rawValue: 1 << 1)
        static let otherTimes = Events(rawValue: 1 << 2)

        let rawValue: Int
    }

    private static let system = "https://example.org/my-app/tasks"
    private static let set = "https://example.org/my-app/task-sets/study"
    private static let days = [1, 2, 5, 7, 14]
    private static let start: LocalDate = "2027-01-01"

    let events: Events
    private(set) var generator: SeededGenerator
    private(set) var log: [String] = []
    private var store = ResourceStore()
    private var state = SchedulerState()
    private var today = Self.start
    private var hour = 0
    private var run = 1
    private var revision = 1
    private var isTakingPart = true
    private var daysBetween = 5
    private var time: LocalTime = "12:00"
    private var numberOfTasks = 0

    private var now: DateTime {
        get throws {
            try DateTime("\(today)T\(String(format: "%02d", hour)):00:00+01:00")
        }
    }

    private var planner: RegistrationPlanner {
        get throws {
            RegistrationPlanner(subject: "Patient/x", identifierSystem: Self.system, today: today, now: try now)
        }
    }

    init(seed: UInt64, events: Events) {
        self.generator = SeededGenerator(seed: seed)
        self.events = events
    }

    /// Runs the history, and returns the first problem.
    mutating func firstProblem() throws -> String? {
        daysBetween = generator.pick(Self.days)
        try register()
        var past: Set<String> = []
        for _ in 0..<Int.random(in: 30..<120, using: &generator) {
            if let problem = try liveOneDay() {
                return problem
            }
            let occurrences = state.occurrences(in: Self.start...today.adding(days: 400))
            let ecgs = occurrences.filter { $0.id.task.value == "ecg" && $0.state == .open }
            let hasStarted = occurrences.contains { $0.id.task.value == "first" && $0.state != .open }
            if isTakingPart, hasStarted, ecgs.count != 1 {
                return "\(today): There are \(ecgs.count) ECGs to do."
            }
            // What was due before stays as it was, whatever changes.
            let newPast = Set(occurrences.filter { $0.date < today }.map { "\($0.id.task.value) \($0.date) \($0.time?.description ?? "")" })
            guard past.isSubset(of: newPast) else {
                return "\(today): \(past.subtracting(newPast)) isn't there any more."
            }
            today = today.adding(days: 1)
            past = Set(occurrences.filter { $0.date < today }.map { "\($0.id.task.value) \($0.date) \($0.time?.description ?? "")" })
        }
        return nil
    }

    private mutating func liveOneDay() throws -> String? {
        for hour in [8, 12, 20] {
            self.hour = hour
            switch Int.random(in: 0..<100, using: &generator) {
            case 0..<4 where events.contains(.breaks):
                try leaveOrJoin()
            case 4..<6 where events.contains(.breaks):
                // The user changes their mind right away.
                try leaveOrJoin()
                try leaveOrJoin()
            case 6..<10 where isTakingPart && !events.isDisjoint(with: [.otherDays, .otherTimes]):
                revision += 1
                daysBetween = events.contains(.otherDays) ? generator.pick(Self.days) : daysBetween
                time = events.contains(.otherTimes) ? generator.pick(["08:00", "12:00", "18:00"]) : time
                try register()
            case 10..<60:
                if let problem = try doSomething() {
                    return problem
                }
            default:
                break
            }
        }
        return nil
    }

    /// Does or skips a task that is due, or sometimes one that isn't due yet. This also happens while the user doesn't take part.
    ///
    /// - Returns: What is wrong afterwards.
    private mutating func doSomething() throws -> String? {
        let open = state.occurrences(in: Self.start...today.adding(days: 30)).filter { $0.state == .open }
        let choices = generator.chance(0.1) ? open : open.filter { $0.date <= today }
        // The ones that were missed long ago would otherwise come first.
        let task = Set(choices.map(\.id.task)).sorted().randomElement(using: &generator)
        guard let occurrence = choices.filter({ $0.id.task == task }).suffix(3).randomElement(using: &generator) else {
            return nil
        }
        numberOfTasks += 1
        let isSkipped = generator.chance(0.25)
        let resource = ModelsR4.Task(
            status: isSkipped ? .cancelled : .completed,
            of: occurrence.id,
            id: "t\(numberOfTasks)",
            versionID: occurrence.shownVersionID,
            subject: "Patient/x",
            at: try now
        )
        log.append("\(today) \(hour) \(isSkipped ? "skip" : "do") \(occurrence.id.task.value) \(occurrence.date) of \(occurrence.shownVersionID.prefix(4))")
        try save([FHIRScheduler.Change(storing: resource)])
        let missing = open.first { $0.id != occurrence.id && state.occurrence($0.id)?.state != .open }
        return missing.map { "\(today): \($0.id.task.value) on \($0.date) has disappeared because of \(occurrence.id.task.value) on \(occurrence.date)." }
    }

    private mutating func leaveOrJoin() throws {
        isTakingPart.toggle()
        log.append("\(today) \(hour) \(isTakingPart ? "join" : "leave")")
        if isTakingPart {
            run += 1
            try register()
        } else {
            try apply(try planner.plan(ending: Self.set, run: run, on: today, in: state))
        }
    }

    private mutating func register() throws {
        log.append("\(today) \(hour) register: \(daysBetween) days, \(time)")
        let tasks = [
            TaskDefinition(id: "first", title: "First ECG", schedule: .once(on: Self.start.adding(days: 1), at: "12:00")),
            TaskDefinition(id: "ecg", title: "ECG", schedule: TaskSchedule(
                rhythm: .once,
                times: [time],
                start: .after([.init(task: "first", days: daysBetween), .init(task: "ecg", days: daysBetween)])
            )),
            TaskDefinition(id: "survey", title: "Survey", schedule: .once(starting: .after("ecg", days: 3))),
            TaskDefinition(id: "walk", title: "Walk", schedule: .daily(every: 2)),
            TaskDefinition(id: "feedback", title: "How was it?", schedule: .once(starting: .after("walk", days: daysBetween)))
        ]
        let revision = FHIRScheduler.TaskSetRevision(set: Self.set, run: run, revision: revision)
        try apply(try planner.plan(registering: tasks, as: revision, in: state))
    }

    private mutating func apply(_ plan: RegistrationPlanner.Plan) throws {
        for changes in plan.units {
            try save(changes)
        }
    }

    private mutating func save(_ changes: [FHIRScheduler.Change]) throws {
        try store.apply(changes)
        state = SchedulerState(store.snapshot(generation: 0))
    }
}
