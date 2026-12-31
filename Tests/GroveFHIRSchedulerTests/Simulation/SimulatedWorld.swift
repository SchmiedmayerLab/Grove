//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveFHIRScheduler
import ModelsR4


/// Several devices of one user and a server, without any real time or network.
///
/// The devices decide with the real ``RegistrationPlanner``, and everything is stored by the real ``ResourceStore``.
@available(iOS 18, macOS 15, watchOS 11, *)
struct SimulatedWorld {
    struct Device {
        var utcOffset: Int
        var revision: Int
        /// The release of the app, if it takes its texts from a string catalog. Every release has other translations, also for the same revision.
        var release: Int?
        var run = 1
        var isOnline = true
        /// What the device last got from the server.
        var confirmed = ResourceStore()
        /// Calls that the server hasn't seen yet.
        var unsent: [[FHIRScheduler.Change]] = []
        var wantsToRegister = false

        /// What the device shows: the server's data with its own changes on top.
        var store: ResourceStore {
            var store = confirmed
            for changes in unsent {
                _ = try? store.apply(changes)
            }
            return store
        }

        var state: SchedulerState {
            SchedulerState(store.snapshot(generation: 0))
        }

        var timeZone: TimeZone {
            TimeZone(secondsFromGMT: utcOffset * 3600) ?? .gmt
        }
    }

    enum Author: Equatable {
        case app
        case server
    }

    static let set = "https://example.org/my-app/task-sets/main"
    static let system = "https://example.org/my-app/tasks"
    static let subject = "Patient/x"
    /// A Monday.
    static let firstDay: LocalDate = "2027-01-04"
    static let taskNames = ["A", "B", "C"]

    /// The tasks of every revision.
    let revisions: [Int: [TaskDefinition]]
    var devices: [Device]
    /// The hours since the beginning.
    var hours = 24 * 14
    var server = ResourceStore()
    /// All calls that the server stored.
    var log: [(author: Author, changes: [FHIRScheduler.Change])] = []
    /// Every completion that a device has saved, and whether the user undid it.
    var completions: [String: Bool] = [:]
    /// Completions that were lost because the app was deleted before it had sent them.
    var lostCompletions: Set<String> = []
    var tasksChangedByServer: Set<String> = []
    private var sequence = 0

    private var date: Date {
        TimeZone.gmt.start(of: Self.firstDay).addingTimeInterval(TimeInterval(hours) * 3600)
    }

    init(revisions: [Int: [TaskDefinition]], devices: [Device]) {
        self.revisions = revisions
        self.devices = devices
    }

    static func task(_ name: String) -> TaskIdentifier {
        TaskIdentifier(system: system, value: name)
    }

    static func day(_ number: Int) -> LocalDate {
        firstDay.adding(days: number)
    }

    func today(on device: Int) -> LocalDate {
        LocalDate(date, in: devices[device].timeZone)
    }

    private mutating func now(in timeZone: TimeZone) throws -> DateTime {
        sequence += 1
        return try ExchangeInstant.fhirDateTime(date.addingTimeInterval(TimeInterval(sequence) / 1000), offsetIn: timeZone)
    }
}


// MARK: Server

@available(iOS 18, macOS 15, watchOS 11, *)
extension SimulatedWorld {
    private static func reference(of json: LosslessJSONValue) -> String {
        (json["resourceType"]?.text ?? "") + "/" + (json["id"]?.text ?? "")
    }

    private static func checkTransition(from old: LosslessJSONValue?, to new: LosslessJSONValue) throws {
        let period = new["occurrenceTiming"]?["repeat"]?["boundsPeriod"]
        if let start = period?["start"]?.text, let end = period?["end"]?.text, end < start {
            throw Violation("A version ends before it starts.")
        }
        guard let old else {
            return
        }
        guard ["active", "completed"].contains(old["status"]?.text) else {
            throw Violation("The status of a resource changed twice.")
        }
        func withoutEnd(_ json: LosslessJSONValue) -> LosslessJSONValue {
            var json = json
            json["status"] = nil
            json["lastModified"] = nil
            json["occurrenceTiming"]?["repeat"]?["boundsPeriod"]?["end"] = nil
            json["extension"] = .array((json["extension"]?.elements ?? []).filter { !($0["url"]?.text?.hasSuffix("ended-by") ?? false) })
            return json
        }
        guard withoutEnd(old) == withoutEnd(new) else {
            throw Violation("A field changed that must not change.")
        }
    }

    /// Lets the server store a call, and checks that nothing changes that must not change (R3 and R4).
    mutating func send(_ changes: [FHIRScheduler.Change], from author: Author) throws -> Bool {
        let before = server
        do {
            for entry in try server.apply(changes) {
                try Self.checkTransition(from: before.json(of: entry.reference), to: entry.json)
            }
        } catch is ResourceStore.Refusal {
            return false
        }
        log.append((author, changes))
        return true
    }

    /// The server adapts a task for the user, or ends it.
    ///
    /// - Parameter copiesMark: Whether the server copies the registration mark into its version, although it shouldn't.
    mutating func changeOnServer(_ name: String, adapt: Bool, copiesMark: Bool) throws {
        let versions = SchedulerState(server.snapshot(generation: 0)).histories[Self.task(name)]?.versions ?? []
        let active = versions.filter { $0.status == .active }
        guard !active.isEmpty, let latest = TaskHistory.latest(of: versions)?.supported else {
            return
        }
        var lastDay = LocalDate(date, in: .gmt).adding(days: -1)
        if adapt, let lastEnd = versions.filter({ $0.status == .ended }).compactMap({ $0.period?.lastDay }).max() {
            lastDay = max(lastDay, lastEnd)
        }
        // The server doesn't write `grove-scheduler-ended-by`. The store always does, so the server edits the JSON itself.
        var changed = active.compactMap { version -> LosslessJSONValue? in
            var json = server.json(of: "ServiceRequest/\(version.id)")
            guard let period = version.period, period.firstDay <= lastDay else {
                json?["status"] = .string("entered-in-error")
                return json
            }
            json?["status"] = .string("revoked")
            json?["occurrenceTiming"]?["repeat"]?["boundsPeriod"]?["end"] = .string(min(lastDay, period.lastDay ?? lastDay).description)
            return json
        }
        if adapt {
            sequence += 1
            var serviceRequest = latest.serviceRequest
            serviceRequest.id = FHIRPrimitive(FHIRString("server-\(sequence)"))
            serviceRequest.code = CodeableConcept(text: "server")
            serviceRequest.status = FHIRPrimitive(.active)
            serviceRequest.authoredOn = FHIRPrimitive(try now(in: .gmt))
            serviceRequest.replaces = [Reference(reference: FHIRPrimitive(FHIRString("ServiceRequest/\(latest.id)")))]
            let endedBy = SchedulerFormat.Extension.endedBy
            let registration = SchedulerFormat.Extension.registration
            serviceRequest.extension?.removeAll { $0.url == endedBy || (!copiesMark && $0.url == registration) }
            serviceRequest.occurrence = .timing(Timing(StoredSchedule(
                rhythm: .daily(every: 1),
                times: [],
                duration: nil,
                statedStartDate: latest.storedSchedule.startDate,
                triggers: [],
                period: ActivePeriod(firstDay: lastDay.adding(days: 1), lastDay: nil)
            )))
            changed.append(try LosslessJSONValue(encoding: serviceRequest))
            log.append((.server, [.create(serviceRequest)]))
        } else {
            log.append((.server, active.map { .void(serviceRequest: $0.id, revision: FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: nil), change: UUID().uuidString) }))
        }
        for json in changed {
            try Self.checkTransition(from: server.json(of: Self.reference(of: json)), to: json)
            server.load(json)
        }
        tasksChangedByServer.insert(name)
    }
}


// MARK: Devices

@available(iOS 18, macOS 15, watchOS 11, *)
extension SimulatedWorld {
    /// Sends the unsent calls of a device, or the first few of them.
    ///
    /// - Returns: Whether the server refused a change to a version.
    @discardableResult
    mutating func flush(_ device: Int, limit: Int = .max) throws -> Bool {
        var isRefused = false
        for _ in 0..<min(limit, devices[device].unsent.count) {
            let changes = devices[device].unsent.removeFirst()
            if try !send(changes, from: .app), changes.contains(where: { $0.reference.hasPrefix("ServiceRequest/") }) {
                isRefused = true
            }
        }
        return isRefused
    }

    mutating func sync(_ device: Int) throws {
        guard devices[device].isOnline else {
            return
        }
        try flush(device)
        devices[device].confirmed = server
        if devices[device].wantsToRegister {
            try register(on: device)
        }
    }

    /// Registers the device's revision of the tasks. This does the same as ``FHIRScheduler/setTasks(_:of:revision:run:)`` when it is online.
    ///
    /// - Parameter limit: The number of calls that still reach the server before the connection is lost.
    mutating func register(on device: Int, limit: Int? = nil) throws {
        let tasks = (revisions[devices[device].revision] ?? []).map { task in
            var task = task
            if let release = devices[device].release {
                task.title = TaskDefinition.Text(task.title.text, language: "en", translations: ["de": "Release \(release)"], isFromCatalog: true)
            }
            return task
        }
        try update(device, limit: limit) { planner, device in
            planner.plan(
                registering: tasks,
                as: FHIRScheduler.TaskSetRevision(set: Self.set, run: device.run, revision: device.revision),
                in: device.state
            )
        }
    }

    /// Ends a run of the task set. This does the same as ``FHIRScheduler/end(_:run:on:)`` when it is online.
    mutating func end(run: Int, on date: LocalDate, on device: Int) throws {
        guard devices[device].isOnline else {
            return
        }
        try update(device) { planner, device in
            planner.plan(ending: Self.set, run: run, on: date, in: device.state)
        }
    }

    private mutating func update(
        _ device: Int,
        limit: Int? = nil,
        plan: (RegistrationPlanner, Device) -> RegistrationPlanner.Plan
    ) throws {
        for _ in 0..<12 {
            try flush(device)
            devices[device].confirmed = server
            let planner = RegistrationPlanner(
                subject: Self.subject,
                identifierSystem: Self.system,
                today: today(on: device),
                now: try now(in: devices[device].timeZone)
            )
            devices[device].unsent = plan(planner, devices[device]).units
            devices[device].wantsToRegister = false
            if let limit {
                try flush(device, limit: limit)
                devices[device].isOnline = false
                return
            }
            if try !flush(device) {
                devices[device].confirmed = server
                return
            }
        }
        throw Violation("Registering never finished.")
    }

    mutating func complete(_ name: String, on date: LocalDate, on device: Int) throws {
        let occurrences = devices[device].state.occurrences(in: date...date)
        guard let occurrence = occurrences.first(where: { $0.id.task == Self.task(name) }), occurrence.state != .done else {
            return
        }
        sequence += 1
        let id = "completion-\(sequence)"
        completions[id] = false
        let completion = ModelsR4.Task(
            status: .completed,
            of: occurrence.id,
            id: id,
            versionID: occurrence.shownVersionID,
            subject: Self.subject,
            at: try now(in: devices[device].timeZone)
        )
        devices[device].unsent.append([.complete(completion)])
        try sync(device)
    }

    mutating func undo(_ name: String, on date: LocalDate, on device: Int) throws {
        for occurrence in devices[device].state.occurrences(in: date...date) where occurrence.id.task == Self.task(name) {
            for completion in occurrence.completions {
                completions[completion.id] = true
                devices[device].unsent.append([.undo(task: completion.id, at: try now(in: devices[device].timeZone))])
            }
        }
        try sync(device)
    }

    /// Deletes the app and installs it again, so that everything that wasn't sent is lost.
    mutating func reinstall(_ device: Int) throws {
        for case .complete(let task) in devices[device].unsent.joined() {
            lostCompletions.insert(task.id?.value?.string ?? "")
        }
        for case .undo(let id, _) in devices[device].unsent.joined() {
            completions[id] = false
        }
        devices[device].unsent = []
        devices[device].confirmed = ResourceStore()
        devices[device].wantsToRegister = true
        try sync(device)
    }
}
