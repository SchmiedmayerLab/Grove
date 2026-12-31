//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4


/// What the rules need to know about a stored task.
@available(iOS 18, macOS 15, watchOS 11, *)
struct StoredTask {
    let versions: [StoredVersion]
    /// The newest revision that has written one of the versions.
    let newestRegistration: FHIRScheduler.TaskSetRevision?
    /// Active versions that come from an app that was out of date, and arrived after a newer version.
    let late: [StoredVersion]
    /// The version that applies on the latest date, without late ones.
    let latest: StoredVersion?
    /// The version that was written last, without those that are older than the newest registration.
    let lastWritten: StoredVersion?

    /// The task set that the task belongs to, or `nil` if no task set has written one of its versions.
    var set: String? {
        newestRegistration?.set
    }

    /// Whether one of the versions isn't supported.
    var isUnsupported: Bool {
        versions.contains(where: \.isReported)
    }

    var active: [StoredVersion] {
        versions.filter { $0.status == .active }
    }

    /// All revisions that have written or ended one of the versions.
    var revisions: [FHIRScheduler.TaskSetRevision] {
        versions.flatMap { [$0.registration, $0.endedBy].compactMap(\.self) }
    }

    init(_ history: TaskHistory?) {
        let versions = history?.versions ?? []
        let newest = versions.compactMap(\.registration).max { $1.isNewer(than: $0) }
        func isOutdated(_ version: StoredVersion) -> Bool {
            guard let newest, let registration = version.registration else {
                return false
            }
            return newest.isNewer(than: registration)
        }
        let inTime = versions.filter { $0.status != .active || !isOutdated($0) }
        self.versions = versions.sorted { $1.wasWritten(after: $0) }
        self.newestRegistration = newest
        self.late = versions.filter { $0.status == .active && isOutdated($0) }
        self.latest = TaskHistory.latest(of: inTime)
        // An outdated version stays out after it was ended too. Otherwise, cleaning up a late version would hide that a server acted last.
        self.lastWritten = versions
            .filter { !isOutdated($0) && ($0.status != .void || $0.authoredOn != nil) }
            .max { $1.wasWritten(after: $0) }
    }
}


/// Decides which changes registering or ending a task set needs.
///
/// This implements "Registering tasks" and "Ending and resuming a task set" in `docs/fhir-scheduler/behavior.md`. The rules look simpler than
/// they are: small changes can make a task disappear or come back when several devices, app versions and time zones are involved. Change them
/// only together with the simulation in `RegistrationSimulationTests`.
@available(iOS 18, macOS 15, watchOS 11, *)
struct RegistrationPlanner: Sendable {
    struct Plan: Sendable {
        /// The changes. The ones in one element belong together and are saved in one call.
        var units: [[FHIRScheduler.Change]] = []
        var issues: [FHIRScheduler.Issue] = []
    }

    /// The exact text for the user's reference.
    let subject: String
    /// The system of the identifiers of all registered tasks.
    let identifierSystem: String
    /// The current date on this device.
    let today: LocalDate
    /// The current time on this device.
    let now: DateTime
    /// The id of the changes that end versions. It is a new one for every plan.
    var change = UUID().uuidString.lowercased()

    private var yesterday: LocalDate {
        today.adding(days: -1)
    }

    /// The id of a version that the scheduler writes. It is the same on all devices, so that they write one resource and not several.
    static func versionID(subject: String, task: TaskIdentifier, revision: FHIRScheduler.TaskSetRevision) -> String {
        let parts = [subject, task.system, task.value, String(revision.run), String(revision.revision ?? 0)]
        return DerivedID.make(from: parts)
    }

    /// The changes that are needed to register a task set.
    ///
    /// - Parameters:
    ///   - definitions: All tasks of the set.
    ///   - revision: The set, its run and its revision.
    ///   - state: What is stored.
    func plan(registering definitions: [TaskDefinition], as revision: FHIRScheduler.TaskSetRevision, in state: SchedulerState) -> Plan {
        var plan = Plan()
        var registered: Set<TaskIdentifier> = []
        // An app that is out of date must not add a task to the past either, because a newer revision may have removed it.
        let isFirstRevision = !state.hasOtherRevision(than: revision)
        for var definition in definitions {
            definition.appliesFromEarliestDay = definition.appliesFromEarliestDay && isFirstRevision
            let task = TaskIdentifier(system: identifierSystem, value: definition.id)
            registered.insert(task)
            add(definition, of: task, as: revision, stored: StoredTask(state.histories[task]), to: &plan)
        }
        // Tasks that were removed from the set.
        for (task, history) in state.histories.sorted(by: { $0.key < $1.key }) where !registered.contains(task) {
            let stored = StoredTask(history)
            guard stored.set == revision.set, !stored.isUnsupported, !stored.revisions.contains(where: { $0.isNewer(than: revision) }) else {
                continue
            }
            plan.units += stored.active.map { [end($0, on: yesterday, by: revision)] }
        }
        return plan
    }

    /// The changes that are needed to end a run of a task set.
    ///
    /// - Parameters:
    ///   - set: The task set.
    ///   - run: The run.
    ///   - date: The first date on which the tasks don't apply any more.
    ///   - state: What is stored.
    func plan(ending set: String, run: Int, on date: LocalDate, in state: SchedulerState) -> Plan {
        var plan = Plan()
        let revision = FHIRScheduler.TaskSetRevision(set: set, run: run, revision: nil)
        for (_, history) in state.histories.sorted(by: { $0.key < $1.key }) {
            let stored = StoredTask(history)
            guard stored.set == set, !stored.isUnsupported, !stored.revisions.contains(where: { $0.run > run }) else {
                continue
            }
            plan.units += stored.active.map { [end($0, on: date.adding(days: -1), by: revision)] }
        }
        return plan
    }

    /// Goes through the table in "What happens to each task". The numbers are its rows.
    private func add(
        _ definition: TaskDefinition,
        of task: TaskIdentifier,
        as revision: FHIRScheduler.TaskSetRevision,
        stored: StoredTask,
        to plan: inout Plan
    ) {
        if stored.isUnsupported { // 1
            return
        }
        if let set = stored.set, set != revision.set { // 2
            plan.issues.append(.otherTaskSet(task: task, set: FHIRScheduler.TaskSet(set, in: identifierSystem)))
            return
        }
        if stored.revisions.contains(where: { $0.isNewer(than: revision) }) { // 3
            return
        }
        // Late versions are ended by the revision that made them late, not by this one. Otherwise, row 4 would treat the whole task as ended.
        let endsOfLateVersions = stored.newestRegistration.map { newest in
            stored.late.map { end($0, on: yesterday, by: newest) }
        } ?? []
        let hasWritten = stored.versions.contains { $0.registration?.isSameRevision(as: revision) == true }
        let hasEnded = stored.versions.contains { $0.endedBy?.isSameRevision(as: revision) == true }
        if hasWritten || (hasEnded && stored.active.isEmpty) { // 4
            plan.units += endsOfLateVersions.map { [$0] }
            if let latest = stored.latest, latest.status == .active, latest.registration?.isSameRevision(as: revision) == true,
               latest.supported.map({ definition.hasSameContent(as: $0, inSameRevision: true) }) == false {
                plan.issues.append(.revisionNotIncreased(task: task, revision: revision.revision ?? 0))
            }
            return
        }
        if let lastWritten = stored.lastWritten, lastWritten.wasLastChangedBySomeoneElse { // 5
            plan.units += endsOfLateVersions.map { [$0] }
            return
        }
        guard let latest = stored.latest, let latestVersion = latest.supported else { // 6
            // A task that was ended on its first day never applied, but it has started. Without this, a task that is due once would come back.
            let firstDay = firstDay(of: definition, isStored: !stored.versions.isEmpty)
            let startDate = definition.schedule.startDate(stored: stored.lastWritten?.startDate, today: firstDay)
            let firstDayOfTask = max(firstDay, startDate ?? firstDay)
            let version = makeVersion(definition, of: task, as: revision, startDate: startDate, firstDay: firstDayOfTask, replacing: nil)
            if let version {
                plan.units.append(endsOfLateVersions + [.create(version)])
            } else {
                plan.units += endsOfLateVersions.map { [$0] }
            }
            return
        }
        if latest.status == .active, latest.registration?.run == revision.run, definition.hasSameContent(as: latestVersion) { // 7
            plan.units += endsOfLateVersions.map { [$0] }
            return
        }
        let unit = replace(stored, with: definition, of: task, as: revision, startDate: latestVersion.storedSchedule.startDate) // 8
        if !unit.isEmpty {
            plan.units.append(unit)
        }
    }

    /// The first day on which the first version of a task applies, if the task doesn't start later.
    ///
    /// - Parameters:
    ///   - definition: The task.
    ///   - isStored: Whether there are versions of the task, which never applied.
    private func firstDay(of definition: TaskDefinition, isStored: Bool) -> LocalDate {
        let earliestDay = definition.earliestDay ?? today
        guard !isStored, let firstDay = definition.firstDay else {
            return definition.appliesFromEarliestDay ? earliestDay : max(today, earliestDay)
        }
        return max(min(firstDay, today), min(firstDay, earliestDay))
    }

    /// The changes for "Replacing a version". They have to be saved in one call, so that the task can't disappear (B9).
    private func replace(
        _ stored: StoredTask,
        with definition: TaskDefinition,
        of task: TaskIdentifier,
        as revision: FHIRScheduler.TaskSetRevision,
        startDate storedStartDate: LocalDate?
    ) -> [FHIRScheduler.Change] {
        let ends = stored.active.map { end($0, on: yesterday, by: revision) }
        // Another device can have ended a version later than yesterday, if it is already tomorrow there. That can't be changed any more.
        let lastDays = stored.versions.compactMap { $0.status == .ended ? $0.period?.lastDay : nil }
        let earliestDay = definition.earliestDay ?? today
        // In a new run, the versions of the last one have ended before. If one hasn't, it would overlap with this one.
        let startOfVersion = definition.appliesFromEarliestDay && stored.active.isEmpty ? earliestDay : max(today, earliestDay)
        let firstDay = max(startOfVersion, lastDays.max()?.adding(days: 1) ?? startOfVersion)
        let late = Set(stored.late.map(\.id))
        let versionsAfterwards = stored.versions.filter { !late.contains($0.id) }.map { $0.status == .active ? $0.ended(on: yesterday) : $0 }
        let version = makeVersion(
            definition,
            of: task,
            as: revision,
            startDate: definition.schedule.startDate(stored: storedStartDate, today: today),
            firstDay: firstDay,
            replacing: TaskHistory.latest(of: versionsAfterwards)?.id
        )
        return ends + (version.map { [.create($0)] } ?? [])
    }

    /// The change for "Ending a version".
    private func end(_ version: StoredVersion, on lastDay: LocalDate, by revision: FHIRScheduler.TaskSetRevision) -> FHIRScheduler.Change {
        guard let lastDay = version.ended(on: lastDay).period?.lastDay else {
            return .void(serviceRequest: version.id, revision: revision, change: change)
        }
        return .end(serviceRequest: version.id, lastDay: lastDay, revision: revision, change: change)
    }

    /// The new version, or `nil` if it would never have an occurrence.
    private func makeVersion( // swiftlint:disable:this function_parameter_count
        _ definition: TaskDefinition,
        of task: TaskIdentifier,
        as revision: FHIRScheduler.TaskSetRevision,
        startDate: LocalDate?,
        firstDay: LocalDate,
        replacing replaced: String?
    ) -> ServiceRequest? {
        let lastDay = definition.schedule.lastDay(startDate: startDate)
        if let lastDay, lastDay < firstDay {
            return nil
        }
        let schedule = StoredSchedule(
            rhythm: definition.schedule.rhythm,
            times: definition.schedule.times,
            duration: definition.schedule.duration,
            statedStartDate: startDate,
            triggers: definition.schedule.triggers(in: identifierSystem),
            period: ActivePeriod(firstDay: firstDay, lastDay: lastDay)
        )
        guard schedule.canHaveOccurrence else {
            return nil
        }
        return ServiceRequest(
            definition,
            id: Self.versionID(subject: subject, task: task, revision: revision),
            task: task,
            subject: subject,
            registration: revision,
            schedule: schedule,
            replacing: replaced,
            authoredOn: now
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerState {
    /// Whether another revision of the same run has written or ended something.
    fileprivate func hasOtherRevision(than revision: FHIRScheduler.TaskSetRevision) -> Bool {
        histories.values.contains { history in
            let stored = StoredTask(history)
            return stored.set == revision.set && stored.revisions.contains { $0.run == revision.run && !$0.isSameRevision(as: revision) }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension StoredVersion {
    /// Whether this version was written or ended by someone who isn't registering a task set, such as a server.
    fileprivate var wasLastChangedBySomeoneElse: Bool {
        status == .active ? registration == nil : endedBy == nil
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskSchedule {
    /// The start date for a new version of a task, or `nil` if it follows others.
    ///
    /// - Parameters:
    ///   - storedStartDate: The start date of the latest version, if there is one.
    ///   - today: The current date.
    package func startDate(stored storedStartDate: LocalDate?, today: LocalDate) -> LocalDate? {
        switch start {
        case .on(let date): date
        case .whenRegistered: storedStartDate ?? today
        case .initially(let date): storedStartDate ?? date
        case .after: nil
        }
    }

    /// The tasks that a task follows.
    ///
    /// - Parameter system: The system of the identifiers of all tasks of this app.
    fileprivate func triggers(in system: String) -> [StoredSchedule.Trigger] {
        guard case .after(let triggers) = start else {
            return []
        }
        return triggers.map {
            StoredSchedule.Trigger(task: TaskIdentifier(system: $0.system ?? system, value: $0.task), days: Int64($0.days))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// Whether a stored version says the same as this definition. This compares what the app defined, not the JSON.
    ///
    /// - Parameters:
    ///   - version: The stored version.
    ///   - isInSameRevision: Whether this revision has written the version. Texts from the app's string catalog can say something else then, and the end can be
    ///       another one if it isn't part of the revision.
    func hasSameContent(as version: TaskVersion, inSameRevision isInSameRevision: Bool = false) -> Bool {
        let stored = version.storedSchedule
        if case .on(let startDate) = schedule.start, startDate != stored.startDate {
            return false
        }
        // The tasks of an app all have the same system, so it can be taken from the stored version.
        guard Set(schedule.triggers(in: version.task.system)) == Set(stored.triggers) else {
            return false
        }
        func isSame(_ text: Text?, _ stored: Text?) -> Bool {
            text == stored || (isInSameRevision && text?.isFromCatalog == true && stored != nil)
        }
        return isSame(title, version.title)
            && isSame(instructions, version.instructions)
            && category == version.category
            && completionPolicy == version.completionPolicy
            && reminder == version.reminder
            && component == version.component
            && userInfo == version.userInfo
            && schedule.rhythm == stored.rhythm
            && schedule.times == stored.times
            && schedule.duration == stored.duration
            && (isInSameRevision && !isEndPartOfRevision || schedule.lastDay(startDate: stored.startDate) == stored.period.lastDay)
    }
}
