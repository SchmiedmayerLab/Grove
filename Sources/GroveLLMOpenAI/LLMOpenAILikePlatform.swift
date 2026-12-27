//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GeneratedOpenAIClient
import Grove
import GroveFoundation
#if canImport(Security)
public import GroveKeychainStorage
#endif
public import GroveLLM


private final class DenyRedirects: NSObject, URLSessionTaskDelegate {
    // The streaming transport's task delegate forwards callbacks it does not implement to the session delegate.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Return the original HTTP response to the client without sending the proposed request.
        completionHandler(nil)
    }
}


/// A `LLMPlatform` that is interoperable with the OpenAI API.
@available(iOS 18, macOS 15, watchOS 11, *)
public final class LLMOpenAILikePlatform<PlatformDefinition: LLMOpenAILikePlatformDefinition>: LLMPlatform, @unchecked Sendable {
    public typealias Schema = LLMOpenAILikeSchema<PlatformDefinition>
    public typealias Session = LLMOpenAILikeSession<PlatformDefinition>

    /// Configuration of the platform.
    public let configuration: LLMOpenAILikePlatformConfiguration<PlatformDefinition>
    /// Queue that processed the LLM inference tasks in a structured concurrency manner.
    let queue: LLMInferenceQueue<String>
    let urlSession: URLSession

    #if canImport(Security)
    @Dependency(KeychainStorage.self) private var keychainStorage: KeychainStorage?
    #endif

    @MainActor public var state: LLMPlatformState {
        self.queue.platformState
    }

    /// Creates an instance of the ``LLMOpenAIPlatform``.
    ///
    /// - Parameters:
    ///     - configuration: The configuration of the platform.
    public init(configuration: LLMOpenAILikePlatformConfiguration<PlatformDefinition>) {
        self.configuration = configuration
        #if canImport(Security)
        if case .keychain = configuration.authToken {
            self._keychainStorage = Dependency(wrappedValue: KeychainStorage(), KeychainStorage.self)
        }
        #endif
        self.urlSession = Self.makeURLSession(configuration: configuration)
        self.queue = LLMInferenceQueue(
            maxConcurrentTasks: configuration.concurrentStreams,
            taskPriority: configuration.taskPriority
        )
    }

    private static func makeURLSession(configuration: LLMOpenAILikePlatformConfiguration<PlatformDefinition>) -> URLSession {
        guard configuration.responseStorage == .disabled || configuration.resourceTimeout != nil else {
            let shared = URLSession.shared
            guard configuration.timeout != shared.configuration.timeoutIntervalForRequest else {
                return shared
            }
            let settings = URLSessionConfiguration.default
            settings.timeoutIntervalForRequest = configuration.timeout
            return URLSession(configuration: settings)
        }
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = configuration.timeout
        if let resourceTimeout = configuration.resourceTimeout {
            settings.timeoutIntervalForResource = resourceTimeout
        }
        settings.urlCache = nil
        return URLSession(configuration: settings, delegate: DenyRedirects(), delegateQueue: nil)
    }


    public func run() async {
        do {
            // Run the LLM task queue
            try await self.queue.runQueue()
        } catch is CancellationError {
            // No-op, shutdown
        } catch {
            fatalError("Inconsistent state of the LLMOpenAIPlatform: \(error)")
        }
    }

    #if canImport(Security)
    /// The credential store handed to each session.
    private func credentialStorage(for token: RemoteLLMInferenceAuthToken) -> LLMCredentialStorage? {
        guard case .keychain = token else {
            return nil
        }
        return keychainStorage ?? KeychainStorage()
    }
    #else
    /// No Keychain on this platform; tokens come from the configuration instead.
    private func credentialStorage(for _: RemoteLLMInferenceAuthToken) -> LLMCredentialStorage? { nil }
    #endif

    func authToken(for schema: Schema) -> RemoteLLMInferenceAuthToken {
        schema.parameters.overwritingAuthToken ?? configuration.authToken
    }

    public func callAsFunction(with llmSchema: LLMOpenAILikeSchema<PlatformDefinition>) -> LLMOpenAILikeSession<PlatformDefinition> {
        Session(self, schema: llmSchema, keychainStorage: credentialStorage(for: authToken(for: llmSchema)))
    }


    deinit {
        if self.urlSession !== URLSession.shared {
            self.urlSession.invalidateAndCancel()
        }
        self.queue.shutdown()   // Safeguard shutdown of queue (should happen upon `ServiceModule/run() cancellation)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LLMOpenAILikePlatform {
    /// The platform's default credentials username for storing an API key to the keychain.
    static var credentialsUsername: String {
        "\(PlatformDefinition.platformName)_Token"
    }
    
    #if canImport(Security)
    /// Deletes the platform's API key credentials from the keychain.
    ///
    /// - Note: This function requires that the platform's configuration use a keychain-based auth token.
    ///     Otherwise, nothing will be done.
    public func clearApiKeyCredentials(in keychain: KeychainStorage) throws {
        switch configuration.authToken {
        case let .keychain(tag, username):
            try keychain.deleteCredentials(withUsername: username, for: tag)
        case .none, .constant, .closure:
            break
        }
    }
    #endif
}
