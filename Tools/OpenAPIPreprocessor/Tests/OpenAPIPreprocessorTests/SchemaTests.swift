//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import OpenAPIPreprocessor
import Testing


@Suite("Schemas")
struct SchemaTests {
    @Test("Only the oneOf that requires either vector store property is removed")
    func removesVectorStoreRequirementAlternatives() throws {
        try expect(
            """
            - { type: object, oneOf: [{ required: [vector_store_ids] }, { required: [vector_stores] }] }
            - { type: object, oneOf: [{ required: [vector_store_ids] }, { required: [other] }] }
            """,
            becomes: """
            - { type: object }
            - { type: object, oneOf: [{ required: [vector_store_ids] }, { required: [other] }] }
            """
        ) { $0.removeVectorStoreRequirementAlternatives() }
    }

    @Test("The fields of Response that are sent as null are optional")
    func makesNullResponseFieldsOptional() throws {
        try expect(
            """
            components:
              schemas:
                Response: { allOf: [{ $ref: "#/a" }, { required: [id, error, incomplete_details, instructions, output] }] }
                Other: { allOf: [{ required: [error] }] }
            """,
            becomes: """
            components:
              schemas:
                Response: { allOf: [{ $ref: "#/a" }, { required: [id, output] }] }
                Other: { allOf: [{ required: [error] }] }
            """
        ) { $0.makeNullResponseFieldsOptional() }
    }

    @Test("Boolean exclusive bounds become numeric")
    func convertsExclusiveBounds() throws {
        try expect(
            """
            - { minimum: 0, exclusiveMinimum: true, maximum: 1.5, exclusiveMaximum: true }
            - { minimum: 0, exclusiveMinimum: false }
            - { exclusiveMinimum: 0 }
            """,
            becomes: """
            - { exclusiveMinimum: 0, exclusiveMaximum: 1.5 }
            - { minimum: 0, exclusiveMinimum: false }
            - { exclusiveMinimum: 0 }
            """
        ) { $0.convertExclusiveBounds() }
    }

    @Test("Nullable becomes a type list")
    func convertsNullable() throws {
        try expect(
            """
            - { nullable: true, type: string }
            - { nullable: false, type: string }
            - { nullable: true, $ref: "#/a" }
            - { properties: { nullable: { type: boolean } } }
            """,
            becomes: """
            - { type: [string, "null"] }
            - { type: string }
            - { $ref: "#/a" }
            - { properties: { nullable: { type: boolean } } }
            """
        ) { $0.convertNullable() }
    }

    @Test("The null alternative is removed from anyOf, and a single remaining schema replaces it")
    func simplifiesNullableAnyOf() throws {
        try expect(
            """
            - { description: Outer, anyOf: [{ type: string, description: Inner }, { type: "null" }], title: Title }
            - { anyOf: [{ type: string }, { type: "null" }, { type: integer }] }
            - { anyOf: [{ anyOf: [{ $ref: "#/a" }, { type: "null" }] }, { type: "null" }] }
            - { anyOf: [{ type: "null" }] }
            - { anyOf: [{ type: string }] }
            """,
            becomes: """
            - { description: Inner, title: Title, type: string }
            - { anyOf: [{ type: string }, { type: integer }] }
            - { $ref: "#/a" }
            - { anyOf: [{ type: "null" }] }
            - { anyOf: [{ type: string }] }
            """
        ) { $0.simplifyNullableAnyOf() }
    }

    @Test("Recursive references name the schema that contains them")
    func resolvesRecursiveReferences() throws {
        try expect(
            """
            components:
              schemas:
                Filter:
                  $recursiveAnchor: true
                  items: { oneOf: [{ $ref: "#/a" }, { $recursiveRef: "#" }] }
            """,
            becomes: """
            components:
              schemas:
                Filter:
                  items: { oneOf: [{ $ref: "#/a" }, { $ref: "#/components/schemas/Filter" }] }
            """
        ) { $0.resolveRecursiveReferences() }
    }

    @Test("minItems moves from the items to the array")
    func movesMinItemsToArray() throws {
        try expect(
            """
            - { type: array, items: { type: string, minItems: 1 } }
            - { type: array, minItems: 2, items: { type: string, minItems: 1 } }
            - { type: array, items: { type: array, minItems: 3 } }
            """,
            becomes: """
            - { type: array, items: { type: string }, minItems: 1 }
            - { type: array, minItems: 2, items: { type: string } }
            - { type: array, items: { type: array }, minItems: 3 }
            """
        ) { $0.moveMinItemsToArray() }
    }

    @Test("An anyOf that only lists required properties is removed with its complement")
    func removesRequiredOnlyAnyOf() throws {
        try expect(
            """
            - { type: object, anyOf: [{ required: [a] }, { required: [b] }], not: { required: [a, b] } }
            - { anyOf: [{ required: [a] }, { required: [b], type: object }], not: { required: [a, b] } }
            """,
            becomes: """
            - { type: object }
            - { anyOf: [{ required: [a] }, { required: [b], type: object }], not: { required: [a, b] } }
            """
        ) { $0.removeRequiredOnlyAnyOf() }
    }

    @Test("required moves from an array to its items")
    func movesRequiredToArrayItems() throws {
        try expect(
            """
            - { type: array, required: [a], items: { type: object } }
            - { type: array, required: [a], items: { type: object, required: [b] } }
            - { type: object, required: [a] }
            """,
            becomes: """
            - { type: array, items: { type: object, required: [a] } }
            - { type: array, items: { type: object, required: [b] } }
            - { type: object, required: [a] }
            """
        ) { $0.moveRequiredToArrayItems() }
    }
}
