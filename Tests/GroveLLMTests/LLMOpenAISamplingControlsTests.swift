//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveLLMAnthropic
import GroveLLMGemini
@testable import GroveLLMOpenAI
import Testing


@Suite("Sampling Controls")
struct LLMOpenAISamplingControlsTests {
    @Test("OpenAI answers for its reasoning models")
    func openAIModels() {
        for model: OpenAIPlatformDefinition.ModelType in [.gpt6_3_astra, .gpt5_5, "gpt-5", "gpt-10-sol", "o3"] {
            #expect(!model.supportsSamplingControls, "\(model.rawValue)")
        }
        // The chat variant of the family does not reason, and keeps the controls.
        for model: OpenAIPlatformDefinition.ModelType in [.gpt4o, .gpt4_1, "gpt-5-chat-latest", "ft:gpt-4.1:lab"] {
            #expect(model.supportsSamplingControls, "\(model.rawValue)")
        }
    }

    @Test("Anthropic and Gemini only take them on their older models")
    func otherPlatforms() {
        #expect(AnthropicPlatformDefinition.ModelType.opus4_6.supportsSamplingControls)
        #expect(!AnthropicPlatformDefinition.ModelType.opus5_6.supportsSamplingControls)
        #expect(!AnthropicPlatformDefinition.ModelType(rawValue: "claude-opus-6").supportsSamplingControls)
        #expect(GeminiPlatformDefinition.ModelType.gemini3_1_flash_lite.supportsSamplingControls)
        #expect(!GeminiPlatformDefinition.ModelType.geminiHelium.supportsSamplingControls)
    }

    @Test("Anthropic takes no response format")
    func responseFormat() {
        #expect(!AnthropicPlatformDefinition.ModelType.default.supportsResponseFormat)
        #expect(GeminiPlatformDefinition.ModelType.default.supportsResponseFormat)
        #expect(OpenAIPlatformDefinition.ModelType.default.supportsResponseFormat)
    }

    @Test("Every default model is offered in the picker, and no model twice")
    func wellKnownModels() {
        func check<Model: LLMOpenAILikePlatformModelType>(_: Model.Type) {
            #expect(Model.wellKnownModels.contains(.default))
            #expect(Set(Model.wellKnownModels).count == Model.wellKnownModels.count)
        }
        check(OpenAIPlatformDefinition.ModelType.self)
        check(AnthropicPlatformDefinition.ModelType.self)
        check(GeminiPlatformDefinition.ModelType.self)
    }

    @Test("A model that takes them is left alone")
    func keepsAcceptedControls() {
        let parameters = LLMOpenAIModelParameters(temperature: 0, topP: 0.5, presencePenalty: 1)
        let accepted = parameters.accepted(by: OpenAIPlatformDefinition.ModelType.gpt4o)

        #expect(accepted.temperature == 0)
        #expect(accepted.topP == 0.5)
        #expect(accepted.presencePenalty == 1)
    }

    @Test("Parameters a model takes anyway survive a model that refuses sampling")
    func keepsUnrelatedParameters() {
        let parameters = LLMOpenAIModelParameters(reasoningEffort: .low, stopSequence: ["stop"], maxOutputLength: 512)
        let accepted = parameters.accepted(by: OpenAIPlatformDefinition.ModelType.gpt5_5)

        #expect(accepted.maxOutputLength == 512)
        #expect(accepted.stopSequence == ["stop"])
        #expect(accepted.reasoningEffort == .low)
        #expect(accepted.temperature == nil)
    }
}
