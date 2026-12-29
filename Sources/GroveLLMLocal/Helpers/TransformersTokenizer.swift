//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if MLX
import Foundation
import MLXLMCommon
import Tokenizers


// periphery:ignore - used only from physical-device builds (the scan indexes a simulator destination)
/// Loads the tokenizer of a downloaded model with `swift-transformers`.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    /// The chat template in the Jinja format that replaces the template of the model.
    let chatTemplate: String?
    
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory)
        if chatTemplate == nil, !tokenizer.hasChatTemplate {
            LLMLocalSession.logger.warning(
                "GroveLLMLocal: The model has no chat template, so messages are passed to it as plain text. Set `LLMLocalParameters.chatTemplate`."
            )
        }
        return TransformersTokenizer(tokenizer: tokenizer, chatTemplate: chatTemplate)
    }
}


// periphery:ignore - used only from physical-device builds (the scan indexes a simulator destination)
/// Provides a tokenizer of `swift-transformers` to MLX.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TransformersTokenizer: MLXLMCommon.Tokenizer {
    let tokenizer: any Tokenizers.Tokenizer
    let chatTemplate: String?
    
    var bosToken: String? { tokenizer.bosToken }
    var eosToken: String? { tokenizer.eosToken }
    var unknownToken: String? { tokenizer.unknownToken }
    
    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        tokenizer.encode(text: text, addSpecialTokens: addSpecialTokens)
    }
    
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        tokenizer.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }
    
    func convertTokenToId(_ token: String) -> Int? {
        tokenizer.convertTokenToId(token)
    }
    
    func convertIdToToken(_ id: Int) -> String? {
        tokenizer.convertIdToToken(id)
    }
    
    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?, // swiftlint:disable:this discouraged_optional_collection
        additionalContext: [String: any Sendable]? // swiftlint:disable:this discouraged_optional_collection
    ) throws -> [Int] {
        do {
            return try tokenizer.applyChatTemplate(
                messages: messages,
                chatTemplate: chatTemplate.map { .literal($0) },
                addGenerationPrompt: true,
                truncation: false,
                maxLength: nil,
                tools: tools,
                additionalContext: additionalContext
            )
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            // MLX formats the messages as plain text if it receives its own error.
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
#endif
