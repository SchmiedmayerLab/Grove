//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import OpenAPIPreprocessor
import Testing


@Suite("Removals")
struct RemovalTests {
    @Test("Deprecated operations, schemas and properties are removed with everything they leave empty")
    func removesDeprecated() throws {
        try expect(
            """
            paths:
              /old: { get: { deprecated: true } }
              /new:
                get: { deprecated: false, tags: [] }
            components:
              schemas:
                Old: { deprecated: true, type: string }
                New:
                  type: object
                  properties:
                    old: { type: string, deprecated: true }
                    new: { enum: [no, null, 0, false, "", a] }
                    any: {}
              securitySchemes:
                Key: { deprecated: true }
            """,
            becomes: """
            paths:
              /new:
                get: { deprecated: false, tags: [] }
            components:
              schemas:
                New:
                  type: object
                  properties:
                    new: { enum: [no, a] }
              securitySchemes:
                Key: { deprecated: true }
            """
        ) { specification in
            #expect(specification.removeDeprecated() == ["#/components/schemas/Old"])
        }
    }

    @Test("Unquoted dates are removed")
    func removesDates() throws {
        try expect(
            "paths: { version: 2026-10-08, enum: [auto, 2026-10-08, \"2026-10-08\"] }",
            becomes: "paths: { enum: [auto, \"2026-10-08\"] }"
        ) { _ = $0.removeDeprecated() }
    }

    @Test("References to removed schemas are removed")
    func removesReferences() throws {
        try expect(
            """
            Union:
              oneOf: [{ $ref: "#/components/schemas/Old" }, { $ref: "#/components/schemas/New" }]
            property: { $ref: "#/components/schemas/Old" }
            """,
            becomes: """
            Union:
              oneOf: [{ $ref: "#/components/schemas/New" }]
            """
        ) { $0.removeReferences(to: ["#/components/schemas/Old"]) }
    }

    @Test("Properties that can only be null are removed, also from the required list")
    func removesNullOnlyProperties() throws {
        try expect(
            """
            components:
              schemas:
                Item:
                  properties:
                    direct: { type: "null" }
                    union: { anyOf: [{ type: "null" }] }
                    name: { type: string }
                  required: [direct, union, name]
            """,
            becomes: """
            components:
              schemas:
                Item:
                  properties:
                    name: { type: string }
                  required: [name]
            """
        ) { $0.removeNullOnlyProperties() }
    }

    @Test("Undefined names are removed from every required list, and the list if none is left")
    func removesUndefinedRequiredProperties() throws {
        try expect(
            """
            allOf:
              - { properties: { id: { type: string } }, required: [id, sessions] }
              - { properties: { no: { type: string } }, required: [no] }
              - { properties: { id: { type: string } }, required: [status] }
              - { properties: { id: { type: string } }, required: [] }
              - { required: [id] }
              - { properties: { id: { type: string } }, required: true }
              - { properties: { properties: { type: object }, required: { type: array } } }
            """,
            becomes: """
            allOf:
              - { properties: { id: { type: string } }, required: [id] }
              - { properties: { no: { type: string } }, required: [no] }
              - { properties: { id: { type: string } } }
              - { properties: { id: { type: string } } }
              - { required: [id] }
              - { properties: { id: { type: string } }, required: true }
              - { properties: { properties: { type: object }, required: { type: array } } }
            """
        ) { $0.removeUndefinedRequiredProperties() }
    }

    @Test("Only the successful responses of an operation remain")
    func removesErrorResponses() throws {
        try expect(
            """
            paths:
              /chat:
                parameters: [{ name: shared }]
                post: { responses: { "200": { description: OK }, 201: { description: Created }, "404": { description: Missing }, default: {} } }
            components: { responses: { "404": { description: Missing } } }
            """,
            becomes: """
            paths:
              /chat:
                parameters: [{ name: shared }]
                post: { responses: { "200": { description: OK }, 201: { description: Created } } }
            components: { responses: { "404": { description: Missing } } }
            """
        ) { $0.removeErrorResponses() }
    }
}
