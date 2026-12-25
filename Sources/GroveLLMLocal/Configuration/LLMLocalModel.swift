//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


// swiftlint:disable identifier_name
/// Represents the available LLM models.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum LLMLocalModel: Sendable {
    /// Llama 3.1, 8 Billion Parameters, Instruct Mode, 4-bit Version
    case llama3_1_8B_4bit
    /// Llama 3, 8 Billion Parameters, Instruction-Tuned, 4-bit Version
    case llama3_8B_4bit
    /// Llama 3.2, 1 Billion Parameters, Instruction-Tuned, 4-bit Version
    case llama3_2_1B_4bit
    /// Llama 3.2, 3 Billion Parameters, Instruction-Tuned, 4-bit Version
    case llama3_2_3B_4bit
    /// Llama 3.1 Aloe, Beta 8 Billion Parameters, 4-bit Version
    case llama3_1_aloe_8B_4bit
    /// Llama 3.0 Med42, 8 Billion Parameters, 4-bit Version
    case llama3_med42_8B_4bit
    /// Mistral Nemo, Instruction-Tuned, Model 2407, 4-bit Version
    case mistralNeMo4bit
    /// SmolLM, 135 Million Parameters, Instruction-Tuned, 4-bit Version
    case smolLM_135M_4bit
    /// Mistral, 7 Billion Parameters, Instruction-Tuned, Version 0.3, 4-bit Version
    case mistral7B4bit
    /// Ministral 3, 3 Billion Parameters, Instruction-Tuned, Model 2512, 4-bit Version
    case ministral3_3B_4bit
    /// Code Llama, 13 Billion Parameters, Instruction-Tuned, Hugging Face Format, 4-bit, MLX Version
    case codeLlama13b4bit
    /// Phi 2, Hugging Face Format, 4-bit, MLX Version
    case phi4bit
    /// Phi 3 Mini, 4K Context Window, Instruction-Tuned, 4-bit Version, No Q-Embedding
    case phi3_4bit
    /// Phi 3.5 Mini, Instruction-Tuned, 4-bit Version
    case phi3_5_4bit
    /// Quantized Gemma, 2 Billion Parameters, Instruction-Tuned
    case gemma2bQuantized
    /// Gemma 2, 9 Billion Parameters, Instruction-Tuned, 4-bit Version
    case gemma_2_9b_it_4bit
    /// Gemma 2, 2 Billion Parameters, Instruction-Tuned, 4-bit Version
    case gemma_2_2b_it_4bit
    /// Qwen 1.5, 0.5 Billion Parameters, Chat-Tuned, 4-bit Version
    case qwen1_5_0_5b_4bit
    /// Qwen 2, 7 Billion Parameters, 4-bit version
    case qwen2_7b_4bit
    /// OpenELM, 270 Million Parameters, Instruction-Tuned
    case openelm270m4bit
    /// DeepSeek R1 Distill Qwen 1.5 Billion Parameters, 8-bit Version
    case deepseek_r1_distill_qwen_1_5b_8bit
    /// DeepSeek R1 Distill Qwen 7 Billion Parameters,  4-bit Version
    case deepseek_r1_distill_qwen_7b_4bit
    /// DeepSeek R1 Distill Llama 8 Billion Parameters, 4-bit Version
    case deepseek_r1_distill_llama_8b_4bit
    /// Qwen 3, 0.6 Billion Parameters, 4-bit Version
    case qwen3_0_6B_4bit
    /// Qwen 3, 1.7 Billion Parameters, 4-bit Version
    case qwen3_1_7B_4bit
    /// Qwen 3, 4 Billion Parameters, 4-bit Version
    case qwen3_4B_4bit
    /// Qwen 3, 8 Billion Parameters, 4-bit Version
    case qwen3_8B_4bit
    /// Qwen 3.5, 0.8 Billion Parameters, 4-bit Version
    case qwen3_5_0_8B_4bit
    /// Qwen 3.5, 2 Billion Parameters, 4-bit Version
    case qwen3_5_2B_4bit
    /// Qwen 3.5, 4 Billion Parameters, 4-bit Version
    case qwen3_5_4B_4bit
    /// Gemma 3, 1 Billion Parameters, Instruction-Tuned, Quantization-Aware Trained, 4-bit Version
    case gemma_3_1b_it_4bit
    /// Gemma 3n, 2 Billion Effective Parameters, Instruction-Tuned, 4-bit Version
    case gemma_3n_e2b_it_4bit
    /// Gemma 3n, 4 Billion Effective Parameters, Instruction-Tuned, 4-bit Version
    case gemma_3n_e4b_it_4bit
    /// Gemma 4, 2 Billion Effective Parameters, Instruction-Tuned, 4-bit Version
    case gemma_4_e2b_it_4bit
    /// Gemma 4, 4 Billion Effective Parameters, Instruction-Tuned, 4-bit Version
    case gemma_4_e4b_it_4bit
    /// MedGemma 1.5, 4 Billion Parameters, Instruction-Tuned, 4-bit Version
    case medgemma_1_5_4b_it_4bit
    /// SmolLM 3, 3 Billion Parameters, 4-bit Version
    case smolLM3_3B_4bit
    /// LFM 2, 1.2 Billion Parameters, 4-bit Version
    case lfm2_1_2B_4bit
    /// LFM 2.5, 1.2 Billion Parameters, Instruction-Tuned, 4-bit Version
    case lfm2_5_1_2B_4bit
    /// LFM 3, 1.7 Billion Parameters, 4-bit Version
    case lfm3_1_7B_4bit
    /// Granite 3.3, 2 Billion Parameters, Instruction-Tuned, 4-bit Version
    case granite3_3_2B_4bit
    /// gpt-oss, 20 Billion Parameters, 4-bit Version
    case gptOss_20b_4bit
    /// Set the Huggingface ID of the model. e.g. "\<USER\>/\<MODEL\>"
    case custom(id: String)
    
    /// The Huggingface ID for the model
    public var hubID: String {
        switch self {
        case .llama3_1_8B_4bit:
            return "mlx-community/Meta-Llama-3.1-8B-Instruct-4bit"
        case .llama3_8B_4bit:
            return "mlx-community/Meta-Llama-3-8B-Instruct-4bit"
        case .llama3_2_1B_4bit:
            return "mlx-community/Llama-3.2-1B-Instruct-4bit"
        case .llama3_2_3B_4bit:
            return "mlx-community/Llama-3.2-3B-Instruct-4bit"
        case .llama3_1_aloe_8B_4bit:
            return "mlx-community/Llama3.1-Aloe-Beta-8B"
        case .llama3_med42_8B_4bit:
            return "mlx-community/Llama3-Med42-8B"
        case .mistralNeMo4bit:
            return "mlx-community/Mistral-Nemo-Instruct-2407-4bit"
        case .smolLM_135M_4bit:
            return "mlx-community/SmolLM-135M-Instruct-4bit"
        case .mistral7B4bit:
            return "mlx-community/Mistral-7B-Instruct-v0.3-4bit"
        case .ministral3_3B_4bit:
            return "mlx-community/Ministral-3-3B-Instruct-2512-4bit"
        case .codeLlama13b4bit:
            return "mlx-community/CodeLlama-13b-Instruct-hf-4bit-MLX"
        case .phi4bit:
            return "mlx-community/phi-2-hf-4bit-mlx"
        case .phi3_4bit:
            return "mlx-community/Phi-3-mini-4k-instruct-4bit-no-q-embed"
        case .phi3_5_4bit:
            return "mlx-community/Phi-3.5-mini-instruct-4bit"
        case .gemma2bQuantized:
            return "mlx-community/quantized-gemma-2b-it"
        case .gemma_2_9b_it_4bit:
            return "mlx-community/gemma-2-9b-it-4bit"
        case .gemma_2_2b_it_4bit:
            return "mlx-community/gemma-2-2b-it-4bit"
        case .qwen1_5_0_5b_4bit:
            return "mlx-community/Qwen1.5-0.5B-Chat-4bit"
        case .qwen2_7b_4bit:
            return "mlx-community/Qwen2-7B-4bit"
        case .openelm270m4bit:
            return "mlx-community/OpenELM-270M-Instruct"
        case .deepseek_r1_distill_qwen_1_5b_8bit:
            return "mlx-community/DeepSeek-R1-Distill-Qwen-1.5B-8bit"
        case .deepseek_r1_distill_qwen_7b_4bit:
            return "mlx-community/DeepSeek-R1-Distill-Qwen-7B-4bit"
        case .deepseek_r1_distill_llama_8b_4bit:
            return "mlx-community/DeepSeek-R1-Distill-Llama-8B-4bit-mlx"
        case .qwen3_0_6B_4bit:
            return "mlx-community/Qwen3-0.6B-4bit"
        case .qwen3_1_7B_4bit:
            return "mlx-community/Qwen3-1.7B-4bit"
        case .qwen3_4B_4bit:
            return "mlx-community/Qwen3-4B-4bit"
        case .qwen3_8B_4bit:
            return "mlx-community/Qwen3-8B-4bit"
        case .qwen3_5_0_8B_4bit:
            return "mlx-community/Qwen3.5-0.8B-4bit"
        case .qwen3_5_2B_4bit:
            return "mlx-community/Qwen3.5-2B-4bit"
        case .qwen3_5_4B_4bit:
            return "mlx-community/Qwen3.5-4B-MLX-4bit"
        case .gemma_3_1b_it_4bit:
            return "mlx-community/gemma-3-1b-it-qat-4bit"
        case .gemma_3n_e2b_it_4bit:
            return "mlx-community/gemma-3n-E2B-it-lm-4bit"
        case .gemma_3n_e4b_it_4bit:
            return "mlx-community/gemma-3n-E4B-it-lm-4bit"
        case .gemma_4_e2b_it_4bit:
            return "mlx-community/gemma-4-e2b-it-4bit"
        case .gemma_4_e4b_it_4bit:
            return "mlx-community/gemma-4-e4b-it-4bit"
        case .medgemma_1_5_4b_it_4bit:
            return "mlx-community/medgemma-1.5-4b-it-4bit"
        case .smolLM3_3B_4bit:
            return "mlx-community/SmolLM3-3B-4bit"
        case .lfm2_1_2B_4bit:
            return "mlx-community/LFM2-1.2B-4bit"
        case .lfm2_5_1_2B_4bit:
            return "LiquidAI/LFM2.5-1.2B-Instruct-MLX-4bit"
        case .lfm3_1_7B_4bit:
            return "LiquidAI/LFM3-1.7B-MLX-4bit"
        case .granite3_3_2B_4bit:
            return "mlx-community/granite-3.3-2b-instruct-4bit"
        case .gptOss_20b_4bit:
            return "mlx-community/gpt-oss-20b-MXFP4-Q8"
        case .custom(let id):
            return id
        }
    }
}
