//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GeneratedOpenAIClient
import GroveLLM
@testable import GroveLLMOpenAI
import HTTPTypes
import OpenAPIRuntime
import Synchronization
import Testing
#if canImport(Security)
@_spi(APISupport) import Grove
import GroveKeychainStorage
#endif


private struct StatelessTestTool: LLMTool {
    let name = "fixture_tool"
    let description = "Fixture tool"
    let onExecute: @Sendable () -> Void

    init(onExecute: @escaping @Sendable () -> Void = {}) {
        self.onExecute = onExecute
    }

    func execute() async throws -> String? {
        onExecute()
        return "fixture"
    }
}


private final class UnexpectedRequestCounter: ClientMiddleware, Sendable {
    let calls = Mutex(0)

    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        calls.withLock { $0 += 1 }
        return (HTTPResponse(status: .serviceUnavailable), nil)
    }
}

private final class ConfiguredTransportProbe: ClientTransport {
    let authorizations = Mutex<[String?]>([])

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        authorizations.withLock { $0.append(request.headerFields[.authorization]) }
        return (HTTPResponse(status: .badRequest), nil)
    }
}

struct LLMOpenAIResponsesStorageTests {
    @MainActor
    @Test
    func configuredTransportReceivesTheAuthenticatedRequest() async throws {
        let transport = ConfiguredTransportProbe()
        let platform = LLMOpenAIPlatform(configuration: .init(
            authToken: .constant("synthetic-token"),
            apiMode: .fixed(.responses),
            streamingFallback: false,
            responseStorage: .disabled,
            retryPolicy: .never,
            transport: transport
        ))
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini, modelAccessTest: false))
        let session = platform(with: schema)
        session.context.append(userMessage: "Transport fixture")
        let runner = Task { await platform.run() }
        defer { runner.cancel() }
        await #expect(throws: (any Error).self) {
            for try await _ in try await session.generate() {}
        }
        #expect(transport.authorizations.withLock { $0 } == ["Bearer synthetic-token"])
    }

    @MainActor
    @Test
    func legacyGenerationRefusesInlineFilesBeforeModelLookup() async throws {
        let transport = UnexpectedRequestCounter()
        let platform = LLMOpenAIPlatform(configuration: .init(
            authToken: .constant("fixture"), apiMode: .fixed(.chatCompletions), retryPolicy: .never, middlewares: [transport]
        ))
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini, modelAccessTest: true))
        let session = platform(with: schema)
        session.context.append(userFile: Data([0, 1, 255]), filename: "fixture.pdf", contentType: "application/pdf")
        let runner = Task { await platform.run() }
        defer { runner.cancel() }
        await #expect(throws: LLMOpenAIError.fileAttachmentsRequireResponsesAPI) {
            for try await _ in try await session.generate() {}
        }
        #expect(transport.calls.withLock { $0 } == 0)
    }

    @MainActor
    @Test(arguments: [LLMOpenAIResponseStorage.providerDefault, .enabled, .disabled])
    func explicitStorageReachesTheWireAndControlsContinuation(storage: LLMOpenAIResponseStorage) async throws {
        let platform = LLMOpenAIPlatform(configuration: .init(
            authToken: .constant("fixture"), apiMode: .fixed(.responses), responseStorage: storage
        ))
        let session = platform(with: LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini)))
        session.context.append(userMessage: "First turn")
        let initial = try await session.openAIResponsesQuery(stream: false)
        guard case .json(let initialBody) = initial.body else {
            Issue.record("Expected a Responses JSON body")
            return
        }
        let initialJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(initialBody)) as? [String: Any])
        switch storage {
        case .providerDefault:
            #expect(initialJSON["store"] == nil)
        case .enabled:
            #expect((initialJSON["store"] as? Bool) == true)
        case .disabled:
            #expect((initialJSON["store"] as? Bool) == false)
        }
        // Simulate the previous response completing and only then add a second input.
        if storage != .disabled {
            session.responsesConversation.withLock { $0.commitPendingContext(responseId: "fixture-response") }
        }
        session.context.append(userMessage: "Second turn")
        let query = try await session.openAIResponsesQuery()
        guard case .json(let body) = query.body, let input = body.value2.input?.value2 else {
            Issue.record("Expected Responses input items")
            return
        }
        #expect(body.value1.value2.previous_response_id == (storage == .disabled ? nil : "fixture-response"))
        #expect(input.count == (storage == .disabled ? 2 : 1))
    }

    @MainActor
    @Test
    func disabledStorageRefusesAContinuationWithAnAssistantImage() async throws {
        let platform = LLMOpenAIPlatform(configuration: .init(
            authToken: .constant("fixture"), apiMode: .fixed(.responses), responseStorage: .disabled
        ))
        let session = platform(with: LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini)))
        session.context.append(assistantImage: .init(contentType: "image/png", base64Image: "aGVsbG8="))
        session.context.append(userMessage: "Describe that image")
        await #expect(throws: LLMOpenAIError.invalidRequest) {
            try await session.openAIResponsesQuery()
        }
    }

    @MainActor
    @Test(arguments: [false, true])
    func disabledStorageRefusesToolConfiguration(stream: Bool) async throws {
        let platform = LLMOpenAIPlatform(configuration: .init(
            authToken: .constant("fixture"), apiMode: .fixed(.responses), responseStorage: .disabled
        ))
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini)) {
            StatelessTestTool()
        }
        let session = platform(with: schema)
        session.context.append(userMessage: "Use the tool")
        await #expect(throws: LLMOpenAIError.invalidRequest) {
            try await session.openAIResponsesQuery(stream: stream)
        }
    }

    @MainActor
    @Test
    func generationRejectsStatelessToolsBeforeModelLookup() async throws {
        let requests = UnexpectedRequestCounter()
        let executions = Mutex(0)
        let platform = LLMOpenAIPlatform(configuration: .init(
            authToken: .constant("fixture"), apiMode: .fixed(.responses), responseStorage: .disabled, middlewares: [requests]
        ))
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini, modelAccessTest: true)) {
            StatelessTestTool { executions.withLock { $0 += 1 } }
        }
        let session = platform(with: schema)
        session.context.append(userMessage: "Use the tool")
        let runner = Task { await platform.run() }
        defer { runner.cancel() }
        await #expect(throws: LLMOpenAIError.invalidRequest) {
            for try await _ in try await session.generate() {}
        }
        #expect(requests.calls.withLock { $0 } == 0)
        #expect(executions.withLock { $0 } == 0)
    }

    #if canImport(Security)
    @MainActor
    @Test
    func constantPlatformDoesNotLoadKeychainDuringRegistration() {
        let platform = LLMOpenAIPlatform(configuration: .init(authToken: .constant("fixture")))
        let grove = Grove(standard: DefaultStandard(), modules: [platform], storage: GroveStorage())
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini))
        #expect(grove.module(KeychainStorage.self) == nil)
        #expect(platform(with: schema).keychainStorage == nil)
        withExtendedLifetime(grove) {}
    }

    @MainActor
    @Test
    func keychainPlatformRegistersStoreWithoutAnExplicitModule() throws {
        let token = RemoteLLMInferenceAuthToken.keychain(
            tag: .genericPassword(forService: "org.grove.test.inference"), username: "fixture"
        )
        let platform = LLMOpenAIPlatform(configuration: .init(authToken: token))
        let grove = Grove(standard: DefaultStandard(), modules: [platform], storage: GroveStorage())
        let registeredStorage = try #require(grove.module(KeychainStorage.self))
        let schema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini))
        #expect(platform(with: schema).keychainStorage === registeredStorage)
    }

    @MainActor
    @Test
    func keychainDependencyFollowsTheSchemaTokenOverride() {
        let token = RemoteLLMInferenceAuthToken.keychain(
            tag: .genericPassword(forService: "org.grove.test.inference"), username: "fixture"
        )
        let constantPlatform = LLMOpenAIPlatform(configuration: .init(authToken: .constant("fixture")))
        let keychain = KeychainStorage()
        let grove = Grove(standard: DefaultStandard(), modules: [constantPlatform, keychain], storage: GroveStorage())
        defer { withExtendedLifetime(grove) {} }

        let keychainSchema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini, overwritingAuthToken: token))
        #expect(constantPlatform(with: keychainSchema).keychainStorage === keychain)

        let keychainPlatform = LLMOpenAIPlatform(configuration: .init(authToken: token))
        let constantSchema = LLMOpenAISchema(parameters: .init(modelType: .gpt5_4_mini, overwritingAuthToken: .constant("fixture")))
        #expect(keychainPlatform(with: constantSchema).keychainStorage == nil)
    }
    #endif
}
