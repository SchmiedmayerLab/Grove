//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
#if MLX
import Hub
import MLXLLM
import MLXLMCommon


@available(iOS 18, macOS 15, watchOS 11, *)
extension LLMLocalSession {
    /// Checks if all files needed to load a model are present on the device.
    ///
    /// The weights of larger models are split into several files, which state their number in their name.
    ///
    /// - Parameter modelID: The Huggingface ID of the model.
    /// - Returns: `false` if the model was not downloaded or its download was interrupted.
    package static func isModelDownloaded(_ modelID: String) -> Bool {
        let directory = hubApi.localRepoLocation(Hub.Repo(id: modelID))
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path()) else {
            return false
        }
        let weightFiles = files.filter { $0.hasSuffix(".safetensors") }
        let expectedCount = weightFiles
            .compactMap { $0.wholeMatch(of: /.+-of-(\d+)\.safetensors/) }
            .compactMap { Int($0.output.1) }
            .max() ?? 1
        return weightFiles.count >= expectedCount && files.contains("tokenizer.json")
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
            Self.logger.error("GroveLLMLocal: Local LLM file could not be opened, indicating that the model file doesn't exist")
            return false
        }
        
        do {
            let modelContainer = try await LLMModelFactory.shared.loadContainer(
                from: Self.hubApi.localRepoLocation(Hub.Repo(id: self.schema.configuration.name)),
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
            Self.logger.error("GroveLLMLocal: Failed to load local `modelContainer`")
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
