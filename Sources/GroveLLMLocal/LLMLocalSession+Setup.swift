//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if MLX
package import Foundation
import Hub
import MLXLLM
import MLXLMCommon


@available(iOS 18, macOS 15, watchOS 11, *)
extension LLMLocalSession {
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
    
    // swiftlint:disable:next identifier_name
    internal func _setup(continuation: AsyncThrowingStream<String, any Error>.Continuation?) async -> Bool {
#if targetEnvironment(simulator)
        return await _mockSetup(continuation: continuation)
#else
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
            let modelContainer = try await LLMModelFactory.shared.loadContainer(
                from: Self.modelDirectory(for: self.schema.configuration.name),
                using: TransformersTokenizerLoader(chatTemplate: self.schema.parameters.chatTemplate)
            )
            await modelContainer.update { modelContext in
                modelContext.configuration.extraEOSTokens = self.schema.parameters.extraEOSTokens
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
#endif
    }
    
    private func _mockSetup(continuation _: AsyncThrowingStream<String, any Error>.Continuation?) async -> Bool {
        await MainActor.run {
            self.state = .loading
        }
        try? await Task.sleep(for: .seconds(1))
        await MainActor.run {
            self.state = .ready
        }
        return true
    }
}
#endif
