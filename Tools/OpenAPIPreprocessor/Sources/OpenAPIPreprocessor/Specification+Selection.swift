//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Yams


extension Specification {
    /// The operations that Grove calls.
    static let usedOperations: Set<String> = ["createChatCompletion", "createResponse", "retrieveModel"]

    /// The schemas that Grove uses and no operation in ``usedOperations`` refers to, mostly the events of the Realtime API.
    static let usedSchemas: Set<String> = [
        "ChatCompletionRole",
        "RealtimeClientEventConversationItemCreate",
        "RealtimeClientEventInputAudioBufferAppend",
        "RealtimeClientEventInputAudioBufferCommit",
        "RealtimeClientEventResponseCreate",
        "RealtimeClientEventSessionUpdate",
        "RealtimeServerEventError"
    ]


    /// Reduces the specification to the given operations and schemas, and to the components that these refer to.
    ///
    /// The generator would otherwise create code for the complete API, which takes long to compile. Its own `filter` option
    /// does not work with the specification: it keeps the webhooks, whose schemas it removes.
    ///
    /// - Throws: ``SelectionError`` if the specification does not define one of the operations or schemas.
    mutating func select(operations: Set<String>, schemas: Set<String>) throws {
        var missingOperations = operations
        var paths: [(Node, Node)] = []
        for (path, item) in root["paths"]?.mapping ?? [:] {
            guard let item = item.mapping else {
                continue
            }
            let entries = item.filter { _, entry in
                entry["operationId"]?.stringValue.map(operations.contains) ?? true
            }
            let identifiers = entries.compactMap { $0.value["operationId"]?.stringValue }
            missingOperations.subtract(identifiers)
            if !identifiers.isEmpty {
                paths.append((path, .mapping(Node.Mapping(entries, item.tag, item.style))))
            }
        }
        guard missingOperations.isEmpty else {
            throw SelectionError.undefinedOperations(missingOperations.sorted())
        }
        let missingSchemas = schemas.filter { root["components"]?["schemas"]?[$0] == nil }
        guard missingSchemas.isEmpty else {
            throw SelectionError.undefinedSchemas(missingSchemas.sorted())
        }

        root.mapping?["paths"] = .mapping(Node.Mapping(paths))
        for key in ["tags", "webhooks", "x-oaiMeta", "x-openai-structured-output-limits"] {
            root.mapping?[key] = nil
        }
        // The examples and headings of OpenAI's own documentation.
        root.transformMappings { $0["x-oaiMeta"] = nil }
        removeUnreferencedComponents(keeping: Set(schemas.map { "#/components/schemas/\($0)" }))
    }

    private mutating func removeUnreferencedComponents(keeping references: Set<String>) {
        let components = root["components"]
        var reachable: Set<String> = []
        var pending = references.union(root["paths"]?.componentReferences ?? [])
        while let reference = pending.popFirst() {
            guard reachable.insert(reference).inserted else {
                continue
            }
            let segments = reference.split(separator: "/").suffix(2).map(String.init)
            pending.formUnion(components?[segments[0]]?[segments[1]]?.componentReferences ?? [])
        }

        root.mapping?.update("components") { components in
            for (section, content) in components {
                guard let section = section.scalar?.string, section != "securitySchemes", let content = content.mapping else {
                    continue
                }
                let entries = content.filter { name, _ in
                    reachable.contains("#/components/\(section)/\(name.scalar?.string ?? "")")
                }
                components[section] = entries.isEmpty ? nil : .mapping(Node.Mapping(entries, content.tag, content.style))
            }
        }
    }
}


extension Specification {
    enum SelectionError: Error, Equatable, CustomStringConvertible {
        case undefinedOperations([String])
        case undefinedSchemas([String])


        var description: String {
            switch self {
            case .undefinedOperations(let names):
                "The specification does not define the operations \(names.formatted())."
            case .undefinedSchemas(let names):
                "The specification does not define the schemas \(names.formatted())."
            }
        }
    }
}


extension Node {
    /// Every reference to a component in the tree, including those in a discriminator mapping.
    fileprivate var componentReferences: Set<String> {
        switch self {
        case .scalar(let scalar):
            scalar.string.wholeMatch(of: /#\/components\/[^\/\s]+\/[^\/\s]+/) == nil ? [] : [scalar.string]
        case .sequence(let sequence):
            sequence.reduce(into: []) { $0.formUnion($1.componentReferences) }
        case .mapping(let mapping):
            mapping.reduce(into: []) { $0.formUnion($1.value.componentReferences) }
        case .alias:
            []
        }
    }
}
