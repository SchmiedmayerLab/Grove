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


@Suite("Specification")
struct SpecificationTests {
    @Test("Content that no transformation covers keeps its order, types and text")
    func preservesContent() throws {
        let input = """
            openapi: 3.1.0
            info:
              version: 1.10
              title: On
              answers: [yes, no, on, "off", "true", "1", "2026-01-31", "null"]
              folded: >-
                {
                  "text": "A folded code example with an indented line that is longer than eighty characters."
                }
              literal: |
                first

                  second
            """
        var specification = try Specification(yaml: input)
        specification.preprocess()

        let output = try specification.yaml(commit: "0123abc")
        #expect(output.hasPrefix("#\n# This source file is part of the Grove open-source project\n"))
        #expect(output.contains("https://github.com/openai/openai-openapi/blob/0123abc/openapi.yaml\n"))
        #expect(output.contains("version: 1.10\n"))
        for answer in ["yes", "no", "on", "\"off\"", "\"true\"", "\"1\"", "\"2026-01-31\"", "\"null\""] {
            #expect(output.contains("- \(answer)\n"))
        }
        #expect(try Specification(yaml: output).root == (try Specification(yaml: input).root))
    }

    @Test("Processing the output again changes nothing")
    func isIdempotent() throws {
        var specification = try Specification(yaml: """
            paths:
              /files:
                post:
                  requestBody:
                    content:
                      multipart/form-data: { schema: { $ref: "#/components/schemas/File" } }
                get: { deprecated: true }
            components:
              schemas:
                File:
                  type: object
                  properties:
                    name: { anyOf: [{ type: string }, { type: "null" }] }
                    size: { type: integer, nullable: true }
                  required: [name, status]
            """)
        specification.preprocess()
        let output = try specification.yaml(commit: "0123abc")

        var processed = try Specification(yaml: output)
        processed.preprocess()
        #expect(try processed.yaml(commit: "0123abc") == output)
    }

    @Test("An empty document is rejected")
    func rejectsEmptyDocument() {
        #expect(throws: Specification.SerializationError.emptyDocument) {
            try Specification(yaml: "")
        }
    }
}
