//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GeneratedOpenAIClient
@testable import GroveLLM
@testable import GroveLLMOpenAI
import GroveTesting
import Testing


/// Covers the parameters a caller sets actually reaching the request, on whichever API the model takes.
///
/// Which path a model takes is decided for it: the two Chat Completions model ids go one way and everything else,
/// including the GPT-5 and GPT-6 lines, goes the other. So a parameter honoured on only one path is a bug the caller
/// cannot see: switching model changes whether their setting does anything, with nothing in the request, the logs,
/// or the response to say so. ``aResponseFormatIsSentOnEitherPath`` asserts both paths together for that reason.
@Suite("LLM OpenAI Model Parameters")
class LLMOpenAIModelParameterTests: LLMOpenAIInferenceTests {
    @MainActor
    @Test("A requested response format is sent, whichever API the model takes")
    func aResponseFormatIsSentOnEitherPath() async throws {
        // GPT-5.4 mini goes to the Responses API, GPT-4o to Chat Completions.
        let responsesSession = try makeParameterSession(modelType: .gpt5_4_mini, responseFormat: .jsonObject)
        responsesSession.context.append(userMessage: "Answer in JSON.")
        let chatSession = try makeParameterSession(modelType: .gpt4o, responseFormat: .jsonObject)
        chatSession.context.append(userMessage: "Answer in JSON.")

        guard case let .json(responsesBody) = try await responsesSession.openAIResponsesQuery(stream: false).body else {
            Issue.record("Expected a JSON body on the Responses path")
            return
        }
        guard case .ResponseFormatJsonObject = try #require(responsesBody.value1.value2.text?.format) else {
            Issue.record("The Responses request has to carry the format under `text`, got \(String(describing: responsesBody.value1.value2.text))")
            return
        }

        guard case let .json(chatBody) = try await chatSession.openAIChatQuery().body else {
            Issue.record("Expected a JSON body on the Chat Completions path")
            return
        }
        guard case .ResponseFormatJsonObject = try #require(chatBody.value2.response_format) else {
            Issue.record("The Chat Completions request has to carry `response_format`")
            return
        }
    }

    @MainActor
    @Test("A gateway that refuses the usage field can leave it out", arguments: [true, false])
    func streamUsageIsRequestedUnlessDisabled(requestsStreamUsage: Bool) async throws {
        let platform = LLMOpenAIPlatform(
            configuration: .init(authToken: .constant("fixture"), requestsStreamUsage: requestsStreamUsage)
        )
        let session = platform(with: LLMOpenAISchema(parameters: .init(modelType: .gpt4o), injectIntoContext: true))
        session.context.append(userMessage: "Hello!")
        guard case let .json(body) = try await session.openAIChatQuery().body else {
            Issue.record("Expected a JSON body")
            return
        }
        #expect(body.value2.stream_options?.include_usage == (requestsStreamUsage ? true : nil))
        #expect((body.value2.stream_options == nil) == !requestsStreamUsage)
    }

    @MainActor
    @Test("A requested reasoning effort is sent, whichever API the model takes")
    func aReasoningEffortIsSentOnEitherPath() async throws {
        let responsesSession = try makeParameterSession(modelType: .gpt6_2_sol, reasoningEffort: .low)
        responsesSession.context.append(userMessage: "Hello!")
        guard case let .json(responsesBody) = try await responsesSession.openAIResponsesQuery(stream: false).body else {
            Issue.record("Expected a JSON body on the Responses path")
            return
        }
        #expect(responsesBody.value1.value3.reasoning?.effort == .low)
        #expect(responsesBody.value1.value3.reasoning?.summary == .auto)

        responsesSession.context.append(userMessage: "Hello again!")
        guard case let .json(chatBody) = try await responsesSession.openAIChatQuery().body else {
            Issue.record("Expected a JSON body on the Chat Completions path")
            return
        }
        #expect(chatBody.value2.reasoning_effort == .low)
    }

    @Test("Every reasoning effort has the value of the API")
    func reasoningEffortValues() {
        for effort in LLMOpenAIModelParameters.ReasoningEffort.allCases {
            #expect(effort.openAiRepresentation.rawValue == effort.rawValue)
        }
    }

    @MainActor
    @Test("The Responses request has the JSON structure of the API")
    func responsesRequestStructure() async throws {
        let session = try makeParameterSession(modelType: .gpt5_4_mini, responseFormat: .jsonObject, reasoningEffort: .low)
        session.context.append(userMessage: "Answer in JSON.")
        guard case let .json(body) = try await session.openAIResponsesQuery().body else {
            Issue.record("Expected a JSON body")
            return
        }

        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        #expect(json["model"] as? String == "gpt-5.4-mini")
        #expect(json["stream"] as? Bool == true)
        #expect((json["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        #expect(((json["text"] as? [String: Any])?["format"] as? [String: Any])?["type"] as? String == "json_object")
        let input = try #require(json["input"] as? [[String: Any]])
        #expect(input.last?["role"] as? String == "user")
    }

    @MainActor
    @Test("A caller who asks for nothing sends nothing")
    func noResponseFormatMeansNoField() async throws {
        let session = try makeParameterSession(modelType: .gpt5_4_mini, responseFormat: nil)
        session.context.append(userMessage: "Hello!")

        guard case let .json(body) = try await session.openAIResponsesQuery(stream: false).body else {
            Issue.record("Expected a JSON body")
            return
        }
        #expect(body.value1.value2.text == nil, "an unset format must not put an empty `text` on the request")
        #expect(body.value1.value3.reasoning?.effort == nil)
    }

    @MainActor
    private func makeParameterSession(
        modelType: OpenAIPlatformDefinition.ModelType,
        responseFormat: LLMOpenAIModelParameters.ResponseFormat? = nil,
        reasoningEffort: LLMOpenAIModelParameters.ReasoningEffort? = nil
    ) throws -> LLMOpenAISession {
        try initTestLLMSession(
            LLMOpenAISchema(
                parameters: .init(modelType: modelType),
                modelParameters: .init(responseFormat: responseFormat, reasoningEffort: reasoningEffort),
                injectIntoContext: true
            )
        )
    }
}
