//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Yams


extension Node {
    /// Whether the node is `null`, `false`, `0` or an empty string.
    var isEmptyValue: Bool {
        guard case .scalar(let scalar) = self else {
            return false
        }
        return switch Tag.Name(rawValue: tag.rawValue) {
        case .null:
            true
        case .int, .float:
            Double(scalar.string) == 0
        default:
            isFalse || scalar.string.isEmpty
        }
    }

    var isTrue: Bool {
        tag == Tag(.bool) && scalar?.string.lowercased() == "true"
    }

    var isFalse: Bool {
        tag == Tag(.bool) && scalar?.string.lowercased() == "false"
    }

    /// The text of a string scalar; `nil` for a number, a boolean, `null`, a date or a collection.
    var stringValue: String? {
        tag == Tag(.str) ? scalar?.string : nil
    }


    /// A string that is quoted, so no reader takes `null` or a number for anything else.
    static func quoted(_ string: String) -> Node {
        Node(string, Tag(.str), .doubleQuoted)
    }


    /// Applies `transform` to every mapping in the tree, innermost first.
    mutating func transformMappings(_ transform: (inout Mapping) -> Void) {
        switch self {
        case .sequence(var sequence):
            for index in sequence.indices {
                sequence[index].transformMappings(transform)
            }
            self = .sequence(sequence)
        case .mapping(var mapping):
            mapping.transformValues { $0.transformMappings(transform) }
            transform(&mapping)
            self = .mapping(mapping)
        case .scalar, .alias:
            break
        }
    }

    /// The tree without the mappings that `isRemoved` matches.
    ///
    /// Mappings that are empty or become empty are removed as well, and so are empty values in sequences, such as the `null`
    /// of a nullable `enum`. An unquoted date counts as an empty mapping.
    func pruned(removing isRemoved: (Mapping) -> Bool) -> Node? {
        switch self {
        case .sequence(var sequence):
            sequence.replaceSubrange(
                sequence.startIndex...,
                with: sequence.compactMap { $0.pruned(removing: isRemoved) }.filter { !$0.isEmptyValue }
            )
            return .sequence(sequence)
        case .mapping(let mapping):
            guard !isRemoved(mapping) else {
                return nil
            }
            let pairs = mapping.compactMap { key, value in
                value.pruned(removing: isRemoved).map { (key, $0) }
            }
            return pairs.isEmpty ? nil : .mapping(Mapping(pairs, mapping.tag, mapping.style))
        case .scalar, .alias:
            return tag == Tag(.timestamp) ? nil : self
        }
    }
}


extension Node.Mapping {
    /// The names in the `required` list. A list that becomes empty is removed.
    var required: [Node] {
        get { self["required"]?.array() ?? [] }
        set { self["required"] = newValue.isEmpty ? nil : Node(newValue) }
    }


    mutating func transformValues(_ transform: (inout Node) -> Void) {
        for index in indices {
            var pair = self[index]
            transform(&pair.value)
            self[index] = pair
        }
    }

    /// Transforms the value of `key` if there is one.
    mutating func update(_ key: String, _ transform: (inout Node.Mapping) -> Void) {
        guard var mapping = self[key]?.mapping else {
            return
        }
        transform(&mapping)
        self[key] = .mapping(mapping)
    }
}
