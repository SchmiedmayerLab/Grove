//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import ArgumentParser
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif


/// Downloads OpenAI's OpenAPI specification and prepares it for `swift-openapi-generator`.
@main
struct PreprocessorCommand: AsyncParsableCommand {
    enum DownloadError: Error, CustomStringConvertible {
        case unexpectedStatus(Int, URL)
        case invalidEncoding(URL)


        var description: String {
            switch self {
            case let .unexpectedStatus(status, url):
                "The download of \(url) failed with the status \(status)."
            case let .invalidEncoding(url):
                "The content of \(url) is not UTF-8."
            }
        }
    }


    static let configuration = CommandConfiguration(
        commandName: "OpenAPIPreprocessor",
        abstract: "Downloads OpenAI's OpenAPI specification and prepares it for swift-openapi-generator."
    )


    @Argument(help: "The full hash of a commit of https://github.com/openai/openai-openapi.")
    var commit: String

    @Argument(
        help: "The file to write the specification to.",
        completion: .file(extensions: ["yaml"]),
        transform: { URL(filePath: $0) }
    )
    var output: URL


    private var source: URL {
        get throws {
            guard let url = URL(string: "https://raw.githubusercontent.com/openai/openai-openapi/\(commit)/openapi.yaml") else {
                throw URLError(.badURL)
            }
            return url
        }
    }


    func validate() throws {
        guard commit.wholeMatch(of: /[0-9a-f]{40}/) != nil else {
            throw ValidationError("'\(commit)' is not the full hash of a commit.")
        }
    }

    func run() async throws {
        var specification = try await Specification(yaml: download(from: source))
        specification.preprocess()
        // Selected last, so the schemas that only a removed part referred to are left out as well.
        try specification.select(operations: Specification.usedOperations, schemas: Specification.usedSchemas)
        try specification.yaml(commit: commit).write(to: output, atomically: true, encoding: .utf8)
    }

    private func download(from url: URL) async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw DownloadError.unexpectedStatus(status, url)
        }
        guard let content = String(data: data, encoding: .utf8) else {
            throw DownloadError.invalidEncoding(url)
        }
        return content
    }
}
