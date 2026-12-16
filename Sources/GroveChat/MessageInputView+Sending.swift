//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


@available(iOS 26, macOS 26, visionOS 26, *)
extension MessageInputView {
    func send() {
        guard canSend else {
            return
        }
        speechRecognizer.stop()
        let draft = QueuedMessage(
            text: message.trimmingCharacters(in: .whitespacesAndNewlines),
            quotation: quotation,
            attachments: attachments
        )
        // Empties the field. `message = ""` is not enough on iOS: SwiftUI has a bug where a `TextField` that is being edited
        // can keep showing its old text although the bound text is empty, for example after a word confirmed by an input
        // method. Keys typed right after tapping Send can also bring the sent text back. `replaceText` therefore also
        // empties the text view behind the field, and whatever is typed from here on starts the next message.
        $message.replaceText(with: "", isFocused: textFieldIsFocused)
        quotation = nil
        attachments = []
        #if canImport(PhotosUI)
        photoSelection = []
        #endif
        if isGenerating || !queue.messages.isEmpty {
            queue.messages.append(draft)
        } else {
            queue.resume()
            chat.append(draft.entity)
        }
    }

    /// Lets the first queued message go, once the chat can take it.
    ///
    /// One at a time: the next waits for the answer this one gets. A composer that has been closed in the meantime
    /// keeps them, as it keeps anything else the participant has staged.
    func sendNextQueued() {
        guard isEnabled, !isGenerating, let next = queue.takeNext() else {
            return
        }
        chat.append(next.entity)
    }

    func resumeQueue() {
        queue.resume()
        sendNextQueued()
    }

    /// Takes a queued message back into the field, ahead of whatever is being written there.
    func edit(_ queuedMessage: QueuedMessage) {
        queue.messages.removeAll { $0.id == queuedMessage.id }
        let text = [queuedMessage.text, message].filter { !$0.isEmpty }.joined(separator: "\n")
        $message.replaceText(with: text, isFocused: textFieldIsFocused)
        quotation = queuedMessage.quotation ?? quotation
        attachments = queuedMessage.attachments + attachments
        textFieldIsFocused = true
    }
}
