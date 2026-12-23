//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// Prepares OpenAI's OpenAPI specification for `swift-openapi-generator`.
///
/// Usage: `OpenAPIPreprocessor <input> <output>`. Both arguments may name the same file.
@main
enum PreprocessorCommand {
    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst().map { URL(filePath: $0) }
        guard arguments.count == 2 else {
            FileHandle.standardError.write(Data("Usage: OpenAPIPreprocessor <input> <output>\n".utf8))
            exit(EXIT_FAILURE)
        }
        var specification = try Specification(yaml: String(contentsOf: arguments[0], encoding: .utf8))
        specification.preprocess()
        try specification.yaml().write(to: arguments[1], atomically: true, encoding: .utf8)
    }
}
