//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Yams


extension Specification {
    /// The unions that receive a discriminator mapping.
    ///
    /// A mapping renames the generated cases, for example from `.FunctionTool` to `.function`, so the list is limited to the
    /// unions whose call sites use the mapped names. `action` is the inline union of the property `WebSearchToolCall.action`.
    static let mappedUnions: Set<String> = ["Annotation", "action", "OutputItem", "OutputMessageContent", "Tool"]


    /// Applies `transform` to every component schema.
    mutating func updateSchemas(_ transform: (inout Node.Mapping) -> Void) {
        root.mapping?.update("components") { components in
            components.update("schemas") { schemas in
                schemas.transformValues { schema in
                    if var mapping = schema.mapping {
                        transform(&mapping)
                        schema = .mapping(mapping)
                    }
                }
            }
        }
    }

    /// Removes a `oneOf` that only states which one of two vector store properties is required.
    ///
    /// The generator does not support it: https://github.com/apple/swift-openapi-generator/issues/739
    mutating func removeVectorStoreRequirementAlternatives() {
        root.transformMappings { schema in
            if schema["oneOf"] == [["required": ["vector_store_ids"]], ["required": ["vector_stores"]]] {
                schema["oneOf"] = nil
            }
        }
    }

    /// Makes the fields of `Response` optional that the API sends as `null`, or that other servers do not send.
    ///
    /// The specification marks `error`, `incomplete_details` and `instructions` as required but not as nullable. The generated
    /// properties would not be optional, and every successful response that is not streamed would fail to decode.
    /// `access_programs` and `cache_write_tokens` are specific to OpenAI, and missing in the responses of compatible servers.
    mutating func makeResponseFieldsOptional() {
        updateSchema("ResponseUsage") { usage in
            usage.update("properties") { properties in
                properties.update("input_tokens_details") { $0.required.removeAll { $0 == "cache_write_tokens" } }
            }
        }
        updateSchema("Response") { response in
            guard var members = response["allOf"]?.sequence else {
                return
            }
            for index in members.indices {
                members[index].mapping?.required.removeAll {
                    ["access_programs", "error", "incomplete_details", "instructions"].contains($0)
                }
            }
            response["allOf"] = .sequence(members)
        }
    }

    /// Converts the boolean `exclusiveMinimum` and `exclusiveMaximum` of OpenAPI 3.0 to the numeric ones of OpenAPI 3.1.
    ///
    /// `{ minimum: 0, exclusiveMinimum: true }` becomes `{ exclusiveMinimum: 0 }`.
    mutating func convertExclusiveBounds() {
        root.transformMappings { schema in
            for (exclusive, inclusive) in [("exclusiveMinimum", "minimum"), ("exclusiveMaximum", "maximum")] {
                if schema[exclusive]?.isTrue == true, let bound = schema[inclusive] {
                    schema[exclusive] = bound
                    schema[inclusive] = nil
                }
            }
        }
    }

    /// Converts the `nullable` of OpenAPI 3.0 to the type list of OpenAPI 3.1.
    ///
    /// `{ type: string, nullable: true }` becomes `{ type: [string, "null"] }`. Without a `type`, `nullable` is only removed:
    /// whether the property is optional then depends on `required`.
    mutating func convertNullable() {
        root.transformMappings { schema in
            guard let nullable = schema["nullable"], nullable.isTrue || nullable.isFalse else {
                return
            }
            schema["nullable"] = nil
            if nullable.isTrue, let type = schema["type"], type.stringValue != nil {
                schema["type"] = [type, .quoted("null")]
            }
        }
    }

    /// Removes `{ type: "null" }` from every `anyOf` and `oneOf`, and replaces a union with a single remaining schema by that schema.
    ///
    /// The generator does not always handle these nullable types: it can skip named types such as `Metadata`, and the payload
    /// types of nested ones. Swift expresses nullability through optionals where the type is used.
    mutating func simplifyNullableUnions() {
        root.transformMappings { schema in
            for union in ["anyOf", "oneOf"] {
                guard let alternatives = schema[union]?.sequence else {
                    continue
                }
                let nonNull = alternatives.filter { $0.mapping?.count != 1 || $0["type"]?.stringValue != "null" }
                guard nonNull.count < alternatives.count, let first = nonNull.first else {
                    continue
                }
                if nonNull.count == 1 {
                    schema[union] = nil
                    for (key, value) in first.mapping ?? [:] {
                        schema[key] = value
                    }
                } else {
                    schema[union] = .sequence(nonNull)
                }
            }
        }
    }

    /// Removes `not` from every schema.
    ///
    /// The generator skips a schema with a `not`, and every schema that refers to it. The API still validates the constraint.
    mutating func removeNegations() {
        root.transformMappings { schema in
            if schema["not"]?.mapping != nil {
                schema["not"] = nil
            }
        }
    }

    /// Replaces `$recursiveRef: '#'`, which the generator does not support, by a reference to the schema that contains it.
    mutating func resolveRecursiveReferences() {
        for name in root["components"]?["schemas"]?.mapping?.keys.compactMap(\.scalar?.string) ?? [] {
            updateSchema(name) { schema in
                schema["$recursiveAnchor"] = nil
                schema.transformValues { value in
                    value.transformMappings { mapping in
                        if mapping["$recursiveRef"]?.stringValue == "#" {
                            mapping = ["$ref": .quoted("#/components/schemas/\(name)")]
                        }
                    }
                }
            }
        }
    }

    /// Moves `minItems` from the `items` of an array to the array.
    mutating func moveMinItemsToArray() {
        root.transformMappings { schema in
            guard schema["type"]?.stringValue == "array", let minItems = schema["items"]?["minItems"] else {
                return
            }
            schema["minItems"] = schema["minItems"] ?? minItems
            schema.update("items") { $0["minItems"] = nil }
        }
    }

    /// Removes an `anyOf` whose alternatives only list `required` properties.
    ///
    /// Such an "exactly one of" constraint has no equivalent in Swift, and the generator reads its alternatives as schemas with
    /// missing properties.
    mutating func removeRequiredOnlyAnyOf() {
        root.transformMappings { schema in
            guard let alternatives = schema["anyOf"]?.sequence,
                  alternatives.allSatisfy({ $0.mapping?.count == 1 && $0["required"] != nil }) else {
                return
            }
            schema["anyOf"] = nil
        }
    }

    /// Moves `required` from an array to its `items`.
    ///
    /// ``simplifyNullableUnions()`` can leave the list at the array, as in `CreateMessageRequest.attachments`.
    mutating func moveRequiredToArrayItems() {
        root.transformMappings { schema in
            let required = schema.required
            guard schema["type"]?.stringValue == "array", !required.isEmpty, schema["items"]?.mapping != nil else {
                return
            }
            schema.update("items") { items in
                if items.required.isEmpty {
                    items.required = required
                }
            }
            schema.required = []
        }
    }

    private mutating func updateSchema(_ name: String, _ transform: (inout Node.Mapping) -> Void) {
        root.mapping?.update("components") { components in
            components.update("schemas") { $0.update(name, transform) }
        }
    }
}
