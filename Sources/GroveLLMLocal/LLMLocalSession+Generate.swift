//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
#if MLX
import GroveChat
import GroveLLM
import MLXLMCommon
import os


@available(iOS 18, macOS 15, watchOS 11, *)
extension LLMLocalSession {
    // periphery:ignore - read only from physical-device builds (the scan indexes a simulator destination)
    private var generationParameters: GenerateParameters {
        .init(
            maxTokens: schema.parameters.maxOutputLength,
            temperature: schema.samplingParameters.temperature,
            topP: schema.samplingParameters.topP,
            repetitionPenalty: schema.samplingParameters.penaltyRepeat,
            repetitionContextSize: schema.samplingParameters.repetitionContextSize,
            seed: schema.parameters.seed
        )
    }
    
    // swiftlint:disable:next identifier_name
    func _generate(
        with continuationObserver: ContinuationObserver<String, any Error>
    ) async {
        // Check if the generation has been cancelled
        if continuationObserver.isCancelled {
            Self.logger.warning("GroveLLMLocal: Generation cancelled by the user.")
            return
        }

        await MainActor.run {
            self.state = .generating
        }

#if targetEnvironment(simulator)
        await _mockGenerate(continuationObserver: continuationObserver)
        return
#else
        guard let modelContainer = await self.modelContainer else {
            await handleError("Failed to load `modelContainer`", error: .modelNotFound, continuation: continuationObserver.continuation)
            return
        }
        
        let messages = if await !self.customContext.isEmpty {
            await self.customContext
        } else {
            await self.context.formattedChat
        }
        
        guard let modelInput = try? await modelContainer.prepare(input: .init(messages: messages)) else {
            await handleError("Failed to format chat with given context", error: .illegalContext, continuation: continuationObserver.continuation)
            return
        }

        if continuationObserver.isCancelled {
            Self.logger.warning("GroveLLMLocal: Generation cancelled by the user.")
            await MainActor.run {
                self.state = .ready
            }
            return
        }

        do {
            try await modelContainer.perform(nonSendable: modelInput) { modelContext, modelInput in
                try await self.streamOutput(for: modelInput, modelContext: modelContext, continuationObserver: continuationObserver)
            }
            
            await MainActor.run {
                continuationObserver.continuation.finish()
                self.state = .ready
            }
        } catch {
            await handleError("Generation ended with error: \(error)", error: .generationError, continuation: continuationObserver.continuation)
            return
        }
#endif
    }
    
    // periphery:ignore - called only from physical-device builds (the scan indexes a simulator destination)
    /// Generates the output for the prepared input and yields it every `displayEveryNTokens` tokens.
    private func streamOutput(
        for modelInput: LMInput,
        modelContext: ModelContext,
        continuationObserver: ContinuationObserver<String, any Error>
    ) async throws {
        let (generations, task) = try generateTokensTask(input: modelInput, parameters: generationParameters, context: modelContext)
        // A character can span several tokens. The detokenizer holds back incomplete characters.
        var detokenizer = modelContext.tokenizer.makeStreamingDetokenizer()
        var tokenCount = 0
        
        for await generation in generations {
            if continuationObserver.isCancelled {
                Self.logger.warning("GroveLLMLocal: Generation cancelled by the user.")
                break
            }
            
            switch generation {
            case .token(let token):
                detokenizer.append(token: token)
                tokenCount += 1
                if tokenCount.isMultiple(of: schema.parameters.displayEveryNTokens), let text = detokenizer.next() {
                    await yield(text, isComplete: false, to: continuationObserver.continuation)
                }
            case .info(let info):
                if info.stopReason == .length {
                    Self.logger.debug("GroveLLMLocal: Max output length exceeded.")
                }
                Self.logger.debug(
                    """
                    GroveLLMLocal:
                    Prompt Tokens per second: \(info.promptTokensPerSecond, privacy: .public)
                    Generation tokens per second: \(info.tokensPerSecond, privacy: .public)
                    """
                )
            }
        }
        
        // The model has to stay loaded until the GPU finished the work that is already scheduled.
        task.cancel()
        await task.value
        
        await yield(detokenizer.finish() ?? "", isComplete: true, to: continuationObserver.continuation)
    }
    
    // periphery:ignore - called only from physical-device builds (the scan indexes a simulator destination)
    private func yield(
        _ text: String,
        isComplete: Bool,
        to continuation: AsyncThrowingStream<String, any Error>.Continuation
    ) async {
        if !text.isEmpty {
            Self.logger.debug("GroveLLMLocal: Yielded token: \(text, privacy: .public)")
            continuation.yield(text)
        }
        
        if schema.injectIntoContext {
            await MainActor.run {
                context.append(assistantOutputDelta: text, isComplete: isComplete)
            }
        }
    }
    
    // periphery:ignore - called only from physical-device builds (the scan indexes a simulator destination)
    private func handleError(_ message: String, error: LLMLocalError, continuation: AsyncThrowingStream<String, any Error>.Continuation) async {
        Self.logger.error("GroveLLMLocal: \(message)")
        await finishGenerationWithError(error, on: continuation)
    }
    
    private func _mockGenerate(continuationObserver: ContinuationObserver<String, any Error>) async {
        let tokens = [
            "Mock ", "Message ", "from ", "GroveLLM! ",
            "**Using GroveLLMLocal only works on physical devices.**",
            "\n\n",
            String(localized: "LLM_MLX_NOT_SUPPORTED_WORKAROUND", bundle: .module)
        ]
        
        for token in tokens {
            try? await Task.sleep(for: .seconds(1))
            if continuationObserver.isCancelled {
                Self.logger.error("GroveLLMLocal: Generation cancelled by the user.")
                break
            }

            continuationObserver.continuation.yield(token)
        }
        
        continuationObserver.continuation.finish()
        await MainActor.run {
            // Only the writer of the context may close the message: when the consumer appends the
            // deltas itself, completing here races it and splits the answer in two.
            if self.schema.injectIntoContext {
                self.context.markAssistantOutputCompleted()
            }
            self.state = .ready
        }
    }
}
#endif
