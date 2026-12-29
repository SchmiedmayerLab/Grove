//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
import GeneratedOpenAIClient
import GroveFoundation


/// Configures automatic transcription of user audio input into text.
///
/// Transcripts are automatically appended to the session's context when transcription is enabled.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct LLMRealtimeTranscriptionSettings: Sendable {
    public enum TranscriptionModel: String, Sendable {
        case gptTranscribe = "gpt-transcribe"
        /// This model does not take a prompt.
        case gptRealtimeWhisper = "gpt-realtime-whisper"
        /// OpenAI shuts this model down on February 26, 2027.
        case gpt4oTranscribe = "gpt-4o-transcribe"
        /// OpenAI shuts this model down on February 26, 2027.
        case gpt4oMiniTranscribe = "gpt-4o-mini-transcribe"
        /// OpenAI shuts this model down on February 26, 2027.
        case whisper1 = "whisper-1"
    }

    public static let `default`: LLMRealtimeTranscriptionSettings = .init(model: .gptTranscribe)

    /// The transcription model to use
    let model: TranscriptionModel
    /// The language to use for the transcription, ideally in ISO-639-1 format (e.g. "en", "fr"...) to improve accuracy and latency
    let language: Locale.LanguageCode?
    /// The prompt to use for the transcription, to guide the model (e.g. "Expect words related to technology")
    let prompt: String?

    /// The settings as the Realtime API takes them.
    var openAIRepresentation: Components.Schemas.AudioTranscription {
        // `gpt-transcribe` takes a list of languages, and rejects the single language of the other models.
        let takesLanguageList = model == .gptTranscribe
        return Components.Schemas.AudioTranscription(
            model: .init(value1: model.rawValue),
            language: takesLanguageList ? nil : language?.identifier,
            languages: takesLanguageList ? language.map { [$0.identifier] } : nil,
            prompt: model == .gptRealtimeWhisper ? nil : prompt
        )
    }


    public init(model: TranscriptionModel, language: Locale.LanguageCode? = nil, prompt: String? = nil) {
        self.model = model
        self.language = language
        self.prompt = prompt
    }
}
