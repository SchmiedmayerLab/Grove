//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


import Foundation
package import GroveFHIRContract
package import GroveFHIRScheduler


/// A small server for the tests, and an example of what a custom server has to do.
///
/// It keeps the resources of all users in memory, and knows nothing about tasks. The rules are the ones in the section "Custom server" in
/// `docs/fhir-scheduler/backends.md`.
@available(iOS 18, macOS 15, watchOS 11, *)
package actor TestServer {
    private struct Resource {
        /// Increases with everything that is stored for the user. Whoever knows the last number can ask for what is new.
        let number: Int
        let json: LosslessJSONValue
    }

    private struct Refusal: Error {
        let reason: String
    }

    private var resources: [String: [String: Resource]] = [:]
    private var lastNumber = 0
    /// Is a part of every cursor, so that a server without its data recognizes old ones.
    private var epoch = UUID()
    private let pageSize: Int
    /// Refuses changes for which this returns `true`.
    private var refusal: (@Sendable (FHIRScheduler.Change) -> Bool)?
    private var devices: [ManualServerBackend] = []
    /// The requests that were answered.
    package private(set) var log: [String] = []

    /// - Parameter pageSize: The largest number of resources in one answer.
    package init(pageSize: Int = 100) {
        self.pageSize = pageSize
    }

    private static func answer(_ status: Int, _ body: [String: LosslessJSONValue]) -> HTTPServerClient.Response {
        HTTPServerClient.Response(status: status, body: LosslessJSONValue.object(body).canonicalBytes())
    }

    /// Answers a request. The token of a user is their id.
    package func respond(to request: HTTPServerClient.Request) -> HTTPServerClient.Response {
        let response = response(to: request)
        log.append("\(request.method) \(response.status)")
        return response
    }

    private func response(to request: HTTPServerClient.Request) -> HTTPServerClient.Response {
        let parts = request.path.split(separator: "?", maxSplits: 1)
        let path = parts[0].split(separator: "/").map(String.init)
        guard path.count == 4, path[0] == "users", path[2] == "scheduler", path[3] == "changes" else {
            return HTTPServerClient.Response(status: 404)
        }
        guard request.token == path[1] else {
            return Self.answer(403, ["reason": .string("The token doesn't belong to this user.")])
        }
        switch request.method {
        case "POST":
            do {
                try store(request.body, for: path[1])
                return Self.answer(200, [:])
            } catch let refusal as Refusal {
                return Self.answer(409, ["reason": .string(refusal.reason)])
            } catch {
                return Self.answer(400, ["reason": .string("The request can't be read: \(error)")])
            }
        case "GET":
            let cursor = parts.count > 1 ? parts[1].split(separator: "=").last.map(String.init)?.removingPercentEncoding : nil
            return changes(after: cursor, for: path[1])
        default:
            return HTTPServerClient.Response(status: 405)
        }
    }

    /// Stores all resources of a request, or none. Nothing else happens for this user in between, so the numbers are visible in their order.
    private func store(_ body: Data, for user: String) throws {
        let writes = try LosslessJSONValue(parsing: body)["changes"]?.elements ?? []
        let stored = resources[user] ?? [:]
        let new = try writes.map { write in
            guard let json = write["resource"], let reference = json.reference else {
                throw Refusal(reason: "A resource has no type or no id.")
            }
            return (reference, json, write["expectedStatuses"]?.elements.compactMap(\.text) ?? [])
        }
        // The answer to an earlier request got lost.
        if new.allSatisfy({ stored[$0.0]?.json.isKept(as: $0.1) == true }) {
            return
        }
        for (reference, json, expectedStatuses) in new {
            let status = stored[reference]?.json["status"]?.text
            if expectedStatuses.isEmpty, stored[reference] != nil {
                throw Refusal(reason: "\(reference) exists already.")
            } else if !expectedStatuses.isEmpty, !expectedStatuses.contains(status ?? "") {
                throw Refusal(reason: "The status of \(reference) is '\(status ?? "")', not '\(expectedStatuses.joined(separator: "' or '"))'.")
            } else if let refusal, let change = ResourceStore.Entry(json).flatMap(FHIRScheduler.Change.init(leadingTo:)), refusal(change) {
                throw Refusal(reason: "The rules of the server don't allow this.")
            }
        }
        for (reference, json, _) in new {
            lastNumber += 1
            resources[user, default: [:]][reference] = Resource(number: lastNumber, json: json)
        }
    }

    private func changes(after cursor: String?, for user: String) -> HTTPServerClient.Response {
        var last = 0
        if let cursor {
            let parts = cursor.split(separator: "/")
            guard parts.count == 2, parts[0] == epoch.uuidString, let number = Int(parts[1]) else {
                return HTTPServerClient.Response(status: 410)
            }
            last = number
        }
        let new = (resources[user] ?? [:]).values.filter { $0.number > last }.sorted { $0.number < $1.number }
        let page = new.prefix(pageSize)
        return Self.answer(200, [
            "resources": .array(page.map(\.json)),
            "cursor": .string("\(epoch.uuidString)/\(page.last?.number ?? last)"),
            "hasMore": .boolean(page.count < new.count)
        ])
    }
}


// MARK: What a test can do

@available(iOS 18, macOS 15, watchOS 11, *)
extension TestServer {
    package func add(_ device: ManualServerBackend) {
        devices.append(device)
    }

    /// Tells all devices of the test that there is something new.
    package func push() async {
        for device in devices {
            await device.pull()
        }
    }

    /// Refuses changes from now on, as a server with rules of its own does.
    package func refuse(_ refusal: (@Sendable (FHIRScheduler.Change) -> Bool)?) {
        self.refusal = refusal
    }

    /// All resources of a user, by their type and id.
    package func resources(of user: String = "x") -> [String: LosslessJSONValue] {
        (resources[user] ?? [:]).mapValues(\.json)
    }

    /// Stores a resource that the server or someone else has written, whatever is stored already.
    package func write(_ json: LosslessJSONValue, for user: String = "x") {
        guard let reference = json.reference else {
            return
        }
        lastNumber += 1
        resources[user, default: [:]][reference] = Resource(number: lastNumber, json: json)
    }

    /// Goes back to the state of a backup, or deletes everything if it is empty. All cursors are invalid afterwards.
    package func restore(_ backup: [String: LosslessJSONValue], for user: String) {
        epoch = UUID()
        resources[user] = [:]
        for (_, json) in backup.sorted(by: { $0.key < $1.key }) {
            write(json, for: user)
        }
    }
}


extension LosslessJSONValue {
    /// The type and the id of a resource, such as `Task/1234`.
    fileprivate var reference: String? {
        guard let type = self["resourceType"]?.text, let id = self["id"]?.text else {
            return nil
        }
        return type + "/" + id
    }
}
