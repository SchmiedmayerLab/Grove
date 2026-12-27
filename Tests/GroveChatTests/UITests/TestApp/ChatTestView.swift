//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2023 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveChat
import SwiftUI


struct ChatTestView: View {
    /// A user turn an app primes the model with, which the participant is not meant to read.
    private static let internalInput = ChatEntity(role: .user, text: "Follow the instructions to begin.")
    /// Whether this launch seeds ``internalInput`` and asks the chat to keep it out of the conversation.
    private static var hidesInternalInput: Bool {
        ProcessInfo.processInfo.arguments.contains("--hideInternalInput")
    }

    /// Whether this launch offers only the follow-up action, so a long press selects text instead of opening a menu.
    private static var offersFollowUpOnly: Bool {
        ProcessInfo.processInfo.arguments.contains("--followUpOnly")
    }

    /// Whether this launch asks for a drawing right away, so the placeholder and its reveal can be watched from outside.
    private static var drawsOnLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains("--drawOnLaunch")
    }

    /// Whether the long conversations are on offer: not in the documentation's pictures, and not under the UI tests,
    /// which expect the navigation bar as it is.
    private static var offersLongChats: Bool {
        !DocumentationConversation.isRequested && !ProcessInfo.processInfo.arguments.contains("--testMode")
    }

    /// Whether this launch taps Send as soon as an exclamation mark is typed.
    ///
    /// XCTest waits for the app before it taps, so a test can type what comes before and after a tap, but not tap in between.
    private static var sendsWhileTyping: Bool {
        ProcessInfo.processInfo.arguments.contains("--sendWhileTyping")
    }

    /// Whether this launch enters a word the way an input method does: composed first, then confirmed. No test can type like that.
    private static var composesOnFocus: Bool {
        ProcessInfo.processInfo.arguments.contains("--composeOnFocus")
    }

    @State private var chat: Chat = ChatTestView.initialChat
    @State private var muted = true
    @State private var isGenerating = false
    @State private var lastError: (any Error)?
    @State private var generationTask: Task<Void, Never>?
    @State private var hasSentWhileTyping = false
    @State private var showsLongChats = LongChatsView.requestedAtLaunch != nil


    var body: some View {
        ChatView(
            $chat,
            exportFormat: .pdf,
            messagePendingAnimation: .automatic
        )
            .chatMessageActions(Self.offersFollowUpOnly ? [.followUp] : .all)
            .chatHiddenMessages(Self.hidesInternalInput ? [Self.internalInput.id] : [])
            .chatEmptyState(
                "Ask Me Anything",
                description: "Try “think”, “weather”, “draw”, “fib”, or “fail”."
            )
            .chatGenerating(isGenerating, queuePaused: lastError != nil) {
                generationTask?.cancel()
            }
            .chatError(lastError) {
                lastError = nil
                if let message = chat.last(where: { $0.role == .user }) {
                    respond(to: message)
                }
            }
            .speak(chat, muted: muted)
            // The documentation shows the chat as a study uses it, and none of them speak their answers.
            .speechToolbarButton(muted: $muted, hidden: DocumentationConversation.isRequested)
            .navigationTitle(DocumentationConversation.isRequested ? DocumentationConversation.title : "GroveChat")
            .toolbar {
                // A study's chat has no second conversation to start, so the documentation leaves the bar to the title.
                if !DocumentationConversation.isRequested {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("New Chat", systemImage: "square.and.pencil") {
                            generationTask?.cancel()
                            lastError = nil
                            chat = []
                        }
                    }
                }
                if Self.offersLongChats {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Long Chats", systemImage: "text.bubble") {
                            generationTask?.cancel()
                            showsLongChats = true
                        }
                    }
                }
            }
            .navigationDestination(isPresented: $showsLongChats) {
                LongChatsView()
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidChangeNotification)) { notification in
                if Self.sendsWhileTyping, let textView = notification.object as? UITextView {
                    sendIfMarked(textView)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { notification in
                if Self.composesOnFocus, let textView = notification.object as? UITextView {
                    textView.composeAndConfirm()
                }
            }
            .task {
                if Self.drawsOnLaunch {
                    chat.append(ChatEntity(role: .user, text: "draw"))
                } else if DocumentationConversation.isRequested, let last = chat.last {
                    respond(to: last)
                }
            }
            .onChange(of: chat) { _, newValue in
                guard let message = newValue.last, message.role == .user else {
                    return
                }
                respond(to: message)
            }
    }

    private func sendIfMarked(_ textView: UITextView) {
        guard !hasSentWhileTyping, textView.text.last == "!" else {
            return
        }
        hasSentWhileTyping = true
        // A busy app: the rest of the typing has to wait, and arrives before SwiftUI has updated the field.
        Thread.sleep(forTimeInterval: 0.5)
        textView.window?.accessibilityElement(labeled: "Send Message")?.accessibilityActivate()
    }

    /// Answers a message, reporting the generation state and any failure the way a real chat would.
    private func respond(to message: ChatEntity) {
        lastError = nil
        isGenerating = true
        generationTask = Task {
            defer { isGenerating = false }
            do {
                try await generateAssistantMessage(for: message)
            } catch is CancellationError {
                // The user stopped it; what arrived stands.
            } catch {
                lastError = error
            }
        }
    }

    private func generateAssistantMessage(for userMessage: ChatEntity) async throws { // swiftlint:disable:this function_body_length
        let prompt = userMessage.content.text ?? ""
        // "slowly" leaves time to write the next message while this one is still being answered.
        try await Task.sleep(for: .seconds(prompt.localizedCaseInsensitiveContains("slowly") ? 25 : 3))
        if DocumentationConversation.isRequested {
            try await respondForDocumentation(to: prompt)
        } else if prompt.localizedCaseInsensitiveContains("call") {
            chat.append(.init(role: .assistant(.toolCall), text: "call_test_func({ test: true })"))
            try await Task.sleep(for: .seconds(1))
            chat.append(.init(role: .assistant(.toolResponse), text: "{ some: response }"))
            try await Task.sleep(for: .seconds(1))
            chat.append(.init(role: .assistant(.response), text: "**Assistant** Message Response!"))
        } else if prompt.localizedCaseInsensitiveContains("think") {
            let start = Date.now
            let thinkingId = UUID()
            chat.append(.init(
                role: .assistant(.thinking(startDate: start, endDate: nil)),
                text: "",
                complete: false,
                id: thinkingId
            ))
            try await Task.sleep(for: .seconds(2))
            if let index = chat.firstIndex(where: { $0.id == thinkingId }) {
                chat[index].role = .assistant(.thinking(startDate: start, endDate: .now))
                chat[index].content = .text("I considered the question, and then I answered it.")
                chat[index].complete = true
            }
            chat.append(.init(role: .assistant(.response), text: "**Assistant** Message Response!"))
        } else if prompt.localizedCaseInsensitiveContains("weather") {
            chat.append(.init(role: .assistant(.response), text: """
                Here's the current weather snapshot:

                | City | Temp | Condition |
                |------|------|-----------|
                | 🇩🇪 Munich | 41°F / 5°C | ❄️ Snow |
                | 🇦🇹 Vienna | 42°F / 5°C | ☁️ Cloudy |
                | 🇺🇸 San Francisco | 44°F / 7°C | ☁️ Cloudy |
                | 🇬🇧 London | 55°F / 13°C | ☁️ Cloudy |
                | 🇺🇸 New York City | 35°F / 2°C | ☀️ Sunny |
                | 🇳🇴 Svalbard | 0°F / -18°C | 🌤️ Partly Sunny |
                | 🇿🇦 Cape Town | 70°F / 21°C | 🌤️ Partly Sunny |
                | 🇯🇵 Tokyo | — | ⚠️ Data unavailable |
                | 🇨🇦 Toronto | 33°F / 1°C | ☁️ Cloudy |
                | 🇫🇷 Paris | 56°F / 13°C | ☁️ Cloudy |

                Tokyo's weather data returned an error — you may want to check a weather service directly for that one.
                """))
        } else if prompt.localizedCaseInsensitiveContains("sources") {
            chat.append(.init(
                role: .assistant(.response),
                content: .text("Reykjavík is the capital of Iceland."),
                citations: [
                    .init(title: "Reykjavík — Wikipedia", source: .web(URL(string: "https://en.wikipedia.org/wiki/Reykjav%C3%ADk")!)),
                    .init(title: "Iceland | University IT", source: .web(URL(string: "https://uit.stanford.edu/iceland")!)),
                    .init(title: "atlas.pdf", source: .file(name: "atlas.pdf"))
                ]
            ))
        } else if prompt.localizedCaseInsensitiveContains("attach") {
            chat.append(.init(
                role: .user,
                content: .init([.init(.file(Self.fixtureFile()), label: "A short test document")])
            ))
            try await Task.sleep(for: .seconds(1))
            chat.append(.init(role: .assistant(.response), text: "**Assistant** Message Response!"))
        } else if prompt.localizedCaseInsensitiveContains("draw") {
            // The picture is announced first and drawn a moment later, the way a generated one arrives.
            let placeholder = ChatEntity(role: .assistant(.response), content: .images([.generating], text: ""))
            chat.append(placeholder)
            try await Task.sleep(for: .seconds(4))
            chat[chat.count - 1] = ChatEntity(
                role: .assistant(.response),
                content: .images([.image(Self.generatedImage())], text: "Here's what I came up with."),
                id: placeholder.id
            )
        } else if prompt.localizedCaseInsensitiveContains("fail") {
            throw ChatTestError.generationFailed
        } else if prompt.localizedCaseInsensitiveContains("fib") {
            chat.append(.init(role: .assistant(.response), text: """
                ```rust
                fn fib(n: u64) -> u64 {
                    match n {
                        0 | 1 => n,
                        _ => fib(n - 1) + fib(n - 2)
                    }
                }
                ```
                """))
        } else {
            chat.append(.init(role: .assistant(.response), text: "**Assistant** Message Response!"))
        }
    }

    /// The documentation conversation's answers: a question about the oats is answered with sources, a question
    /// about the data through a tool, and anything else with a drawing.
    private func respondForDocumentation(to prompt: String) async throws {
        if prompt.localizedCaseInsensitiveContains("oats") {
            chat.append(DocumentationConversation.citedAnswer)
        } else if prompt.localizedCaseInsensitiveContains("last time") {
            chat.append(DocumentationConversation.toolCall)
            try await Task.sleep(for: .seconds(1))
            chat.append(DocumentationConversation.toolResponse)
            try await Task.sleep(for: .seconds(1))
            chat.append(DocumentationConversation.toolAnswer)
        } else {
            let placeholder = ChatEntity(role: .assistant(.response), content: .images([.generating], text: ""))
            chat.append(placeholder)
            // The documentation's pictures of the queue need the drawing to outlast two queued messages and two captures.
            try await Task.sleep(for: .seconds(prompt.localizedCaseInsensitiveContains("also") ? 60 : 4))
            chat[chat.count - 1] = ChatEntity(role: .assistant(.response), content: DocumentationConversation.drawing, id: placeholder.id)
        }
    }

    /// A real file on disk, so the chip and the Quick Look preview have something to work with.
    ///
    /// Written into the app's own container rather than shipped as a resource, which is also what the file picker
    /// produces: an app-owned copy the conversation can outlive the picker with.
    private static func fixtureFile() -> ChatEntity.Content.File {
        let url = URL.applicationSupportDirectory.appending(path: "fixture.txt")
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try? FileManager.default.createDirectory(
                at: .applicationSupportDirectory,
                withIntermediateDirectories: true
            )
            try? Data("A short test document, so the preview has something to show.".utf8).write(to: url)
        }
        return ChatEntity.Content.File(name: "fixture.txt", url: url, contentTypeIdentifier: "public.plain-text")
    }

    /// Stands in for an image the assistant produced, without shipping an asset with the test app.
    /// What the conversation starts with: the fixture the rendering tests read, plus — when a test asks
    /// for it — a user turn the app primed the model with rather than one the participant wrote.
    private static var initialChat: Chat {
        guard !ProcessInfo.processInfo.arguments.contains("--emptyChat") else {
            return []
        }
        if DocumentationConversation.isRequested {
            return DocumentationConversation.chat
        }
        var chat: Chat = [ChatEntity(role: .hidden(type: .unknown), text: "Hidden Message!")]
        if hidesInternalInput {
            chat.append(internalInput)
        }
        chat.append(ChatEntity(role: .user, content: .images([.image(generatedImage())], text: "What do you make of this?")))
        chat.append(ChatEntity(role: .assistant(.response), text: "**Assistant** Message!"))
        return chat
    }

    private static func generatedImage() -> PlatformImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 640)).image { context in
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [UIColor.systemIndigo.cgColor, UIColor.systemTeal.cgColor] as CFArray,
                locations: [0, 1]
            )
            if let gradient {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: 1024, y: 640),
                    options: []
                )
            }
        }
    }
}


#if DEBUG
#Preview {
    NavigationStack {
        ChatTestView()
    }
}
#endif


/// Stands in for whatever a real chat's inference layer would throw.
private enum ChatTestError: LocalizedError {
    case generationFailed

    var errorDescription: String? {
        switch self {
        case .generationFailed: "The assistant could not be reached. Check your connection and try again."
        }
    }
}


extension UITextView {
    fileprivate func composeAndConfirm() {
        Task {
            try await Task.sleep(for: .milliseconds(500))
            setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
            try await Task.sleep(for: .milliseconds(500))
            unmarkText()
        }
    }
}


extension NSObject {
    /// Looks for an element of the app itself.
    fileprivate func accessibilityElement(labeled label: String) -> NSObject? {
        if accessibilityLabel == label {
            return self
        }
        let children = (accessibilityElements as? [NSObject] ?? []) + ((self as? UIView)?.subviews ?? [])
        return children.lazy.compactMap { $0.accessibilityElement(labeled: label) }.first
    }
}
