//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import ModelsR4


/// Everything that is stored about one task.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TaskHistory: Sendable {
    /// Texts from the app's string catalog that are shown for a version instead of the stored ones.
    fileprivate struct CatalogTexts {
        let set: String
        let versionID: String
        let title: TaskDefinition.Text
        let instructions: TaskDefinition.Text?
    }

    /// All versions, including those that are `entered-in-error`, in no particular order.
    fileprivate(set) var versions: [StoredVersion] = []
    /// What happened to the occurrences of the task, without records that are `entered-in-error`.
    fileprivate(set) var records: [LocalDate: [OccurrenceRecord]] = [:]
    /// The dates on which the task is due because it follows others.
    private(set) var followUps = FollowUps()
    fileprivate var catalogTexts: CatalogTexts?

    /// The version that applies on a date, out of some versions of a task.
    static func version(on date: LocalDate, from versions: some Sequence<StoredVersion>) -> StoredVersion? {
        versions
            .filter { $0.status != .void && $0.period?.contains(date) == true }
            .max { $1.hasPriority(over: $0) }
    }

    /// The version that applies on the latest date, out of some versions of a task.
    static func latest(of versions: some Sequence<StoredVersion>) -> StoredVersion? {
        let versions = versions.filter { $0.status != .void && $0.period != nil }
        guard !versions.isEmpty else {
            return nil
        }
        let lastDays = versions.map { $0.period?.lastDay }
        // A version without an end applies on every date after the start of all others.
        let latestDay = lastDays.contains(nil) ? LocalDate.distantFuture : lastDays.compactMap(\.self).max()
        return latestDay.flatMap { version(on: $0, from: versions) }
    }

    /// The version that applies on a date.
    func version(on date: LocalDate) -> StoredVersion? {
        Self.version(on: date, from: versions)
    }

    fileprivate mutating func updateFollowUps(of task: TaskIdentifier, after events: (TaskIdentifier) -> [TriggerEvent]) {
        followUps = followUps(of: task, after: events)
    }
}


/// The state of all tasks, calculated from the stored resources only (R8). The exception are texts from the app's string catalog, see
/// ``showCatalogTexts(of:in:system:)``.
@available(iOS 18, macOS 15, watchOS 11, *)
struct SchedulerState: Sendable {
    /// The reference to the user.
    private let subject: String
    private(set) var histories: [TaskIdentifier: TaskHistory] = [:]
    private(set) var unsupported: [FHIRScheduler.Issue.UnsupportedResource] = []
    /// The ids of everything that is stored about occurrences, also of records that are `entered-in-error` or not supported.
    private(set) var recordIDs: Set<String> = []
    /// The versions of another scheduler whose completions were imported, also if the user has undone them since.
    private(set) var importedVersions: Set<EarlierVersion> = []
    /// The tasks that the app has registered since it was started. The texts of all others are the stored ones.
    private(set) var registeredTasks: Set<TaskIdentifier> = []

    init() {
        subject = ""
    }

    init(_ snapshot: FHIRScheduler.Snapshot, subject: String = "") {
        self.subject = subject
        for serviceRequest in snapshot.serviceRequests {
            add(serviceRequest)
        }
        for task in snapshot.tasks where OccurrenceRecord.isRecord(task) {
            add(task)
        }
        for resource in snapshot.undecodable {
            add(resource)
        }
        unsupported.sort { $0.reference.isOrderedBefore($1.reference) }
        updateFollowUps(of: histories.keys)
    }

    /// Adds completions that aren't stored yet, and calculates which tasks they make due.
    mutating func add(_ completions: [ModelsR4.Task]) {
        let earlierReports = unsupported
        for completion in completions {
            add(completion)
        }
        assert(unsupported.count == earlierReports.count, "The scheduler has to understand what it writes.")
        let changed = Set(completions.compactMap { $0.focus?.identifier.flatMap(TaskIdentifier.init(_:)) })
        updateFollowUps(of: histories.filter { !changed.isDisjoint(with: $0.value.triggers.union([$0.key])) }.map(\.key))
    }

    private mutating func updateFollowUps(of tasks: some Sequence<TaskIdentifier>) {
        var events: [TaskIdentifier: [TriggerEvent]] = [:]
        for (task, triggers) in tasks.map({ ($0, histories[$0]?.triggers ?? []) }) where !triggers.isEmpty {
            for trigger in triggers where events[trigger] == nil {
                events[trigger] = histories[trigger]?.triggerEvents ?? []
            }
            histories[task]?.updateFollowUps(of: task) { events[$0] ?? [] }
        }
    }

    private mutating func add(_ serviceRequest: ServiceRequest) {
        if let version = StoredVersion(serviceRequest) {
            add(version)
        } else if serviceRequest.status.value != .enteredInError {
            report(
                "ServiceRequest/\(serviceRequest.id?.value?.string ?? "")",
                reason: "There isn't exactly one identifier with a system and a value."
            )
        }
    }

    private mutating func add(_ version: StoredVersion) {
        histories[version.task, default: TaskHistory()].versions.append(version)
        if version.isReported, case .unsupported(let reason) = version.content {
            report("ServiceRequest/\(version.id)", task: version.task, reason: reason)
        }
    }

    private mutating func add(_ task: ModelsR4.Task) {
        if let id = task.id?.value?.string {
            recordIDs.insert(id)
        }
        if let version = EarlierVersion(of: task) {
            importedVersions.insert(version)
        }
        guard task.status.value != .enteredInError else {
            return
        }
        do throws(UnsupportedFormat) {
            let record = try OccurrenceRecord(task)
            histories[record.occurrence.task, default: TaskHistory()].records[record.occurrence.date, default: []].append(record)
        } catch {
            report("Task/\(task.id?.value?.string ?? "")", task: task.focus?.identifier.flatMap(TaskIdentifier.init(_:)), reason: error.reason)
        }
    }

    private mutating func add(_ resource: FHIRScheduler.Snapshot.UndecodableResource) {
        guard let json = try? LosslessJSONValue(parsing: resource.json), let type = json["resourceType"]?.text else {
            report("", reason: resource.reason)
            return
        }
        let reference = type + "/" + (json["id"]?.text ?? "")
        switch type {
        case "ServiceRequest":
            if let version = StoredVersion(undecodable: json, reason: resource.reason) {
                add(version)
            } else if json["status"]?.text != RequestStatus.enteredInError.rawValue {
                report(reference, reason: resource.reason)
            }
        case "Task":
            let isRecord = json["extension"]?.elements.contains { $0["url"]?.text == SchedulerFormat.occurrenceURL } ?? false
            if let id = json["id"]?.text {
                recordIDs.insert(id)
            }
            if isRecord, json["status"]?.text != TaskStatus.enteredInError.rawValue {
                report(reference, reason: resource.reason)
            }
        default:
            if json["status"]?.text != RequestStatus.enteredInError.rawValue {
                report(reference, reason: resource.reason)
            }
        }
    }

    private mutating func report(_ reference: String, task: TaskIdentifier? = nil, reason: String) {
        unsupported.append(FHIRScheduler.Issue.UnsupportedResource(reference: reference, task: task, reason: reason))
    }
}


// MARK: Texts from the string catalog

@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerState {
    /// Shows the app's own texts from its string catalog for the tasks that it has registered, so that they are up to date.
    ///
    /// This only applies to a version that the same revision has written, and only if everything else in it is what the app has registered. The texts of
    /// other versions belong to another change, and the user has seen them.
    mutating func showCatalogTexts(of definitions: [TaskDefinition], in revision: FHIRScheduler.TaskSetRevision, system: String) {
        // The texts from an earlier registration don't count any more, also those of tasks that aren't part of the set now.
        for (task, history) in histories where history.catalogTexts?.set == revision.set {
            histories[task]?.catalogTexts = nil
        }
        for definition in definitions {
            let task = TaskIdentifier(system: system, value: definition.id)
            registeredTasks.insert(task)
            guard let version = StoredTask(histories[task]).latest, version.status == .active,
                  let registration = version.registration, registration.set == revision.set, registration.isSameRevision(as: revision),
                  let content = version.supported, definition.hasSameContent(as: content, inSameRevision: true) else {
                continue
            }
            histories[task]?.catalogTexts = TaskHistory.CatalogTexts(
                set: revision.set,
                versionID: version.id,
                title: definition.title,
                instructions: definition.instructions
            )
        }
    }
}


// MARK: Occurrences

@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerState {
    /// All occurrences in a range of dates, in the order of their dates and times.
    func occurrences(in range: ClosedRange<LocalDate>) -> [TaskOccurrence] {
        histories
            .flatMap { task, history in history.occurrences(of: task, in: range, subject: subject) }
            .sorted { $0.id < $1.id }
    }

    /// The ids of all tasks with an identifier system that have at least one version, and don't belong to another task set.
    func registeredTasks(system: String, set: String) -> Set<String> {
        let tasks = histories.filter { task, history in
            task.system == system && !history.versions.isEmpty && StoredTask(history).set ?? set == set
        }
        return Set(tasks.keys.map(\.value))
    }

    /// The occurrence with an id, if there is one.
    func occurrence(_ id: TaskOccurrence.ID) -> TaskOccurrence? {
        histories[id.task]?.occurrences(of: id.task, in: id.date...id.date, subject: subject).first { $0.id == id }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskHistory {
    /// The occurrences that the schedule of the task has on a date, without completions that don't fit it.
    func scheduledOccurrences(of task: TaskIdentifier, on date: LocalDate) -> [TaskOccurrence.ID] {
        guard let schedule = version(on: date)?.supported?.storedSchedule,
              schedule.dueDates?.contains(date) ?? (followUps.versionIDs[date] != nil) else {
            return []
        }
        return schedule.occurrenceTimes.map { TaskOccurrence.ID(task: task, date: date, time: $0) }
    }

    /// The occurrences in a range of dates, in no particular order.
    ///
    /// This implements "Calculating occurrences" in `docs/fhir-scheduler/occurrences.md`.
    fileprivate func occurrences(of task: TaskIdentifier, in range: ClosedRange<LocalDate>, subject: String) -> [TaskOccurrence] {
        var occurrences: [TaskOccurrence] = []
        var scheduled: Set<TaskOccurrence.ID> = []
        for case let (stored, version?) in versions.map({ ($0, $0.supported) }) where stored.status != .void {
            guard let range = version.storedSchedule.period.clamped(to: range) else {
                continue
            }
            let dates = version.storedSchedule.dueDates?.dates(in: range).filter { self.version(on: $0)?.id == version.id }
                ?? followUps.versionIDs.filter { $0.value == version.id && range.contains($0.key) }.map(\.key)
            for date in dates {
                for time in version.storedSchedule.occurrenceTimes {
                    let id = TaskOccurrence.ID(task: task, date: date, time: time)
                    scheduled.insert(id)
                    occurrences.append(occurrence(id, version: version, subject: subject))
                }
            }
        }
        // What the user did or skipped is never hidden, also if the task has moved to another day or time since (R7).
        for records in records(in: range) {
            for record in records where (record.completion != nil || record.isCancelled) && scheduled.insert(record.occurrence).inserted {
                occurrences.append(occurrence(record.occurrence, version: nil, subject: subject))
            }
        }
        return occurrences
    }

    private func records(in range: ClosedRange<LocalDate>) -> [[OccurrenceRecord]] {
        if range.lowerBound == range.upperBound {
            return records[range.lowerBound].map { [$0] } ?? []
        }
        return records.filter { range.contains($0.key) }.map(\.value)
    }

    private func occurrence(_ id: TaskOccurrence.ID, version: TaskVersion?, subject: String) -> TaskOccurrence {
        // The order of a snapshot is arbitrary, and all devices have to show the same.
        let records = records[id.date]?.filter { $0.occurrence == id }.sorted { lhs, rhs in
            lhs.authoredOn == rhs.authoredOn ? lhs.id.isOrderedBefore(rhs.id) : lhs.authoredOn < rhs.authoredOn
        } ?? []
        let completions = records.compactMap(\.completion).sorted { lhs, rhs in
            lhs.completedAt == rhs.completedAt ? lhs.id.isOrderedBefore(rhs.id) : lhs.completedAt < rhs.completedAt
        }
        let state: TaskOccurrence.State
        let statusReason: CodeableConcept?
        let others = records.filter { $0.completion == nil }
        if !completions.isEmpty {
            (state, statusReason) = (.done, nil)
        } else if case .cancelled(let reason) = others.first(where: \.isCancelled)?.status {
            (state, statusReason) = (.skipped, reason)
        } else if case .failed(let reason) = others.first?.status {
            (state, statusReason) = (.failed, reason)
        } else {
            (state, statusReason) = (.open, nil)
        }
        let seenVersionID = if let completion = completions.first {
            records.first { $0.id == completion.id }?.versionID
        } else {
            // Nothing else says which version an occurrence belongs to that the task doesn't have any more.
            version == nil ? records.first(where: \.isCancelled)?.versionID : nil
        }
        let shown = shownVersion(of: id, seenVersionID: seenVersionID, version: version)
        let shownCatalogTexts = catalogTexts?.versionID == shown?.id ? catalogTexts : nil
        return TaskOccurrence(
            id: id,
            state: state,
            title: shownCatalogTexts?.title ?? shown?.title ?? TaskDefinition.Text(id.task.value),
            instructions: shownCatalogTexts?.instructions ?? shown?.instructions,
            version: shown?.supported ?? version,
            completions: completions,
            skips: others.filter(\.isCancelled).map { TaskOccurrence.Skip(id: $0.id, authoredOn: $0.authoredOn) },
            statusReason: statusReason,
            completionPolicy: (version ?? shown?.supported)?.completionPolicy ?? .anytime,
            duration: version?.storedSchedule.duration,
            // Nothing can refer to a version with an invalid id, so another one of the task has to do.
            isOpenIfUndone: version != nil && others.isEmpty,
            shownVersionID: [shown?.id, seenVersionID, version?.id].lazy.compactMap(\.self).first(where: \.isFHIRID) ?? "",
            subject: subject
        )
    }

    /// The version whose title and instructions are shown for an occurrence.
    ///
    /// A done occurrence shows what the user saw. If that version is missing or has no title, others stand in for it.
    private func shownVersion(of id: TaskOccurrence.ID, seenVersionID: String?, version: TaskVersion?) -> StoredVersion? {
        let creating = version.flatMap { version in versions.first { $0.id == version.id } }
        guard let seenVersionID else {
            return creating
        }
        let candidates = [
            versions.first { $0.id == seenVersionID },
            creating,
            self.version(on: id.date),
            Self.latest(of: versions.filter { $0.title != nil })
        ]
        return candidates.lazy.compactMap(\.self).first { $0.title != nil }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension OccurrenceRecord {
    fileprivate var isCancelled: Bool {
        if case .cancelled = status { true } else { false }
    }
}
