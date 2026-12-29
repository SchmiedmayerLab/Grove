//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import OpenAPIPreprocessor
import Testing
import Yams


@Suite("Discriminators")
struct DiscriminatorTests {
    @Test("The mapping of a named union comes from enum, const, default and allOf")
    func addsMappings() throws {
        var specification = try Specification(yaml: """
            components:
              schemas:
                Tool: &tool
                  oneOf:
                    - $ref: "#/components/schemas/Function"
                    - $ref: "#/components/schemas/Search"
                    - $ref: "#/components/schemas/Shell"
                    - $ref: "#/components/schemas/Inherited"
                    - $ref: "#/components/schemas/Cyclic"
                    - $ref: "#/components/schemas/Missing"
                  discriminator: { propertyName: type }
                Unlisted: *tool
                Function: { properties: { type: { enum: [function], default: other } } }
                Search: { properties: { type: { enum: [search, search_preview, function] } } }
                Shell: { properties: { type: { const: shell } } }
                Inherited: { allOf: [{ type: object }, { $ref: "#/components/schemas/Base" }] }
                Base: { properties: { type: { default: inherited } } }
                Cyclic: { allOf: [{ $ref: "#/components/schemas/Cyclic" }] }
            """)
        specification.addDiscriminatorMappings(to: ["Tool"])

        let expected = try compose(yaml: """
            function: "#/components/schemas/Function"
            search: "#/components/schemas/Search"
            search_preview: "#/components/schemas/Search"
            shell: "#/components/schemas/Shell"
            inherited: "#/components/schemas/Inherited"
            """)
        let schemas = specification.root["components"]?["schemas"]
        #expect(schemas?["Tool"]?["discriminator"]?["mapping"] == expected)
        #expect(schemas?["Unlisted"]?["discriminator"]?["mapping"] == nil)
    }

    @Test("An existing mapping stays, and an inline union is found by its property name")
    func respectsExistingMappings() throws {
        try expect(
            """
            Tool: { oneOf: [{ $ref: "#/Function" }], discriminator: { propertyName: type, mapping: { custom: "#/a" } } }
            Call: { properties: { action: { oneOf: [{ $ref: "#/Function" }], discriminator: { propertyName: type } } } }
            Function: { properties: { type: { const: function } } }
            """,
            becomes: """
            Tool: { oneOf: [{ $ref: "#/Function" }], discriminator: { propertyName: type, mapping: { custom: "#/a" } } }
            Call:
              properties:
                action: { oneOf: [{ $ref: "#/Function" }], discriminator: { propertyName: type, mapping: { function: "#/Function" } } }
            Function: { properties: { type: { const: function } } }
            """
        ) { $0.addDiscriminatorMappings(to: Specification.mappedUnions) }
    }

    @Test("A discriminator without a complete mapping is removed, and a property with that name stays")
    func removesIncompleteDiscriminators() throws {
        try expect(
            """
            Format: { oneOf: [{ $ref: "#/Text" }], discriminator: { propertyName: type } }
            Output: { oneOf: [{ $ref: "#/Text" }, { $ref: "#/Audio" }], discriminator: { propertyName: type, mapping: { audio: "#/Audio" } } }
            Tool: { oneOf: [{ $ref: "#/Function" }], discriminator: { propertyName: type, mapping: { function: "#/Function" } } }
            Other: { properties: { discriminator: { type: string } } }
            """,
            becomes: """
            Format: { oneOf: [{ $ref: "#/Text" }] }
            Output: { oneOf: [{ $ref: "#/Text" }, { $ref: "#/Audio" }] }
            Tool: { oneOf: [{ $ref: "#/Function" }], discriminator: { propertyName: type, mapping: { function: "#/Function" } } }
            Other: { properties: { discriminator: { type: string } } }
            """
        ) { $0.removeIncompleteDiscriminators() }
    }
}
