//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Yams


/// An OpenAPI specification as a YAML node tree.
///
/// The node tree keeps the order of the keys and the text and quoting of every scalar, so whatever no transformation touches
/// is written the way it was read. A dictionary would lose the key order, which determines the order of the generated code.
struct Specification {
    enum SerializationError: Error, CustomStringConvertible {
        case emptyDocument
        case changedByFormatting


        var description: String {
            switch self {
            case .emptyDocument: "The specification is empty."
            case .changedByFormatting: "The formatted specification does not read back as the same document."
            }
        }
    }


    var root: Node


    init(yaml: String) throws {
        // OpenAPI uses YAML 1.2, where `yes`, `no`, `on` and `off` are strings. Yams reads them as booleans by default.
        let resolver = try Resolver.default.replacing(.bool, with: "^(?:true|True|TRUE|false|False|FALSE)$")
        guard let root = try compose(yaml: yaml, resolver) else {
            throw SerializationError.emptyDocument
        }
        self.root = root
    }


    private static func header(commit: String) -> String {
        """
        #
        # This source file is part of the Grove open-source project
        # It is based on the official OpenAI OpenAPI spec with modifications by the Grove project authors: https://github.com/openai/openai-openapi/blob/\(commit)/openapi.yaml
        #
        # SPDX-FileCopyrightText: 2024 Stanford University, OpenAI, and the project authors (see CONTRIBUTORS.md)
        #
        # SPDX-License-Identifier: MIT
        #


        """
    }

    /// Applies every transformation. The order matters: several clean up what an earlier one leaves behind.
    mutating func preprocess() {
        let removedSchemas = removeDeprecated()
        removeVectorStoreRequirementAlternatives()
        removeReferences(to: removedSchemas)
        removeErrorResponses()
        makeResponseFieldsOptional()
        convertExclusiveBounds()
        convertNullable()
        simplifyNullableUnions()
        removeNegations()
        removeDuplicateJSONBodies()
        requireMultipartBodies()
        removeNullOnlyProperties()
        removeUndefinedRequiredProperties()
        resolveRecursiveReferences()
        moveMinItemsToArray()
        removeRequiredOnlyAnyOf()
        moveRequiredToArrayItems()
        addDiscriminatorMappings(to: Self.mappedUnions)
        removeIncompleteDiscriminators()
    }

    /// The specification as YAML with the Grove file header.
    ///
    /// - Parameter commit: The commit of https://github.com/openai/openai-openapi that the specification comes from.
    /// - Throws: ``SerializationError/changedByFormatting`` if the YAML reads back as anything other than ``root``.
    func yaml(commit: String) throws -> String {
        // Lines are not wrapped: LibYAML breaks folded strings with indented lines, such as code examples, when it wraps them.
        let yaml = try serialize(node: root, indent: 2, width: -1, allowUnicode: true)
        guard try Specification(yaml: yaml).root == root else {
            throw SerializationError.changedByFormatting
        }
        return Self.header(commit: commit) + yaml
    }
}
