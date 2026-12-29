//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import OpenAPIPreprocessor
import Testing


@Suite("Selection")
struct SelectionTests {
    private static let input = """
        info: { title: API }
        tags: [{ name: Chat }]
        paths:
          /chat:
            parameters: [{ $ref: "#/components/parameters/Shared" }]
            get: { operationId: listChats, responses: { "200": { $ref: "#/components/schemas/List" } } }
            post: { operationId: createChat, x-oaiMeta: { name: Create }, requestBody: { $ref: "#/components/schemas/Request" } }
          /files:
            get: { operationId: listFiles, responses: { "200": { $ref: "#/components/schemas/List" } } }
        webhooks:
          finished: { post: { requestBody: { $ref: "#/components/schemas/Finished" } } }
        components:
          parameters: { Shared: { name: shared }, Other: { name: other } }
          responses: { Unused: { description: Unused } }
          schemas:
            Request: { properties: { tool: { $ref: "#/components/schemas/Tool" } } }
            Tool: { discriminator: { mapping: { function: "#/components/schemas/Function" } } }
            Function: { properties: { parent: { $ref: "#/components/schemas/Tool" } } }
            List: { type: array }
            Finished: { type: object }
            Event: { properties: { item: { $ref: "#/components/schemas/Item" } } }
            Item: { type: object }
          securitySchemes: { Key: { type: http } }
        """


    @Test("Only the selected operations and schemas remain, with every component they refer to")
    func selects() throws {
        var specification = try Specification(yaml: Self.input)
        try specification.select(operations: ["createChat"], schemas: ["Event"])

        let expected = try Specification(yaml: """
            info: { title: API }
            paths:
              /chat:
                parameters: [{ $ref: "#/components/parameters/Shared" }]
                post: { operationId: createChat, requestBody: { $ref: "#/components/schemas/Request" } }
            components:
              parameters: { Shared: { name: shared } }
              schemas:
                Request: { properties: { tool: { $ref: "#/components/schemas/Tool" } } }
                Tool: { discriminator: { mapping: { function: "#/components/schemas/Function" } } }
                Function: { properties: { parent: { $ref: "#/components/schemas/Tool" } } }
                Event: { properties: { item: { $ref: "#/components/schemas/Item" } } }
                Item: { type: object }
              securitySchemes: { Key: { type: http } }
            """)
        #expect(specification.root == expected.root)
    }

    @Test("An operation or schema that the specification does not define is an error")
    func rejectsUndefinedNames() throws {
        var specification = try Specification(yaml: Self.input)
        #expect(throws: Specification.SelectionError.undefinedOperations(["deleteChat"])) {
            try specification.select(operations: ["createChat", "deleteChat"], schemas: [])
        }
        #expect(throws: Specification.SelectionError.undefinedSchemas(["Missing"])) {
            try specification.select(operations: ["createChat"], schemas: ["Event", "Missing"])
        }
    }
}
