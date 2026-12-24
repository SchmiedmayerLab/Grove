//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// Downloads OpenAI's OpenAPI specification and prepares it for `swift-openapi-generator`.
///
/// Usage: `OpenAPIPreprocessor <commit> <output>`, with the full hash of a commit of https://github.com/openai/openai-openapi.
@main
enum PreprocessorCommand {
    static func main() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard arguments.count == 2, let commit = arguments.first, let output = arguments.last,
              commit.wholeMatch(of: /[0-9a-f]{40}/) != nil,
              let source = URL(string: "https://raw.githubusercontent.com/openai/openai-openapi/\(commit)/openapi.yaml") else {
            fail("Usage: OpenAPIPreprocessor <full commit hash> <output>")
        }
        let (data, response) = try await URLSession.shared.data(from: source)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            fail("There is no specification at \(source).")
        }
        var specification = try Specification(yaml: String(decoding: data, as: UTF8.self))
        specification.preprocess()
        // Selected last, so the schemas that only a removed part referred to are left out as well.
        try specification.select(operations: Specification.usedOperations, schemas: Specification.usedSchemas)
        try specification.yaml(commit: commit).write(to: URL(filePath: output), atomically: true, encoding: .utf8)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(EXIT_FAILURE)
    }
}
