//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Yams


extension Specification {
    /// Removes deprecated operations, schemas, parameters and properties, whose generated code causes deprecation warnings.
    ///
    /// - Returns: The references to the removed component schemas, for ``removeReferences(to:)``.
    mutating func removeDeprecated() -> Set<String> {
        func isDeprecated(_ mapping: Node.Mapping) -> Bool {
            mapping["deprecated"].map { !$0.isEmptyValue } ?? false
        }

        var removedSchemas: Set<String> = []
        for (name, schema) in root["components"]?["schemas"]?.mapping ?? [:] {
            if let name = name.scalar?.string, let schema = schema.mapping, isDeprecated(schema) {
                removedSchemas.insert("#/components/schemas/\(name)")
            }
        }

        let paths = root["paths"]?.pruned(removing: isDeprecated)
        root.mapping?["paths"] = paths
        root.mapping?.update("components") { components in
            for section in ["parameters", "requestBodies", "responses", "schemas"] {
                components[section] = components[section]?.pruned(removing: isDeprecated)
            }
        }
        return removedSchemas
    }

    /// Removes the references to schemas that ``removeDeprecated()`` removed.
    mutating func removeReferences(to removedSchemas: Set<String>) {
        root = root.pruned { mapping in
            mapping["$ref"]?.stringValue.map(removedSchemas.contains) ?? false
        } ?? root
    }

    /// Removes the documented responses of every operation other than the successful ones.
    ///
    /// The generated code then reports each error as `undocumented` with its status code, which Grove maps to its own errors.
    /// The specification only documents some of the errors, and a documented one would be a separate case for every status.
    mutating func removeErrorResponses() {
        root.mapping?.update("paths") { paths in
            paths.transformValues { item in
                item.mapping?.transformValues { operation in
                    operation.mapping?.update("responses") { responses in
                        for status in responses.keys where status.scalar?.string.hasPrefix("2") != true {
                            responses[status] = nil
                        }
                    }
                }
            }
        }
    }

    /// Removes properties that can only be `null`, which is what remains of a nullable property whose type is deprecated.
    mutating func removeNullOnlyProperties() {
        func isNull(_ node: Node) -> Bool {
            node["type"]?.stringValue == "null"
        }

        updateSchemas { schema in
            for (name, property) in schema["properties"]?.mapping ?? [:] {
                let alternatives = property["anyOf"]?.array() ?? []
                guard isNull(property) || (!alternatives.isEmpty && alternatives.allSatisfy(isNull)) else {
                    continue
                }
                schema.update("properties") { $0[name] = nil }
                schema.required.removeAll { $0 == name }
            }
        }
    }

    /// Removes names from `required` that `properties` does not define.
    ///
    /// The specification requires some properties that it never defines, or that were deprecated and removed.
    mutating func removeUndefinedRequiredProperties() {
        root.transformMappings { schema in
            guard schema["required"]?.sequence != nil, let properties = schema["properties"]?.mapping else {
                return
            }
            let names = Set(properties.keys.compactMap { $0.scalar?.string })
            schema.required.removeAll { name in
                !(name.stringValue.map(names.contains) ?? false)
            }
        }
    }
}
