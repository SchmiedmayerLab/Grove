//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Yams


extension Specification {
    /// Adds the missing `discriminator.mapping` to the `oneOf` unions with the given names.
    ///
    /// Without a mapping, the generated code compares the discriminator with the schema names, such as `FunctionTool`. The API
    /// sends other values, such as `function`, so decoding fails. The values come from the discriminator property of each member.
    ///
    /// - Parameter unions: The names of component schemas, or of the properties that contain an inline union.
    mutating func addDiscriminatorMappings(to unions: Set<String>) {
        let specification = self
        root.transformMappings { parent in
            for union in unions {
                parent.update(union) { union in
                    guard let members = union["oneOf"]?.sequence,
                          let property = union["discriminator"]?["propertyName"]?.stringValue,
                          union["discriminator"]?["mapping"] == nil else {
                        return
                    }
                    let mapping = specification.discriminatorMapping(of: members, property: property)
                    if !mapping.isEmpty {
                        union.update("discriminator") { $0["mapping"] = .mapping(mapping) }
                    }
                }
            }
        }
    }

    /// Removes every `discriminator` whose `mapping` is missing or does not cover all members of the union.
    ///
    /// The generated code would only accept the schema names as the values of the other members, and the API never sends those.
    /// Without a discriminator, the generated code uses the first member that decodes. In the answers of the API, the `type` of
    /// a member only matches its own value. The input items of a request are less strict, but Grove only encodes them.
    mutating func removeIncompleteDiscriminators() {
        root.transformMappings { union in
            guard let discriminator = union["discriminator"], discriminator["propertyName"] != nil else {
                return
            }
            let members = (union["oneOf"] ?? union["anyOf"])?.array().compactMap { $0["$ref"] } ?? []
            let mapped = discriminator["mapping"]?.mapping.map { Array($0.values) } ?? []
            if mapped.isEmpty || !Set(members).isSubset(of: mapped) {
                union["discriminator"] = nil
            }
        }
    }

    private func discriminatorMapping(of members: Node.Sequence, property: String) -> Node.Mapping {
        var mapping: Node.Mapping = [:]
        for member in members {
            guard let reference = member["$ref"] else {
                continue
            }
            for value in discriminatorValues(of: member, property: property) where mapping[value] == nil {
                mapping[value] = reference
            }
        }
        return mapping
    }

    /// The values that `property` can have in `schema`, looking through references and the members of `allOf`.
    private func discriminatorValues(of schema: Node, property: String, visited: Set<String> = []) -> [Node] {
        if let reference = schema["$ref"]?.stringValue {
            guard !visited.contains(reference), let schema = resolve(reference) else {
                return []
            }
            return discriminatorValues(of: schema, property: property, visited: visited.union([reference]))
        }
        if let definition = schema["properties"]?[property] {
            if let values = definition["enum"]?.array(), !values.isEmpty {
                return values
            }
            if let value = [definition["const"], definition["default"]].compactMap(\.self).first(where: { $0.stringValue != nil }) {
                return [value]
            }
        }
        return schema["allOf"]?.array().lazy
            .map { discriminatorValues(of: $0, property: property, visited: visited) }
            .first { !$0.isEmpty } ?? []
    }

    private func resolve(_ reference: String) -> Node? {
        guard reference.hasPrefix("#/") else {
            return nil
        }
        return reference.dropFirst(2).split(separator: "/").reduce(root as Node?) { node, segment in
            node?[String(segment)]
        }
    }
}
