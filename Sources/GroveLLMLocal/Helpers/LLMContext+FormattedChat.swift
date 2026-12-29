//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveLLM


@available(iOS 18, macOS 15, watchOS 11, *)
extension LLMContext {
    // periphery:ignore - read only from physical-device builds (the scan indexes a simulator destination)
    /// Formats the current ``LLMContext`` for compatibility with Transformers-based chat models.
    ///
    /// The reasoning of earlier answers is left out, as chat templates only support the roles of the conversation.
    ///
    /// - Returns: An array of dictionaries where each dictionary represents a message in the format:
    ///   - `role`: The role of the message (e.g., "user", "assistant"), derived from the `rawValue` of the entry's `role`.
    ///   - `content`: The textual content of the message.
    package var formattedChat: [[String: String]] {
        self.filter { $0.role != .assistantThinking }.map { entry in
            [
                "role": entry.role.rawValue,
                "content": entry.content
            ]
        }
    }
}
