//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if MLX
import Foundation
import GroveLLM
import MLXLMCommon


// periphery:ignore - used only from physical-device builds (the scan indexes a simulator destination)
/// A `TokenIterator` that waits while its ``InferenceGate`` is closed, both between tokens and while it processes the prompt.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PausingTokenIterator: TokenIteratorProtocol {
    private var base: TokenIterator
    private let gate: InferenceGate
    
    var maxTokens: Int? { base.maxTokens }
    var tokenCount: Int { base.tokenCount }
    var promptPrefillTime: TimeInterval { base.promptPrefillTime }
    
    
    init(input: LMInput, model: any LanguageModel, parameters: GenerateParameters, gate: InferenceGate) throws {
        var parameters = parameters
        // MLX processes a long prompt in several parts and calls this closure after each of them.
        parameters.prefill.progress = { _, _ in
            gate.leave()
            gate.enter()
        }
        gate.enter()
        defer {
            gate.leave()
        }
        self.base = try TokenIterator(input: input, model: model, parameters: parameters)
        self.gate = gate
    }
    
    
    mutating func next() -> Int? {
        gate.enter()
        defer {
            gate.leave()
        }
        return base.next()
    }
}
#endif
