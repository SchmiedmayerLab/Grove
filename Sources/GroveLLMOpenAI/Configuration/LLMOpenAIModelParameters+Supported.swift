//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension LLMOpenAIModelParameters {
    /// The same parameters, without the ones the given model refuses.
    ///
    /// Sending one to a model that does not take it fails the request outright, which would turn a parameter a
    /// caller set once into an app whose every answer errors. Dropping it costs the caller the control it asked
    /// for and nothing else, so a release keeps answering; a debug build traps instead, because the call site is
    /// where this is worth fixing.
    func accepted(by modelType: some LLMOpenAILikePlatformModelType) -> Self {
        var accepted = self
        if !modelType.supportsSamplingControls {
            assert(
                temperature == nil && topP == nil && presencePenalty == nil && frequencyPenalty == nil
                    && logitBias.additionalProperties.isEmpty,
                "\(modelType.rawValue) does not accept sampling controls; remove them from the schema's `modelParameters`."
            )
            accepted.temperature = nil
            accepted.topP = nil
            accepted.presencePenalty = nil
            accepted.frequencyPenalty = nil
            accepted.logitBias = .init()
        }
        if !modelType.supportsResponseFormat {
            assert(
                responseFormat == nil,
                "\(modelType.rawValue) does not accept a response format; remove it from the schema's `modelParameters`."
            )
            accepted.responseFormat = nil
            accepted.responsesTextFormat = nil
        }
        return accepted
    }
}
