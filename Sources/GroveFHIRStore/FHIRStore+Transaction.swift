//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GRDB
package import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRStore {
    /// Reads and stores resources as part of ``FHIRStore/read(_:)`` or ``FHIRStore/update(_:)``.
    package final class Transaction {
        private let database: Database
        private let encoder = JSONEncoder()
        private let decoder = JSONDecoder()
        /// Contains what this transaction has read. The store only takes it over if the transaction succeeds.
        private(set) var caches: [ResourceType: Cache]

        /// The number of the last change. As long as it is the same, nothing in the store has changed.
        package var lastChange: Int {
            get throws {
                try Int.fetchOne(database, sql: "SELECT MAX(change) FROM resource") ?? 0
            }
        }

        init(database: Database, caches: [ResourceType: Cache]) {
            self.database = database
            self.caches = caches
            // The same resource always becomes the same text.
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        }

        /// The resource with this type and id, or `nil` if there is none.
        package func resource<R: Resource>(_ type: R.Type = R.self, id: String) throws -> R? {
            try resources(type, where: "type = \(type.resourceType.rawValue) AND id = \(id)").first?.resource
        }

        /// All resources of a type, in no particular order.
        package func resources<R: Resource>(_ type: R.Type = R.self) throws -> [R] {
            guard var cache = caches[type.resourceType] else {
                return try resources(type, changedAfter: 0).map(\.resource)
            }
            let lastChange = try lastChange
            if cache.lastChange < lastChange {
                for (id, resource) in try resources(type, changedAfter: cache.lastChange) {
                    cache.resources[id] = resource
                }
                cache.lastChange = lastChange
                caches[type.resourceType] = cache
            }
            return cache.resources.values.compactMap { $0 as? R }
        }

        /// Stores resources, and replaces those with the same type and id.
        ///
        /// - Throws: ``InvalidResource`` if a resource has no id, or isn't valid. Nothing is stored then if the caller passes on the error.
        package func save<R: Resource>(_ resources: some Collection<R>) throws {
            for resource in resources {
                guard let id = resource.id?.value?.string, !id.isEmpty else {
                    throw InvalidResource(description: "A resource of the type '\(R.resourceType.rawValue)' has no id.")
                }
                let json = try encoder.encode(resource)
                // FHIRModels also writes resources that it can't read, for example if a status has no value.
                _ = try decode(R.self, id: id, from: json)
                try database.execute(
                    sql: "INSERT OR REPLACE INTO resource (type, id, json) VALUES (?, ?, ?)",
                    arguments: [R.resourceType.rawValue, id, String(decoding: json, as: UTF8.self)]
                )
            }
        }

        /// The resources of a type that were stored after a change, or all of them if the change is 0.
        private func resources<R: Resource>(_ type: R.Type, changedAfter change: Int) throws -> [(id: String, resource: R)] {
            // The `+` keeps SQLite from going through all resources of the type to find the few new ones.
            try resources(
                type,
                where: change == 0 ? "type = \(type.resourceType.rawValue)" : "change > \(change) AND +type = \(type.resourceType.rawValue)"
            )
        }

        private func resources<R: Resource>(_ type: R.Type, where condition: SQL) throws -> [(id: String, resource: R)] {
            let rows = try SQLRequest<Row>(literal: "SELECT id, json FROM resource WHERE \(condition)").fetchCursor(database)
            return try Array(rows.map { row in
                let id = try row.decode(String.self, atIndex: 0)
                return (id, try self.decode(type, id: id, from: row.decode(Data.self, atIndex: 1)))
            })
        }

        private func decode<R: Resource>(_ type: R.Type, id: String, from json: Data) throws -> R {
            let resource: R
            do {
                resource = try decoder.decode(type, from: json)
            } catch {
                throw InvalidResource(description: "\(type.resourceType.rawValue)/\(id) isn't a valid resource: \(error)")
            }
            // Whoever changes the resource and saves it would replace another one.
            guard resource.id?.value?.string == id else {
                throw InvalidResource(description: "\(type.resourceType.rawValue)/\(id) says that it has the id '\(resource.id?.value?.string ?? "")'.")
            }
            return resource
        }
    }
}
