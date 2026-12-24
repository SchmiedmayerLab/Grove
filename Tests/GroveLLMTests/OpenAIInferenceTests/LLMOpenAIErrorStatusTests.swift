//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveLLM
@testable import GroveLLMOpenAI
import HTTPTypes
import OpenAPIRuntime
import Testing


/// Covers the errors that the API answers with, decoded by the generated client.
@Suite("LLM OpenAI Error Status")
struct LLMOpenAIErrorStatusTests {
    /// Answers every request with an error status and the body that the API sends with it.
    private struct ErrorTransport: ClientTransport {
        let status: Int

        func send(
            _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
        ) async throws -> (HTTPResponse, HTTPBody?) {
            (
                HTTPResponse(status: .init(code: status), headerFields: [.contentType: "application/json"]),
                HTTPBody(#"{"error":{"message":"Fixture","type":"invalid_request_error","param":null,"code":null}}"#)
            )
        }
    }

    private enum Request: CaseIterable {
        case modelAccessTest
        case chatCompletion
        case response
    }


    private static let errors: [(status: Int, error: LLMOpenAIError)] = [
        (400, .invalidRequest),
        (401, .invalidAPIToken),
        (403, .invalidAPIToken),
        (404, .generationError),
        (429, .insufficientQuota),
        (500, .generationError),
        (503, .generationError)
    ]


    @MainActor
    @Test("Every request reports the error that belongs to the status", arguments: Request.allCases, errors)
    private func reportsErrors(request: Request, expected: (status: Int, error: LLMOpenAIError)) async throws {
        let platform = LLMOpenAIPlatform(configuration: .init(
            authToken: .constant("synthetic-token"),
            apiMode: .fixed(request == .chatCompletion ? .chatCompletions : .responses),
            streamingFallback: false,
            retryPolicy: .never,
            transport: ErrorTransport(status: expected.status)
        ))
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini, modelAccessTest: request == .modelAccessTest))
        let session = platform(with: schema)
        session.context.append(userMessage: "Error fixture")
        let runner = Task { await platform.run() }
        defer { runner.cancel() }
        await #expect(throws: expected.error) {
            for try await _ in try await session.generate() {}
        }
    }
}
