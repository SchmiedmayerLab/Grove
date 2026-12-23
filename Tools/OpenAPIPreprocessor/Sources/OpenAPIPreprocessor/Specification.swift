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
    enum SerializationError: Error {
        case emptyDocument
        case changedByFormatting
    }


    private static let header = """
        #
        # This source file is part of the Grove open-source project
        # It is based on the official OpenAI OpenAPI spec with modifications by the Grove project authors: https://github.com/openai/openai-openapi/blob/master/openapi.yaml
        #
        # SPDX-FileCopyrightText: 2024 Stanford University, OpenAI, and the project authors (see CONTRIBUTORS.md)
        #
        # SPDX-License-Identifier: MIT
        #


        """

    var root: Node


    init(yaml: String) throws {
        // OpenAPI uses YAML 1.2, where `yes`, `no`, `on` and `off` are strings. Yams reads them as booleans by default.
        let resolver = try Resolver.default.replacing(.bool, with: "^(?:true|True|TRUE|false|False|FALSE)$")
        guard let root = try compose(yaml: yaml, resolver) else {
            throw SerializationError.emptyDocument
        }
        self.root = root
    }


    /// Applies every transformation. The order matters: several clean up what an earlier one leaves behind.
    mutating func preprocess() {
        let removedSchemas = removeDeprecated()
        removeVectorStoreRequirementAlternatives()
        removeReferences(to: removedSchemas)
        makeNullResponseFieldsOptional()
        convertExclusiveBounds()
        convertNullable()
        simplifyNullableAnyOf()
        removeDuplicateJSONBodies()
        requireMultipartBodies()
        removeNullOnlyProperties()
        removeUndefinedRequiredProperties()
        resolveRecursiveReferences()
        moveMinItemsToArray()
        removeRequiredOnlyAnyOf()
        moveRequiredToArrayItems()
        addDiscriminatorMappings(to: Self.mappedUnions)
    }

    /// The specification as YAML with the Grove file header.
    ///
    /// - Throws: ``SerializationError/changedByFormatting`` if the YAML reads back as anything other than ``root``.
    func yaml() throws -> String {
        // Lines are not wrapped: LibYAML breaks folded strings with indented lines, such as code examples, when it wraps them.
        let yaml = try serialize(node: root, indent: 2, width: -1, allowUnicode: true)
        guard try Specification(yaml: yaml).root == root else {
            throw SerializationError.changedByFormatting
        }
        return Self.header + yaml
    }
}
