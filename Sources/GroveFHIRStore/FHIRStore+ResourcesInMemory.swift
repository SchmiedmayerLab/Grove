//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


extension FHIRStore {
    /// All resources of some types, kept in memory in the form in which they are needed.
    ///
    /// This always shows what is stored, also if somebody else stores something: ``all()`` asks the database for what is new. Only this is decoded, because
    /// decoding everything takes long. Get one with ``FHIRStore/keepInMemory(_:decodedBy:)``.
    package actor ResourcesInMemory<Value: Sendable> {
        /// What was stored at one moment.
        package struct Contents: Sendable {
            /// One value for every resource, in no particular order.
            package let values: [Value]
            /// The largest ``FHIRStore/Resource/change`` of these resources, or 0 if there are none. As long as it is the same, nothing has changed.
            package let lastChange: Int
        }

        private struct Key: Hashable {
            let type: String
            let id: String
        }

        /// Where the resources are stored.
        nonisolated package let store: FHIRStore
        private let types: Set<String>
        private let decode: @Sendable ([Resource]) async -> [Value]
        private var loaded: [Key: (change: Int, value: Value)] = [:]
        private var lastChange = 0

        fileprivate init(_ store: FHIRStore, types: Set<String>, decode: @escaping @Sendable ([Resource]) async -> [Value]) {
            self.store = store
            self.types = types
            self.decode = decode
        }

        /// Everything that is stored now.
        package func all() async throws -> Contents {
            await load(try await store.resources(changedAfter: lastChange, types: types))
        }

        /// Reads and stores resources in one step, like ``FHIRStore/update(_:)``.
        ///
        /// - Parameter body: Reads what it needs to know, and stores resources. If it throws an error, nothing is stored.
        /// - Returns: Everything that is stored afterwards.
        /// - Throws: An error if nothing was stored.
        package func update(_ body: @Sendable (Transaction) throws -> Void) async throws -> Contents {
            let new = try await store.update { [lastChange, types] transaction in
                try body(transaction)
                // This is part of the same step, because an error after it would look as if nothing was stored.
                return try transaction.resources(changedAfter: lastChange, types: types)
            }
            return await load(new)
        }

        private func load(_ new: [Resource]) async -> Contents {
            let values = await decode(new)
            precondition(values.count == new.count, "Every resource needs a value.")
            for (resource, value) in zip(new, values) {
                let key = Key(type: resource.type, id: resource.id)
                // Another call can have been faster, and have loaded a newer one.
                if resource.change > loaded[key]?.change ?? 0 {
                    loaded[key] = (resource.change, value)
                }
            }
            lastChange = max(lastChange, new.last?.change ?? 0)
            return Contents(values: loaded.values.map(\.value), lastChange: lastChange)
        }
    }

    /// Keeps all resources of some types in memory.
    ///
    /// - Parameters:
    ///   - types: The types, such as `Task`. Resources of other types are left out. Pass nothing for all types.
    ///   - decode: Creates a value for every resource, in the same order. It is only called for resources that are new or have changed.
    package func keepInMemory<Value>(
        _ types: Set<String>,
        decodedBy decode: @escaping @Sendable ([Resource]) async -> [Value]
    ) -> ResourcesInMemory<Value> {
        ResourcesInMemory(self, types: types, decode: decode)
    }
}
