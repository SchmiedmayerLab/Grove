//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveLLMOpenAIRealtime
import Testing


@Suite("Realtime Transcription Settings")
struct LLMRealtimeTranscriptionSettingsTests {
    @Test("gpt-transcribe takes its language as a list")
    func languageList() {
        let settings = LLMRealtimeTranscriptionSettings(model: .gptTranscribe, language: "en", prompt: "Medical terms")
        #expect(settings.openAIRepresentation.language == nil)
        #expect(settings.openAIRepresentation.languages == ["en"])
        #expect(settings.openAIRepresentation.prompt == "Medical terms")
        #expect(LLMRealtimeTranscriptionSettings.default.openAIRepresentation.languages == nil)
    }

    @Test("The other models take a single language")
    func singleLanguage() {
        let settings = LLMRealtimeTranscriptionSettings(model: .gpt4oTranscribe, language: "en", prompt: "Medical terms")
        #expect(settings.openAIRepresentation.language == "en")
        #expect(settings.openAIRepresentation.languages == nil)
        #expect(settings.openAIRepresentation.prompt == "Medical terms")
    }

    @Test("gpt-realtime-whisper is sent no prompt")
    func noPrompt() {
        let settings = LLMRealtimeTranscriptionSettings(model: .gptRealtimeWhisper, language: "en", prompt: "Medical terms")
        #expect(settings.openAIRepresentation.language == "en")
        #expect(settings.openAIRepresentation.prompt == nil)
    }
}
