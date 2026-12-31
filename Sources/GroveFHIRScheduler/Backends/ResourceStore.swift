//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
package import GroveFHIRContract
import ModelsR4


/// The resources of one user as JSON, and the rules by which they change.
///
/// It gives the guarantees B4 (nothing is overwritten), B5 (a status changes once), B6 (resources stay complete) and B9 (one call is one unit)
/// for every backend that keeps the resources itself.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct ResourceStore: Sendable {
    /// Why changes had no effect.
    package struct Refusal: Error {
        package let reason: String
    }

    fileprivate enum Resource: Sendable {
        case serviceRequest(SharedResource<ServiceRequest>)
        case task(SharedResource<ModelsR4.Task>)
        case undecodable(FHIRScheduler.Snapshot.UndecodableResource)
    }

    /// A resource as JSON and decoded.
    package struct Entry: Sendable {
        package let json: LosslessJSONValue
        /// The type and the id of the resource, such as `Task/1234`.
        package let reference: String
        fileprivate let resource: Resource

        /// Decodes a resource, or returns `nil` if the JSON doesn't name a type and an id.
        package init?(_ json: LosslessJSONValue) {
            guard let type = json["resourceType"]?.text, let id = json["id"]?.text else {
                return nil
            }
            self.json = json
            self.reference = type + "/" + id
            self.resource = Resource(json)
        }

        /// Decodes a resource that a server stores under a name.
        ///
        /// - Parameters:
        ///   - json: The resource.
        ///   - reference: The type and the id that belong to the place where it is stored.
        package init(_ json: LosslessJSONValue, storedAs reference: String) {
            if let entry = Entry(json), entry.reference == reference {
                self = entry
            } else {
                let found = (json["resourceType"]?.text ?? "") + "/" + (json["id"]?.text ?? "")
                self.init(undecodable: json, storedAs: reference, reason: "It is stored as '\(reference)', but says that it is '\(found)'.")
            }
        }

        /// Keeps a resource that can't be decoded.
        package init(undecodable json: LosslessJSONValue, storedAs reference: String, reason: String) {
            self.json = json
            self.reference = reference
            self.resource = .undecodable(FHIRScheduler.Snapshot.UndecodableResource(json: json.canonicalBytes(), reason: reason))
        }
    }

    private var entries: [String: Entry] = [:]

    /// The number of resources.
    var count: Int {
        entries.count
    }

    /// All resources, in no particular order.
    package var allResources: [LosslessJSONValue] {
        entries.values.map(\.json)
    }

    package init() {}

    /// The new form of every resource that changes would change, with resources that are stored somewhere else.
    ///
    /// - Parameters:
    ///   - changes: Changes that belong together.
    ///   - current: Returns the resource that a change is about, or `nil` if there is none.
    /// - Throws: ``Refusal`` if one of the changes has no effect.
    static func result(
        of changes: [FHIRScheduler.Change],
        current: (FHIRScheduler.Change) throws -> LosslessJSONValue?
    ) throws -> [LosslessJSONValue] {
        var updated: [String: LosslessJSONValue] = [:]
        for change in changes {
            updated[change.reference] = try change.applied(to: updated[change.reference] ?? current(change))
        }
        return updated.sorted { $0.key.isOrderedBefore($1.key) }.map(\.value)
    }

    /// Stores a resource as it is, and replaces an existing one with the same type and id.
    ///
    /// - Returns: `false` if the JSON doesn't name a type and an id.
    @discardableResult
    package mutating func load(_ json: LosslessJSONValue) -> Bool {
        guard let entry = Entry(json) else {
            return false
        }
        load(entry)
        return true
    }

    /// Stores resources as they are, and replaces existing ones with the same type and id.
    package mutating func load(_ updated: [Entry]) {
        for entry in updated {
            load(entry)
        }
    }

    private mutating func load(_ entry: Entry) {
        entries[entry.reference] = entry
    }

    /// Removes resources that a server doesn't have any more.
    package mutating func remove(where isRemoved: (_ reference: String) -> Bool) {
        entries = entries.filter { !isRemoved($0.key) }
    }

    /// A stored resource.
    package func entry(_ reference: String) -> Entry? {
        entries[reference]
    }

    /// The JSON of a resource.
    func json(of reference: String) -> LosslessJSONValue? {
        entries[reference]?.json
    }

    /// Applies changes that belong together: all of them, or none if one of them has no effect.
    ///
    /// - Returns: The new form of every resource that has changed.
    @discardableResult
    package mutating func apply(_ changes: [FHIRScheduler.Change]) throws -> [Entry] {
        let updated = try result(of: changes)
        load(updated)
        return updated
    }

    /// The new form of every resource that changes would change, without changing anything yet.
    ///
    /// - Throws: ``Refusal`` if one of the changes has no effect.
    package func result(of changes: [FHIRScheduler.Change]) throws -> [Entry] {
        try Self.result(of: changes) { entries[$0.reference]?.json }.compactMap(Entry.init)
    }

    /// Creates a snapshot of all resources.
    package func snapshot(generation: Int, isCaughtUp: Bool = true, unconfirmed: Set<String> = []) -> FHIRScheduler.Snapshot {
        FHIRScheduler.Snapshot(generation: generation, entries: entries.values, isCaughtUp: isCaughtUp, unconfirmed: unconfirmed)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler.Snapshot {
    /// Creates a snapshot of resources that are decoded already.
    init(generation: Int, entries: some Sequence<ResourceStore.Entry>, isCaughtUp: Bool = true, unconfirmed: Set<String> = []) {
        var serviceRequests: [ServiceRequest] = []
        var tasks: [ModelsR4.Task] = []
        var undecodable: [UndecodableResource] = []
        for entry in entries {
            switch entry.resource {
            case .serviceRequest(let serviceRequest):
                serviceRequests.append(serviceRequest.resource)
            case .task(let task):
                tasks.append(task.resource)
            case .undecodable(let resource):
                undecodable.append(resource)
            }
        }
        self.init(
            generation: generation,
            serviceRequests: serviceRequests,
            tasks: tasks,
            undecodable: undecodable,
            isCaughtUp: isCaughtUp,
            unconfirmed: unconfirmed
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ResourceStore.Resource {
    fileprivate init(_ json: LosslessJSONValue) {
        let data = json.canonicalBytes()
        do {
            try json.checkWhatFHIRModelsHides()
            switch json["resourceType"]?.text {
            case "ServiceRequest":
                self = .serviceRequest(SharedResource(try JSONDecoder().decode(ServiceRequest.self, from: data)))
            case "Task":
                self = .task(SharedResource(try JSONDecoder().decode(ModelsR4.Task.self, from: data)))
            case let type:
                self = .undecodable(FHIRScheduler.Snapshot.UndecodableResource(json: data, reason: "The scheduler doesn't use resources of the type '\(type ?? "")'."))
            }
        } catch {
            let reason = (error as? UnsupportedFormat)?.reason ?? String(describing: error)
            self = .undecodable(FHIRScheduler.Snapshot.UndecodableResource(json: data, reason: reason))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler.Change {
    /// The change that leads to the form of a resource, or `nil` if there is none.
    package init?(leadingTo entry: ResourceStore.Entry) {
        switch entry.resource {
        case .serviceRequest(let shared):
            let lastDay = entry.json["occurrenceTiming"]?["repeat"]?["boundsPeriod"]?["end"]?.text.flatMap { LocalDate($0) }
            self.init(leadingTo: shared.resource, lastDay: lastDay)
        case .task(let shared):
            self.init(leadingTo: shared.resource)
        case .undecodable:
            return nil
        }
    }

    private init?(leadingTo serviceRequest: ServiceRequest, lastDay: LocalDate?) {
        let id = serviceRequest.id?.value?.string ?? ""
        let mark = serviceRequest.extensions(named: SchedulerFormat.Extension.endedBy).last
        let part = mark?.extensions(named: SchedulerFormat.Part.change).first
        let change: String? = if case .id(let id) = part?.value { id.value?.string } else { nil }
        switch (serviceRequest.status.value, try? FHIRScheduler.TaskSetRevision.end(of: serviceRequest), change) {
        case (.active, _, _):
            self = .create(serviceRequest)
        case let (.revoked, revision?, change?):
            guard let lastDay else {
                return nil
            }
            self = .end(serviceRequest: id, lastDay: lastDay, revision: revision, change: change)
        case let (.enteredInError, revision?, change?):
            self = .void(serviceRequest: id, revision: revision, change: change)
        default:
            return nil
        }
    }

    private init?(leadingTo task: ModelsR4.Task) {
        switch (task.status.value, task.lastModified?.value) {
        case (.completed, _): self = .complete(task)
        case (.cancelled, _): self = .skip(task)
        case let (.enteredInError, time?): self = .undo(task: task.id?.value?.string ?? "", at: time)
        default: return nil
        }
    }

    /// The JSON of the resource after this change. Only the fields that belong to the change are different.
    fileprivate func applied(to current: LosslessJSONValue?) throws -> LosslessJSONValue {
        switch self {
        case .create(let serviceRequest):
            return try created(LosslessJSONValue(encoding: serviceRequest), insteadOf: current)
        case .complete(let task), .skip(let task):
            return try created(LosslessJSONValue(encoding: task), insteadOf: current)
        case let .end(_, lastDay, revision, change):
            var json = try checked(current, hasStatus: [RequestStatus.active.rawValue])
            json["status"] = .string(RequestStatus.revoked.rawValue)
            json["occurrenceTiming"]?["repeat"]?["boundsPeriod"]?["end"] = .string(lastDay.description)
            try json.appendEnd(by: revision, change: change)
            return json
        case let .void(_, revision, change):
            var json = try checked(current, hasStatus: [RequestStatus.active.rawValue])
            json["status"] = .string(RequestStatus.enteredInError.rawValue)
            try json.appendEnd(by: revision, change: change)
            return json
        case .undo(_, let time):
            var json = try checked(current, hasStatus: [TaskStatus.completed.rawValue, TaskStatus.cancelled.rawValue])
            json["status"] = .string(TaskStatus.enteredInError.rawValue)
            json["lastModified"] = .string(time.description)
            return json
        }
    }

    private func created(_ json: LosslessJSONValue, insteadOf current: LosslessJSONValue?) throws -> LosslessJSONValue {
        guard current == nil else {
            throw ResourceStore.Refusal(reason: "\(reference) exists already.")
        }
        guard json["id"]?.text?.isFHIRID == true else {
            throw ResourceStore.Refusal(reason: "The resource has no valid id.")
        }
        return json
    }

    private func checked(_ current: LosslessJSONValue?, hasStatus statuses: [String]) throws -> LosslessJSONValue {
        guard let current else {
            throw ResourceStore.Refusal(reason: "\(reference) doesn't exist.")
        }
        guard let status = current["status"]?.text, statuses.contains(status) else {
            let expected = statuses.joined(separator: "' or '")
            throw ResourceStore.Refusal(reason: "The status of \(reference) is '\(current["status"]?.text ?? "")', not '\(expected)'.")
        }
        return current
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LosslessJSONValue {
    fileprivate mutating func appendEnd(by revision: FHIRScheduler.TaskSetRevision, change: String) throws {
        let endedBy = try LosslessJSONValue(encoding: revision.fhirExtension(SchedulerFormat.Extension.endedBy, change: change))
        self["extension"] = .array((self["extension"]?.elements ?? []) + [endedBy])
    }
}
