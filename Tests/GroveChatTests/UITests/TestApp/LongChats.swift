//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveChat
import OSLog
import SwiftUI


/// A long conversation the test app ships, to watch what opening, scrolling and streaming into a chat cost.
///
/// Each one is a JSON file in `Resources/LongChats`: `{ title, description, messages: [{ role, content, createdAt }] }`.
struct LongChat: Identifiable, Hashable, Sendable {
    private struct File: Decodable {
        struct Message: Decodable {
            let role: String
            let content: String
            let createdAt: String
        }

        let title: String
        let description: String
        let messages: [Message]
    }

    /// The conversations, in the order the list shows them.
    static let all: [LongChat] = ["fibonacci-chat", "markdown-control-chat"].compactMap(LongChat.init(resource:))

    /// The resource's name, which also names the conversation on the command line.
    let id: String
    let title: String
    let summary: String
    let chat: Chat

    /// The conversation's last answer, which is what the chat streams again on request.
    var lastAnswer: String {
        chat.last { $0.role == .assistant(.response) }?.content.text ?? ""
    }

    /// What the conversation holds, for the list.
    var statistics: String {
        let characters = chat.reduce(0) { $0 + ($1.content.text?.count ?? 0) }
        let codeBlocks = chat.reduce(0) { $0 + ($1.content.text?.components(separatedBy: "```").count ?? 1) / 2 }
        return "\(chat.count) messages · \(characters.formatted()) characters · \(codeBlocks) code blocks"
    }

    private init?(resource: String) {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            return nil
        }
        id = resource
        title = file.title
        summary = file.description
        chat = file.messages.map { message in
            ChatEntity(
                role: message.role == "user" ? .user : .assistant(.response),
                text: message.content,
                date: (try? Date(message.createdAt, strategy: .iso8601)) ?? .now
            )
        }
    }
}


/// The launch argument that follows `flag`, if the app was launched with both.
private func launchArgument(after flag: String) -> String? {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
        return nil
    }
    return arguments[index + 1]
}


/// Lists the long conversations, each of which opens as a chat of its own and is released again on the way back.
struct LongChatsView: View {
    /// The conversation `--openLongChat <name>` asks to open at launch, if any.
    static var requestedAtLaunch: LongChat? {
        LongChat.all.first { $0.id == launchArgument(after: "--openLongChat") }
    }

    @State private var openedChat: LongChat? = LongChatsView.requestedAtLaunch

    var body: some View {
        List(LongChat.all) { longChat in
            Button {
                openedChat = longChat
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(longChat.title)
                        .font(.headline)
                    Text(longChat.statistics)
                        .font(.subheadline)
                        .monospacedDigit()
                    Text(longChat.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)
        }
        .navigationTitle("Long Chats")
        .navigationDestination(item: $openedChat) { longChat in
            LongChatView(longChat)
        }
    }
}


/// One long conversation, plus a stand-in for a model that streams a long answer into it.
///
/// `--streamOnOpen <name>` streams that conversation's last answer a second after the chat opens, and
/// `--streamPace <tokens per second>` sets the pace, so a run can be repeated without touching the screen.
struct LongChatView: View {
    private static var answerToStreamOnOpen: LongChat? {
        LongChat.all.first { $0.id == launchArgument(after: "--streamOnOpen") }
    }

    private static var paceAtLaunch: StreamingChatModel.Pace {
        launchArgument(after: "--streamPace").flatMap(Int.init).flatMap(StreamingChatModel.Pace.init(rawValue:)) ?? .model
    }

    private let longChat: LongChat
    @State private var model: StreamingChatModel
    @State private var tokensPerSecond = LongChatView.paceAtLaunch

    var body: some View {
        ChatView($model.chat, messagePendingAnimation: .automatic)
            .chatGenerating(model.isStreaming) {
                model.stopStreaming()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(longChat.title)
                            .font(.headline)
                        if let status = model.status {
                            Text(status)
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    streamMenu
                }
            }
            .onChange(of: model.chat.count) {
                // A message the reader sends is answered with the conversation's own last answer.
                if !model.isStreaming, model.chat.last?.role == .user {
                    model.stream(longChat.lastAnswer, pace: tokensPerSecond)
                }
            }
            .task {
                guard let source = Self.answerToStreamOnOpen, (try? await Task.sleep(for: .seconds(1))) != nil else {
                    return
                }
                streamAgain(source)
            }
            .onDisappear {
                model.stopStreaming()
            }
    }

    private var streamMenu: some View {
        Menu("Stream", systemImage: "waveform") {
            Picker("Pace", selection: $tokensPerSecond) {
                ForEach(StreamingChatModel.Pace.allCases) { pace in
                    Text(pace.title).tag(pace)
                }
            }
            Section("Stream an Answer") {
                ForEach(LongChat.all) { source in
                    Button("\(source.title) Answer (\(source.lastAnswer.count.formatted()) characters)") {
                        streamAgain(source)
                    }
                }
            }
        }
        .disabled(model.isStreaming)
    }

    init(_ longChat: LongChat) {
        self.longChat = longChat
        self._model = State(initialValue: StreamingChatModel(chat: longChat.chat))
    }

    /// Asks for an answer again and streams it, the way a reader's follow-up would be answered.
    private func streamAgain(_ source: LongChat) {
        model.chat.append(ChatEntity(role: .user, text: "Please print that once more."))
        model.stream(source.lastAnswer, pace: tokensPerSecond)
    }
}


/// Streams an answer into a chat one token at a time, the way an LLM session writes one into its context.
///
/// Every token is its own change to ``chat``, made on the main actor while the producer waits for it — the pattern
/// a streaming session follows. Tokens are due at a fixed pace from the start; when the main actor falls behind,
/// the answer arrives late rather than in bigger pieces, so how long it takes shows how busy the chat kept it.
@MainActor
@Observable
final class StreamingChatModel {
    /// How fast the stand-in model produces tokens.
    enum Pace: Int, CaseIterable, Identifiable {
        /// A model that answers at about reading speed.
        case slow = 40
        /// A fast hosted model.
        case model = 120

        var id: Int { rawValue }
        var title: String { "\(rawValue) tokens/s" }
    }

    private static let logger = Logger(subsystem: "org.grovealliance.grovechat.testapp", category: "LongChats")

    var chat: Chat
    private(set) var isStreaming = false
    /// How the current or last stream is going, for the navigation bar.
    private(set) var status: String?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    /// The message the current stream writes. A stream that has been replaced still finishes, but no longer reports.
    @ObservationIgnored private var streamedMessageID: UUID?

    init(chat: Chat) {
        self.chat = chat
    }

    /// Splits text into pieces about the size of a model's tokens: a word with the space before it, at most four
    /// characters long, and each line break on its own.
    nonisolated static func tokens(of text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var letters = 0
        for character in text {
            if character.isNewline {
                if !current.isEmpty {
                    tokens.append(current)
                }
                tokens.append(String(character))
                current = ""
                letters = 0
            } else if character.isWhitespace {
                if letters > 0 {
                    tokens.append(current)
                    current = ""
                    letters = 0
                }
                current.append(character)
            } else {
                if letters == 4 {
                    tokens.append(current)
                    current = ""
                    letters = 0
                }
                current.append(character)
                letters += 1
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    func stream(_ answer: String, pace: Pace) {
        stopStreaming()
        let tokens = Self.tokens(of: answer)
        let messageID = UUID()
        let partID = UUID()
        streamedMessageID = messageID
        isStreaming = true
        status = "Streaming \(tokens.count.formatted()) tokens at \(pace.title)"
        streamTask = Task.detached(priority: .userInitiated) { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            let interval = Duration.seconds(1) / pace.rawValue
            var text = ""
            for (index, token) in tokens.enumerated() {
                try? await clock.sleep(until: start + interval * index)
                guard !Task.isCancelled, let self else {
                    break
                }
                text += token
                let progress = index.isMultiple(of: pace.rawValue)
                    ? "\(text.count.formatted()) / \(answer.count.formatted()) characters · \((clock.now - start).seconds) s"
                    : nil
                await self.show(text, messageID: messageID, partID: partID, progress: progress)
            }
            let elapsed = clock.now - start
            await self?.finish(
                messageID: messageID,
                summary: "\(text.count.formatted()) characters in \(elapsed.seconds) s (paced for \((interval * tokens.count).seconds) s)"
            )
        }
    }

    func stopStreaming() {
        streamTask?.cancel()
        streamTask = nil
    }

    private func show(_ text: String, messageID: UUID, partID: UUID, progress: String?) {
        // The part keeps one identity while it grows, as a session's projected content does.
        let content = ChatEntity.Content([.init(.text(text), id: partID)])
        if let index = chat.indices.last, chat[index].id == messageID {
            chat[index].content = content
        } else {
            chat.append(ChatEntity(role: .assistant(.response), content: content, complete: false, id: messageID))
        }
        if let progress {
            status = progress
        }
    }

    private func finish(messageID: UUID, summary: String) {
        if let index = chat.lastIndex(where: { $0.id == messageID }) {
            chat[index].complete = true
        }
        guard messageID == streamedMessageID else {
            return
        }
        isStreaming = false
        status = summary
        Self.logger.notice("Streamed \(summary, privacy: .public)")
    }
}


extension Duration {
    /// The duration in seconds, to one decimal.
    fileprivate var seconds: String {
        (Double(components.seconds) + Double(components.attoseconds) / 1e18).formatted(.number.precision(.fractionLength(1)))
    }
}
