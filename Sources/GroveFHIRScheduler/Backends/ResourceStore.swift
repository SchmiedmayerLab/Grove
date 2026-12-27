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


/// The resources of one user as JSON, and the rules by which they change.
///
/// It gives the guarantees B4 (nothing is overwritten), B5 (a status changes once), B6 (resources stay complete) and B9 (one call is one unit)
/// for every backend that keeps the resources itself.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ResourceStore: Sendable {
    /// Why changes had no effect.
    struct Refusal: Error {
        let reason: String
    }

    fileprivate enum Resource: Sendable {
        case serviceRequest(ServiceRequest)
        case task(ModelsR4.Task)
        case undecodable(UndecodableResource)
    }

    private struct Entry: Sendable {
        let json: LosslessJSONValue
        let resource: Resource
    }

    private var entries: [String: Entry] = [:]

    /// The number of resources.
    var count: Int {
        entries.count
    }

    /// The JSON of all resources, in the order of their references.
    var allJSON: [LosslessJSONValue] {
        entries.sorted { $0.key.isOrderedBefore($1.key) }.map(\.value.json)
    }

    /// Stores a resource as it is, and replaces an existing one with the same type and id.
    ///
    /// - Returns: `false` if the JSON doesn't name a type and an id.
    @discardableResult
    mutating func load(_ json: LosslessJSONValue) -> Bool {
        guard let type = json["resourceType"]?.text, let id = json["id"]?.text else {
            return false
        }
        entries[type + "/" + id] = Entry(json: json, resource: Resource(json))
        return true
    }

    /// The JSON of a resource.
    func json(of reference: String) -> LosslessJSONValue? {
        entries[reference]?.json
    }

    /// Applies changes that belong together: all of them, or none if one of them has no effect.
    ///
    /// - Returns: The new JSON of every resource that has changed.
    mutating func apply(_ changes: [SchedulerChange]) throws -> [LosslessJSONValue] {
        var updated: [String: LosslessJSONValue] = [:]
        for change in changes {
            let current = updated[change.reference] ?? entries[change.reference]?.json
            updated[change.reference] = try change.applied(to: current)
        }
        let json = updated.sorted { $0.key.isOrderedBefore($1.key) }.map(\.value)
        for resource in json {
            load(resource)
        }
        return json
    }

    /// Creates a snapshot of all resources.
    func snapshot(number: Int, isCaughtUp: Bool = true, unconfirmed: Set<String> = []) -> SchedulerSnapshot {
        var snapshot = SchedulerSnapshot(number: number, isCaughtUp: isCaughtUp, unconfirmed: unconfirmed)
        for entry in entries.values {
            switch entry.resource {
            case .serviceRequest(let serviceRequest):
                snapshot.serviceRequests.append(serviceRequest)
            case .task(let task):
                snapshot.tasks.append(task)
            case .undecodable(let resource):
                snapshot.undecodable.append(resource)
            }
        }
        return snapshot
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ResourceStore.Resource {
    fileprivate init(_ json: LosslessJSONValue) {
        let data = json.canonicalBytes()
        do {
            switch json["resourceType"]?.text {
            case "ServiceRequest":
                self = .serviceRequest(try JSONDecoder().decode(ServiceRequest.self, from: data))
            case "Task":
                self = .task(try JSONDecoder().decode(ModelsR4.Task.self, from: data))
            case let type:
                self = .undecodable(UndecodableResource(json: data, reason: "The scheduler doesn't use resources of the type '\(type ?? "")'."))
            }
        } catch {
            self = .undecodable(UndecodableResource(json: data, reason: String(describing: error)))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerChange {
    /// The JSON of the resource after this change. Only the fields that belong to the change are different.
    fileprivate func applied(to current: LosslessJSONValue?) throws -> LosslessJSONValue {
        switch self {
        case .create(let serviceRequest):
            guard current == nil else {
                throw ResourceStore.Refusal(reason: "\(reference) exists already.")
            }
            return try LosslessJSONValue(encoding: serviceRequest)
        case .complete(let task):
            guard current == nil else {
                throw ResourceStore.Refusal(reason: "\(reference) exists already.")
            }
            return try LosslessJSONValue(encoding: task)
        case let .end(_, lastDay, revision):
            var json = try checked(current, hasStatus: RequestStatus.active.rawValue)
            json["status"] = .string(RequestStatus.revoked.rawValue)
            json["occurrenceTiming"]?["repeat"]?["boundsPeriod"]?["end"] = .string(lastDay.description)
            try json.appendEnd(by: revision)
            return json
        case .void(_, let revision):
            var json = try checked(current, hasStatus: RequestStatus.active.rawValue)
            json["status"] = .string(RequestStatus.enteredInError.rawValue)
            try json.appendEnd(by: revision)
            return json
        case .undo(_, let time):
            var json = try checked(current, hasStatus: TaskStatus.completed.rawValue)
            json["status"] = .string(TaskStatus.enteredInError.rawValue)
            json["lastModified"] = .string(time.description)
            return json
        }
    }

    private func checked(_ current: LosslessJSONValue?, hasStatus status: String) throws -> LosslessJSONValue {
        guard let current else {
            throw ResourceStore.Refusal(reason: "\(reference) doesn't exist.")
        }
        guard current["status"]?.text == status else {
            throw ResourceStore.Refusal(reason: "The status of \(reference) is '\(current["status"]?.text ?? "")', not '\(status)'.")
        }
        return current
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LosslessJSONValue {
    fileprivate mutating func appendEnd(by revision: TaskSetRevision) throws {
        let endedBy = try LosslessJSONValue(encoding: revision.fhirExtension(SchedulerFormat.Extension.endedBy))
        self["extension"] = .array((self["extension"]?.elements ?? []) + [endedBy])
    }
}
