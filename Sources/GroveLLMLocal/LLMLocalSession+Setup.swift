//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if MLX
package import Foundation
import GroveFoundation
import GroveLLM
import Hub
import MLXLLM
import MLXLMCommon


@available(iOS 18, macOS 15, watchOS 11, *)
extension LLMLocalSession {
    /// Indicates if the session can generate without loading the model first.
    ///
    /// The ``state`` does not tell this, as it also describes the outcome of the last generation.
    @MainActor private var isModelLoaded: Bool {
#if targetEnvironment(simulator)
        // The mock session has no model.
        state != .uninitialized
#else
        modelContainer != nil
#endif
    }
    
    /// The directory in which the files of a model are stored.
    ///
    /// - Parameter modelID: The Huggingface ID of the model.
    package static func modelDirectory(for modelID: String) -> URL {
        hubApi.localRepoLocation(Hub.Repo(id: modelID))
    }
    
    /// Checks if a model is completely downloaded.
    ///
    /// - Parameter modelID: The Huggingface ID of the model.
    package static func isModelDownloaded(_ modelID: String) -> Bool {
        let files = try? FileManager.default.contentsOfDirectory(at: modelDirectory(for: modelID), includingPropertiesForKeys: nil)
        return LLMLocalModelFiles.areComplete(files?.map(\.lastPathComponent) ?? [])
    }
    
    /// Loads the model, unless it is already loaded.
    ///
    /// Concurrent calls wait for each other, so that the model is loaded only once.
    func _setup(continuation: AsyncThrowingStream<String, any Error>.Continuation?) async -> Bool { // swiftlint:disable:this identifier_name
        await setupSemaphore.wait()
        defer {
            setupSemaphore.signal()
        }
        
        if await isModelLoaded {
            return true
        }
#if targetEnvironment(simulator)
        await mockSetup()
        return true
#else
        return await loadModel(continuation: continuation)
#endif
    }
    
#if targetEnvironment(simulator)
    private func mockSetup() async {
        await MainActor.run {
            self.state = .loading
        }
        try? await Task.sleep(for: .seconds(1))
        await MainActor.run {
            self.state = .ready
        }
    }
#else
    private func loadModel(continuation: AsyncThrowingStream<String, any Error>.Continuation?) async -> Bool {
        await MainActor.run {
            self.state = .loading
        }
        
        guard Self.isModelDownloaded(self.schema.configuration.name) else {
            if let continuation {
                await finishGenerationWithError(LLMLocalError.modelNotFound, on: continuation)
            }
            await MainActor.run {
                self.state = .uninitialized
            }
            Self.logger.error("GroveLLMLocal: Local LLM file could not be opened, indicating that the model file doesn't exist")
            return false
        }
        
        do {
            let modelContainer = try await loadModelContainer()
            await modelContainer.update { modelContext in
                let extraEOSTokens = self.schema.parameters.extraEOSTokens
                modelContext.configuration.extraEOSTokens = extraEOSTokens
                // MLX only compares `extraEOSTokens` with single tokens. The stop strings also match text that spans several tokens.
                modelContext.configuration.stopStrings = (modelContext.configuration.stopStrings ?? []).union(extraEOSTokens)
            }
            
            let numParams = await modelContainer.perform { modelContext in
                modelContext.model.numParameters()
            }
            
            await MainActor.run {
                self.modelContainer = modelContainer
                self.numParameters = numParams
                self.state = .ready
            }
        } catch {
            continuation?.yield(with: .failure(error))
            await MainActor.run {
                self.state = .uninitialized
            }
            Self.logger.error("GroveLLMLocal: Failed to load local `modelContainer`: \(error)")
            return false
        }
        return true
    }
    
    /// Loads the model once the app is active, and again if the app became inactive while loading failed.
    ///
    /// Loading uses the GPU as well, but it cannot be paused.
    private func loadModelContainer() async throws -> ModelContainer {
        while true {
            let gate = InferenceGate()
            await gate.followAppActivity()
            do {
                return try await withTaskExecutorPreference(InferenceExecutor()) {
                    gate.checkpoint()
                    defer {
                        gate.finish()
                    }
                    return try await LLMModelFactory.shared.loadContainer(
                        from: Self.modelDirectory(for: self.schema.configuration.name),
                        using: TransformersTokenizerLoader(chatTemplate: self.schema.parameters.chatTemplate)
                    )
                }
            } catch where gate.wasInterrupted {
                Self.logger.warning("GroveLLMLocal: Loading the model again, as the app was not active: \(error)")
            }
        }
    }
#endif
}
#endif
