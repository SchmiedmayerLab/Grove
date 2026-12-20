//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2022 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import GeneratedOpenAIClient
public import OpenAPIRuntime


/// Whether a Responses API result is stored for later retrieval by response ID.
public enum LLMOpenAIResponseStorage: Sendable {
    /// Omit the request field and use the provider default.
    case providerDefault
    /// Request storage and use the provider's response ID to continue the conversation.
    case enabled
    /// Disable response storage. Later requests replay locally available context.
    /// Use this for conversations without tools or assistant-generated images.
    case disabled
}


/// Represents the configuration of an OpenAI-like `LLMPlatform`.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct LLMOpenAILikePlatformConfiguration<PlatformDefinition: LLMOpenAILikePlatformDefinition> {
    /// The platform's model type.
    public typealias ModelType = PlatformDefinition.ModelType

    /// The server endpoint that the inference tasks are dispatched to.
    public let serverUrl: URL
    /// The OpenAI API token on a global basis.
    public let authToken: RemoteLLMInferenceAuthToken
    /// How the API a request is served over is picked.
    public let apiMode: LLMOpenAIAPIModePolicy
    /// Whether a Responses API request whose stream the provider rejects before sending any response event is retried
    /// without streaming.
    public let streamingFallback: Bool
    /// The response storage policy for the Responses API.
    public let responseStorage: LLMOpenAIResponseStorage
    /// Indicates the maximum number of concurrent streams to the OpenAI API.
    public let concurrentStreams: Int
    /// Maximum interval without receiving more data, in seconds.
    public let timeout: TimeInterval
    /// Maximum total time of one attempt of an OpenAI request, including its streaming response.
    ///
    /// Each retry the ``retryPolicy`` makes and the unstreamed fallback are attempts of their own, so a request can take
    /// longer overall.
    public let resourceTimeout: TimeInterval?
    /// Whether a streamed Chat Completions request asks for its token usage (`stream_options.include_usage`).
    public let requestsStreamUsage: Bool
    /// The retry policy that should be used.
    public let retryPolicy: RetryPolicy
    /// The task priority of the initiated LLM inference tasks.
    public let taskPriority: TaskPriority
    /// Additional middlewares that should be used by the client.
    ///
    /// The `ClientMiddleware` instances specified here are placed after any other middleware configured by GroveLLM (e.g., the retry mechanism).
    public let middlewares: [any ClientMiddleware]
    /// Overrides the network transport while retaining Grove's authentication and inference middleware.
    public let transport: (any ClientTransport)?

    
    /// Creates the ``LLMOpenAIPlatformConfiguration`` which configures the Grove ``LLMOpenAIPlatform``.
    ///
    /// - Parameters:
    ///   - serverUrl: The server `URL` that the inference tasks are dispatched to. Defaults to the OpenAI API endpoint specified in the OpenAI OpenAPI document.
    ///   - authToken: Specifies the OpenAI API token on a global basis.
    ///   - apiMode: How the API a request is served over is picked. Defaults to letting each model decide, which is
    ///     what the platform's own endpoint expects. Prefer `.fixed(.responses)` for compatible gateways; use
    ///     `.fixed(.chatCompletions)` only when the gateway does not implement the Responses API.
    ///   - streamingFallback: Whether a Responses API request whose stream the provider rejects before sending any
    ///     response event, or answers with a body that is not an event stream, is retried without streaming.
    ///     Defaults to `true`, which keeps a gateway that serves `/v1/responses` but cannot stream it usable: the
    ///     answer arrives in one piece instead of not at all. A stream that reports a failure, produces output or ends
    ///     without its terminal event is not retried.
    ///   - responseStorage: The response storage policy. The default omits the wire field.
    ///   - concurrentStreams: Indicates the maximum number of concurrent streams to the OpenAI API, defaults to `10`.
    ///   - timeout: The interval without receiving more data, in seconds. Defaults to 60.
    ///   - resourceTimeout: The limit of one attempt in seconds, including its streaming response. Each retry and the
    ///     unstreamed fallback start anew. Nil uses the URL session default.
    ///   - requestsStreamUsage: Whether a streamed Chat Completions request asks for its token usage, defaults to `true`.
    ///     Pass `false` for a gateway that refuses requests with the field `stream_options`; their usage is then unknown.
    ///   - retryPolicy: The retry policy that should be used, defaults to `3` retry attempts.
    ///   - taskPriority: The task priority of the initiated LLM inference tasks, defaults to `.userInitiated`.
    ///   - middlewares: Additional middlewares that should be used for requests.
    ///   - transport: Optional transport. A custom transport owns timeouts, redirects, and body processing.
    public init(
        serverUrl: URL = PlatformDefinition.defaultServerUrl,
        authToken: RemoteLLMInferenceAuthToken,
        apiMode: LLMOpenAIAPIModePolicy = .perModel,
        streamingFallback: Bool = true,
        responseStorage: LLMOpenAIResponseStorage = .providerDefault,
        concurrentStreams: Int = 10,
        timeout: TimeInterval = 60,
        resourceTimeout: TimeInterval? = nil,
        requestsStreamUsage: Bool = true,
        retryPolicy: RetryPolicy = .attempts(3),
        taskPriority: TaskPriority = .userInitiated,
        middlewares: [any ClientMiddleware] = [],
        transport: (any ClientTransport)? = nil
    ) {
        self.serverUrl = serverUrl
        self.authToken = authToken
        self.apiMode = apiMode
        self.streamingFallback = streamingFallback
        self.responseStorage = responseStorage
        self.concurrentStreams = concurrentStreams
        self.timeout = timeout
        self.resourceTimeout = resourceTimeout
        self.requestsStreamUsage = requestsStreamUsage
        self.retryPolicy = retryPolicy
        self.taskPriority = taskPriority
        self.middlewares = middlewares
        self.transport = transport
    }
}


#if canImport(Security)
public import GroveKeychainStorage


@available(iOS 18, macOS 15, watchOS 11, *)
extension CredentialsTag {
    /// Constructs the canonical tag for storing the specified platform's API keys in the keychain.
    public static func `for`(_ platformDef: (some LLMOpenAILikePlatformDefinition).Type) -> Self {
        .genericPassword(forService: platformDef.platformServiceIdentifier)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension RemoteLLMInferenceAuthToken {
    /// Configures an auth token that uses the platform's default username and service identifier.
    public static func keychain<D>(for platform: LLMOpenAILikePlatform<D>.Type) -> Self {
        .keychain(
            tag: .for(D.self),
            username: platform.credentialsUsername
        )
    }
}
#endif
