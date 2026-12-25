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
    /// Generates the output for the prepared input and publishes it every `displayEveryNTokens` tokens.
    private func streamOutput(
        for modelInput: LMInput,
        modelContext: ModelContext,
        continuationObserver: ContinuationObserver<String, any Error>
    ) async throws {
        let (generations, task) = try generateTask(for: modelInput, modelContext: modelContext)
        let interactionId = LLMInteractionId()
        var reasoning = ""
        var answer = ""
        var tokenCount = 0
        
        for await generation in generations {
            if continuationObserver.isCancelled {
                Self.logger.warning("GroveLLMLocal: Generation cancelled by the user.")
                break
            }
            
            switch generation {
            case .reasoning(let text):
                reasoning += text
            case .chunk(let text):
                answer += text
            case .info(let info):
                log(info)
                continue
            case .toolCall, .rejectedToolCall, .steering:
                continue
            }
            
            tokenCount += 1
            if tokenCount.isMultiple(of: schema.parameters.displayEveryNTokens) {
                await publish(reasoning: reasoning, answer: answer, interactionId: interactionId, to: continuationObserver.continuation)
                reasoning = ""
                answer = ""
            }
        }
        
        // The model has to stay loaded until the GPU finished the work that is already scheduled.
        task.cancel()
        await task.value
        
        await publish(reasoning: reasoning, answer: answer, interactionId: interactionId, to: continuationObserver.continuation)
        await MainActor.run {
            context.completeAssistantThinkingStreaming(for: interactionId)
            if schema.injectIntoContext {
                context.markAssistantOutputCompleted()
            }
        }
    }
    
    // periphery:ignore - called only from physical-device builds (the scan indexes a simulator destination)
    /// Starts the generation, which separates the reasoning of the model from its answer.
    private func generateTask(for modelInput: LMInput, modelContext: ModelContext) throws -> (AsyncStream<Generation>, Task<Void, Never>) {
        var configuration = modelContext.configuration
        // The session offers no tools, but MLX always searches the answer for tool calls and removes them.
        // The default format also matches plain JSON. The marker of the LFM 2 format does not occur in regular answers.
        // The GPT-OSS format has to stay, as it also describes how reasoning and answer are separated.
        if configuration.toolCallFormat != .gptOSS {
            configuration.toolCallFormat = .lfm2
        }
        
        // MLX does not know the reasoning format of every model, such as SmolLM3. These models use the common `<think>` tags.
        let reasoning = configuration.reasoningConfig ?? .alwaysOnThinking
        configuration.reasoningConfig = reasoning
        
        return MLXLMCommon.generateTask(
            promptTokenCount: modelInput.text.tokens.size,
            modelConfiguration: configuration,
            tokenizer: modelContext.tokenizer,
            iterator: try TokenIterator(input: modelInput, model: modelContext.model, parameters: generationParameters),
            // The chat templates of some models already open the reasoning in the prompt.
            reasoningPrimedInside: ReasoningEventEmitter.promptEndsInsideReasoning(
                promptTokens: modelInput.text.tokens.asArray(Int.self),
                config: reasoning,
                tokenizer: modelContext.tokenizer
            )
        )
    }
    
    // periphery:ignore - called only from physical-device builds (the scan indexes a simulator destination)
    /// Adds the reasoning to the context and yields the answer.
    private func publish(
        reasoning: String,
        answer: String,
        interactionId: LLMInteractionId,
        to continuation: AsyncThrowingStream<String, any Error>.Continuation
    ) async {
        await MainActor.run {
            if !reasoning.isEmpty {
                context.append(assistantThinkingDelta: reasoning, interactionId: interactionId)
            }
            if !answer.isEmpty {
                context.completeAssistantThinkingStreaming(for: interactionId)
                if schema.injectIntoContext {
                    context.append(assistantOutputDelta: answer, isComplete: false, interactionId: interactionId)
                }
            }
        }
        if !answer.isEmpty {
            Self.logger.debug("GroveLLMLocal: Yielded token: \(answer, privacy: .public)")
            continuation.yield(answer)
        }
    }
    
    // periphery:ignore - called only from physical-device builds (the scan indexes a simulator destination)
    private func log(_ info: GenerateCompletionInfo) {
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
