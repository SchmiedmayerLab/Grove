//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import OpenAPIPreprocessor
import Testing


@Suite("Request Bodies")
struct RequestBodyTests {
    @Test("A JSON body is removed if multipart form data has the same schema")
    func removesDuplicateJSONBodies() throws {
        try expect(
            """
            paths:
              /same:
                post:
                  requestBody:
                    content:
                      application/json: { schema: { $ref: "#/a" } }
                      multipart/form-data: { schema: { $ref: "#/a" } }
              /different:
                post:
                  requestBody:
                    content:
                      application/json: { schema: { $ref: "#/a" } }
                      multipart/form-data: { schema: { $ref: "#/b" } }
            """,
            becomes: """
            paths:
              /same:
                post:
                  requestBody:
                    content:
                      multipart/form-data: { schema: { $ref: "#/a" } }
              /different:
                post:
                  requestBody:
                    content:
                      application/json: { schema: { $ref: "#/a" } }
                      multipart/form-data: { schema: { $ref: "#/b" } }
            """
        ) { $0.removeDuplicateJSONBodies() }
    }

    @Test("Multipart bodies are required")
    func requiresMultipartBodies() throws {
        try expect(
            """
            paths:
              /files:
                post: { requestBody: { content: { multipart/form-data: { schema: { $ref: "#/a" } } } } }
                put: { requestBody: { required: false, content: { multipart/form-data: { schema: { $ref: "#/a" } } } } }
                patch: { requestBody: { content: { application/json: { schema: { $ref: "#/a" } } } } }
            """,
            becomes: """
            paths:
              /files:
                post: { requestBody: { content: { multipart/form-data: { schema: { $ref: "#/a" } } }, required: true } }
                put: { requestBody: { required: true, content: { multipart/form-data: { schema: { $ref: "#/a" } } } } }
                patch: { requestBody: { content: { application/json: { schema: { $ref: "#/a" } } } } }
            """
        ) { $0.requireMultipartBodies() }
    }
}
