//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
import GRDB


extension FHIRStore {
    /// A FHIR resource as JSON.
    package struct Resource: Hashable, Sendable {
        /// The type, such as `Task`.
        package let type: String
        /// The id, which no other resource of the same type has.
        package let id: String
        /// The complete resource, exactly as it was stored.
        package let json: Data
        /// When the resource was stored, as a number that is larger than those of all resources that were stored before it.
        ///
        /// It is 0 for a resource that doesn't come from a store.
        package let change: Int

        /// Creates a resource that can be stored.
        ///
        /// - Throws: An error if the text isn't JSON, or doesn't say which type and id the resource has.
        package init(json: Data) throws {
            let key = try JSONDecoder().decode(Key.self, from: json)
            self.type = key.resourceType
            self.id = key.id
            self.json = json
            self.change = 0
        }

        fileprivate init(_ row: Row) throws {
            type = try row.decode(forColumn: "type")
            id = try row.decode(forColumn: "id")
            json = try row.decode(forColumn: "json")
            change = try row.decode(forColumn: "change")
        }

        // periphery:ignore - the scheduler decodes resources in its own way
        /// Decodes the resource, for example as a type from FHIRModels. What that type doesn't know is missing in the result.
        package func decoded<Model: Decodable>(as type: Model.Type = Model.self) throws -> Model {
            try JSONDecoder().decode(type, from: json)
        }
    }
}


extension FHIRStore.Resource {
    private struct Key: Decodable {
        let resourceType: String
        let id: String
    }
}


extension FHIRStore {
    /// Reads and stores resources as part of ``FHIRStore/update(_:)``.
    package struct Transaction {
        fileprivate let database: Database

        init(database: Database) {
            self.database = database
        }

        /// The resource with this type and id, or `nil` if there is none.
        package func resource(_ type: String, id: String) throws -> Resource? {
            // With a cursor, because `Row.fetchOne` makes a copy, in which it replaces bytes that aren't valid UTF-8.
            try Row.fetchCursor(database, sql: "SELECT * FROM resource WHERE type = ? AND id = ?", arguments: [type, id]).map(Resource.init).next()
        }

        /// The resources that were stored after a change, in the order in which they were stored.
        ///
        /// - Parameters:
        ///   - change: The ``Resource/change`` of the last resource that is known already, or 0 for all resources.
        ///   - types: The types of the resources, or nothing for all types.
        package func resources(changedAfter change: Int, types: Set<String> = []) throws -> [Resource] {
            var sql = "SELECT * FROM resource WHERE change > ?"
            var arguments: StatementArguments = [change]
            if !types.isEmpty {
                // The `+` keeps SQLite from going through all resources of these types to find the few new ones.
                sql += " AND +type IN (\(databaseQuestionMarks(count: types.count)))"
                arguments += StatementArguments(types)
            }
            return try Array(Row.fetchCursor(database, sql: sql + " ORDER BY change", arguments: arguments).map(Resource.init))
        }

        /// Stores resources, and replaces those with the same type and id.
        package func save(_ resources: [Resource]) throws {
            for resource in resources {
                // `String(data:encoding:)` would leave out a byte order mark.
                let json = String(decoding: resource.json, as: UTF8.self)
                guard json.utf8.elementsEqual(resource.json) else {
                    throw CocoaError(.fileWriteInapplicableStringEncoding)
                }
                try database.execute(
                    sql: "INSERT OR REPLACE INTO resource (type, id, json) VALUES (?, ?, ?)",
                    arguments: [resource.type, resource.id, json]
                )
            }
        }
    }
}
