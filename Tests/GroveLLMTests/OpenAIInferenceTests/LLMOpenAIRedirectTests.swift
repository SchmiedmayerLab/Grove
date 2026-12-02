//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Network)
import Foundation
import GroveLLM
@testable import GroveLLMOpenAI
import Network
import Synchronization
import Testing


private struct RedirectFixtureError: Error {}


struct LLMOpenAIRedirectTests {
    @MainActor
    @Test
    func responseTransportDoesNotFollowRedirects() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let sourceRequests = Mutex(0)
        let redirectDestinations = Mutex(0)
        let queue = DispatchQueue(label: "LoopbackRedirectFixture")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 18, maximumLength: 8192) { data, _, _, _ in
                let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let response: String
                if request.hasPrefix("POST /responses ") {
                    sourceRequests.withLock { $0 += 1 }
                    response = "HTTP/1.1 307 Temporary Redirect\r\nLocation: /destination\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                } else if request.hasPrefix("POST /destination ") || request.hasPrefix("GET /destination ") {
                    redirectDestinations.withLock { $0 += 1 }
                    response = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                } else {
                    response = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                }
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let states = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { state in
            states.continuation.yield(state)
            if case .failed = state { states.continuation.finish() }
        }
        listener.start(queue: queue)
        defer { states.continuation.finish() }
        var port: NWEndpoint.Port?
        for await state in states.stream {
            switch state {
            case .ready: port = listener.port
            case .failed(let error): throw error
            case .cancelled: throw RedirectFixtureError()
            default: continue
            }
            break
        }
        let endpoint = try #require(port)
        let url = try #require(URL(string: "http://127.0.0.1:\(endpoint.rawValue)"))
        let platform = LLMOpenAIPlatform(configuration: .init(
            serverUrl: url, authToken: .constant("fixture"), apiMode: .fixed(.responses),
            streamingFallback: false, responseStorage: .disabled, timeout: 5, resourceTimeout: 5,
            retryPolicy: .never
        ))
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_mini, modelAccessTest: false))
        let session = platform(with: schema)
        session.context.append(userMessage: "Synthetic test content")
        let runner = Task { await platform.run() }
        defer { runner.cancel() }
        await #expect(throws: LLMOpenAIError.generationError) {
            for try await _ in try await session.generate() {}
        }
        #expect(sourceRequests.withLock { $0 } == 1)
        #expect(redirectDestinations.withLock { $0 } == 0)
    }
}
#endif
