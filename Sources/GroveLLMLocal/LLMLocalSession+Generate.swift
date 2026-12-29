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
import MLX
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
    
    // periphery:ignore - read only from physical-device builds (the scan indexes a simulator destination)
    /// The variables that the chat template of the model receives in addition to the messages.
    private var chatTemplateContext: [String: any Sendable] {
        // Chat templates that do not support this variable ignore it.
        schema.parameters.reasoning.map { ["enable_thinking": $0 == .enabled] } ?? [:]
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
        
        let modelInput: LMInput
        do {
            modelInput = try await modelContainer.prepare(input: .init(messages: messages, additionalContext: chatTemplateContext))
        } catch {
            await handleError("Failed to format chat with given context: \(error)", error: .illegalContext, continuation: continuationObserver.continuation)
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
        let (generations, task) = try generateTask(for: modelInput, modelContext: modelContext, gate: await inferenceGate())
        let interactionId = LLMInteractionId()
        var reasoning = ""
        var answer = ""
        var hasAnswer = false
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
                hasAnswer = true
            case .info(let info):
                log(info, hasAnswer: hasAnswer)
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
    /// A gate that pauses the generation and updates the ``state`` while the app is not active.
    private func inferenceGate() async -> InferenceGate {
        let gate = InferenceGate {
            StreamOrDevice.default.stream.synchronize()
        }
        await gate.followAppActivity { [weak self] isPaused in
            // The gate can outlive the generation, so the outcome of the generation stays unchanged.
            guard let self, state == (isPaused ? .generating : .paused) else {
                return
            }
            state = isPaused ? .paused : .generating
        }
        return gate
    }
    
    // periphery:ignore - called only from physical-device builds (the scan indexes a simulator destination)
    /// Starts the generation, which separates the reasoning of the model from its answer.
    private func generateTask(
        for modelInput: LMInput,
        modelContext: ModelContext,
        gate: InferenceGate
    ) throws -> (AsyncStream<Generation>, Task<Void, Never>) {
        // Reading the tokens of the prompt already uses the GPU, as it converts them to `Int`.
        gate.checkpoint()
        
        var configuration = modelContext.configuration
        // The session offers no tools, but MLX always searches the answer for tool calls and removes them.
        // The default format also matches plain JSON. The marker of the LFM 2 format does not occur in regular answers.
        // Two formats have to stay, as they also describe how reasoning and answer are separated.
        switch configuration.toolCallFormat {
        case .gptOSS, .atem:
            break
        default:
            configuration.toolCallFormat = .lfm2
        }
        
        // MLX does not know the reasoning format of every model, such as SmolLM3. These models use the common `<think>` tags.
        let reasoning = configuration.reasoningConfig ?? .alwaysOnThinking
        configuration.reasoningConfig = reasoning
        // The chat templates of some models already open the reasoning in the prompt.
        // This reads the prompt, which would wait for the GPU once the iterator has started to process it.
        let promptOpensReasoning = ReasoningEventEmitter.promptEndsInsideReasoning(
            promptTokens: modelInput.text.tokens.asArray(Int.self),
            config: reasoning,
            tokenizer: modelContext.tokenizer
        )
        
        do {
            let (generations, task) = MLXLMCommon.generateTask(
                promptTokenCount: modelInput.text.tokens.size,
                modelConfiguration: configuration,
                tokenizer: modelContext.tokenizer,
                iterator: try PausingTokenIterator(input: modelInput, model: modelContext.model, parameters: generationParameters, gate: gate),
                reasoningPrimedInside: promptOpensReasoning
            )
            // Independent of the consumer, which needs the main thread. The main thread waits for the gate when the app enters the background.
            Task {
                await task.value
                gate.finish()
            }
            return (generations, task)
        } catch {
            // Parts of the prompt can still be scheduled.
            StreamOrDevice.default.stream.synchronize()
            gate.finish()
            throw error
        }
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
    private func log(_ info: GenerateCompletionInfo, hasAnswer: Bool) {
        if info.stopReason == .length {
            if hasAnswer {
                Self.logger.debug("GroveLLMLocal: Max output length exceeded.")
            } else {
                Self.logger.warning(
                    """
                    GroveLLMLocal: The model reached the maximum output length while reasoning and gave no answer. \
                    Increase `LLMLocalParameters.maxOutputLength` or disable the reasoning with `LLMLocalParameters.reasoning`.
                    """
                )
            }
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
