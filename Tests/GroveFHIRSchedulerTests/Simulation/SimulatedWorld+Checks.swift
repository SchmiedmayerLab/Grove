//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension SimulatedWorld {
    /// Brings all devices online with the newest app, and lets them register until nothing changes any more.
    ///
    /// - Parameter register: Does what the app does when it starts.
    mutating func settle(register: (inout SimulatedWorld, Int) throws -> Void) throws {
        let newest = devices.map(\.revision).max() ?? 1
        for device in devices.indices {
            devices[device].isOnline = true
            devices[device].revision = newest
            try flush(device)
        }
        func registerEverywhere(_ world: inout SimulatedWorld) throws -> Bool {
            let numberOfCalls = world.log.count
            for device in world.devices.indices {
                try register(&world, device)
            }
            for device in world.devices.indices {
                try world.sync(device)
            }
            return world.log.count != numberOfCalls
        }
        var rounds = 0
        while try registerEverywhere(&self) {
            rounds += 1
            if rounds > 12 {
                throw Violation("The devices never settle.")
            }
        }
        // Neither starting the app again nor waiting a few days changes anything.
        for days in [0, 3] {
            hours += days * 24
            if try registerEverywhere(&self) {
                throw Violation("The devices write again, although nothing has changed.")
            }
            hours -= days * 24
        }
    }

    /// Checks everything that has to be true after the devices have settled.
    func problems() -> [String] {
        var problems: [String] = []
        let today = LocalDate(TimeZone.gmt.start(of: Self.firstDay).addingTimeInterval(TimeInterval(hours) * 3600), in: .gmt)
        let shown = devices.map { device in
            device.state.occurrences(in: today.adding(days: -40)...today.adding(days: 40)).map { "\($0.id) \($0.state) \($0.shownVersionID)" }
        }
        if Set(shown).count > 1 {
            problems.append("The devices show different tasks.")
        }
        let state = SchedulerState(server.snapshot(generation: 0))
        let done = Set(state.occurrences(in: Self.day(-100)...Self.day(400)).flatMap { $0.completions.map(\.id) })
        for (id, isUndone) in completions where !lostCompletions.contains(id) && done.contains(id) == isUndone {
            problems.append(isUndone ? "An undone completion counts." : "A completion is lost.")
        }
        let definitions = revisions[devices[0].revision] ?? []
        for name in Self.taskNames {
            let history = state.histories[Self.task(name)] ?? TaskHistory()
            if let definition = definitions.first(where: { $0.id == name }) {
                if !tasksChangedByServer.contains(name) {
                    problems += self.problems(with: definition, history: history, today: today)
                }
            } else if history.versions.contains(where: { $0.registration != nil }) {
                let isStillThere = (4..<60).contains { history.version(on: today.adding(days: $0)) != nil }
                if isStillThere || history.versions.contains(where: { $0.status == .active }) {
                    problems.append("A removed task is still there.")
                }
            }
            problems += self.problems(inLogOf: name, definition: definitions.first { $0.id == name }, history: history, today: today)
        }
        return problems
    }

    /// Compares the future of a task with what the newest revision defines.
    private func problems(with definition: TaskDefinition, history: TaskHistory, today: LocalDate) -> [String] {
        guard let latest = TaskHistory.latest(of: history.versions)?.supported else {
            // A task that would never be due isn't stored.
            return definition.schedule.end == .never && definition.schedule.rhythm != .once ? ["A task isn't stored at all."] : []
        }
        guard let storedStartDate = latest.storedSchedule.startDate else {
            return ["A task follows others."]
        }
        let startDate = if case .on(let date) = definition.schedule.start { date } else { storedStartDate }
        let dueDates = DueDates(rhythm: definition.schedule.rhythm, startDate: startDate)
        let lastDay = definition.schedule.lastDay(startDate: startDate) ?? .distantFuture
        var problems: Set<String> = []
        for day in (4..<60).map({ today.adding(days: $0) }) {
            let version = history.version(on: day)?.supported
            // The translations can be from any release that has registered this revision.
            if let version, version.title.text != definition.title.text {
                problems.insert("An old version applies in the future.")
            }
            let isExpected = dueDates.contains(day) && day <= lastDay
            let isDue = version?.storedSchedule.dueDates?.contains(day) ?? false
            if isExpected != isDue {
                problems.insert(isDue ? "There are too many occurrences in the future." : "Occurrences are missing in the future.")
            }
            if history.versions.count(where: { $0.status != .void && $0.period?.contains(day) == true }) > 1 {
                problems.insert("Two versions apply at the same time in the future.")
            }
        }
        return problems.sorted()
    }

    /// Checks who changed the task last. The server's version stays, and a task that comes back in a later revision returns.
    private func problems(inLogOf name: String, definition: TaskDefinition?, history: TaskHistory, today: LocalDate) -> [String] {
        enum LastChange {
            case app, removedByApp, adaptedByServer, endedByServer
        }
        var problems: [String] = []
        var lastChange: LastChange?
        let task = Self.task(name)
        for (author, changes) in log {
            let created = changes.lazy.compactMap { change -> String? in
                if case .create(let serviceRequest) = change, serviceRequest.identifier?.first.flatMap(TaskIdentifier.init(_:)) == task {
                    serviceRequest.id?.value?.string
                } else {
                    nil
                }
            }.first
            let ended = changes.lazy.compactMap { change -> FHIRScheduler.TaskSetRevision? in
                switch change {
                case let .end(id, _, revision, _), let .void(id, revision, _):
                    history.versions.contains { $0.id == id } ? revision : nil
                case .create, .complete, .skip, .undo:
                    nil
                }
            }.first
            if author == .server {
                lastChange = created != nil ? .adaptedByServer : ended != nil ? .endedByServer : lastChange
            } else if let created {
                let version = history.versions.first { $0.id == created }
                if lastChange == .endedByServer, version?.status == .active {
                    problems.append("A task that the server ended came back.")
                }
                if lastChange == .adaptedByServer, version?.status == .active, history.version(on: today.adding(days: 30))?.id == created {
                    problems.append("The app replaced a version from the server.")
                }
                lastChange = .app
            } else if let ended, revisions[ended.revision ?? 0]?.contains(where: { $0.id == name }) != true {
                lastChange = .removedByApp
            }
        }
        if lastChange == .removedByApp, let definition, definition.schedule.rhythm != .once, definition.schedule.end == .never {
            problems.append("A task that was added again doesn't return.")
        }
        return problems
    }
}
