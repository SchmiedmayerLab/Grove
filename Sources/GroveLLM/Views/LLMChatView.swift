//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2022 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(SwiftUI)
public import GroveChat
import GroveViews
public import SwiftUI

/// Chat view that enables users to interact with an LLM based on an ``LLMSession``.
///
/// The ``LLMChatView`` takes an ``LLMSession`` instance and an optional `ChatView/ChatExportFormat` as parameters within the ``LLMChatView/init(session:exportFormat:messagesVisibility:attachments:)``. The ``LLMSession`` is the executable version of the LLM containing context and state as defined by the ``LLMSchema``.
///
/// The input can be either typed out via the iOS keyboard or provided as voice input and transcribed into written text.
///
/// - Tip: The ``LLMChatView`` builds on top of the [GroveChat package](../../GroveChat/GroveChat.docc/GroveChat.md).
/// For more details, please refer to the DocC documentation of the [`ChatView`](../../GroveChat/GroveChat.docc/GroveChat.md).
///
/// - Tip: To add text-to-speech capabilities to the ``LLMChatView``, use the [GroveChat package](../../GroveChat/GroveChat.docc/GroveChat.md) and more specifically the `View/speak(_:muted:)` and `View/speechToolbarButton(enabled:muted:)` view modifiers.
/// For more details, please refer to the DocC documentation of the [`ChatView`](../../GroveChat/GroveChat.docc/GroveChat.md).
///
/// ### Usage
///
/// The next code examples demonstrate how to use the ``LLMChatView`` with ``LLMSession``s.
///
/// The ``LLMChatView`` must be passed a ``LLMSession``, meaning a ready-to-use LLM, resulting in the need for the developer to manually allocate the ``LLMSession`` via the ``LLMRunner`` and ``LLMSchema`` (which includes state management).
/// The ``LLMChatView`` may also be passed a `ChatView/ChatExportFormat` to enable the chat export functionality and define the format of the to-be-exported `GroveChat/Chat`; possible export formats are `.pdf`, `.text`, and `.json`.
///
/// In order to simplify the usage of an ``LLMSession``, GroveLLM provides the ``LLMSessionProvider`` property wrapper that conveniently instantiates an ``LLMSchema`` to an ``LLMSession``.
/// The `@LLMSessionProvider` wrapper abstracts away the necessity to use the ``LLMRunner`` from the SwiftUI `Environment` within a `.task()` view modifier to instantiate the ``LLMSession``.
/// In addition, state handling becomes easier, as one doesn't have to deal with the optionality of the ``LLMSession`` anymore.
///
/// In addition, one is able to use the  text-to-speech capabilities of [GroveChat package](../../GroveChat/GroveChat.docc/GroveChat.md) via the `View/speak(_:muted:)` and `View/speechToolbarButton(enabled:muted:)` view modifiers.
///
/// ```swift
/// struct LLMChatTestView: View {
///     // Use the convenience property wrapper to instantiate the `LLMMockSession`
///     @LLMSessionProvider(schema: LLMMockSchema()) var llm: LLMMockSession
///     @State var muted = true
///
///     var body: some View {
///         LLMChatView(session: $llm, exportFormat: .pdf)
///             .speak(llm.context, muted: muted)
///             .speechToolbarButton(muted: $muted)
///     }
/// }
/// ```
@available(iOS 18, macOS 15, watchOS 11, *)
public struct LLMChatView<Session: LLMSession>: View {
    /// The LLM in execution, as defined by the ``LLMSchema``.
    @Binding private var llm: Session
    /// Tracks the latest message id.
    @State private var messageTaskIdentifier: Int?
    /// Indicates if the input field is disabled.
    @MainActor private var inputDisabled: Bool {
        // Sessions initialize lazily on the first message. During generation, the composer owns Stop and the queue.
        llm.state == .loading
    }
    /// Defines the export format of the to-be-exported `GroveChat/Chat`
    private let exportFormat: ChatView.ChatExportFormat?
    /// Which kinds of messages — tool calls, thinking phases, hidden messages — are surfaced to the user.
    private let messagesVisibility: MessagesView.MessagesVisibility
    /// What the user may attach to a message.
    private let attachments: ChatAttachmentKinds

    /// Whether the session is working on an answer, which is what puts the stop button in the composer.
    ///
    /// A paused generation and running a tool count: the turn is still in flight and stopping it is still what the user means.
    @MainActor private var isGenerating: Bool {
        [.generating, .paused, .callingTools].contains(llm.state)
    }

    /// The failure to show under the conversation, if the last turn ended in one.
    @MainActor private var currentError: (any LLMError)? {
        guard case .error(let error) = llm.state else {
            return nil
        }
        return error
    }


    public var body: some View {
        ChatView(
            self.$llm.context.chat,
            disableInput: self.inputDisabled,
            exportFormat: self.exportFormat,
            messagePendingAnimation: .automatic,
            messagesVisibility: self.messagesVisibility
        )
            .chatGenerating(self.isGenerating, queuePaused: self.currentError != nil) {
                self.llm.cancel()
            }
            // Only claimed while the session is actually failing, so an app that reports its own failures through
            // `chatError` keeps that state the rest of the time instead of having it silently overwritten.
            .chatError(
                self.currentError,
                retry: self.currentError?.isRetriable == true ? { @MainActor @Sendable in self.retry() } : nil,
                whileFailing: self.currentError != nil
            )
            .chatAttachments(self.attachments)
            .onChange(of: self.llm.context) { oldValue, newValue in
                // Once the user enters a message in the chat, increase `messageTaskIdentifier` that triggers LLM inference
                //
                // Checking `lastChat.complete == true` to differentiate user initiated messages (complete == true, default)
                // with user transcripts (when first appended: complete == false).
                if oldValue.count != newValue.count,
                   let lastChat = newValue.last, lastChat.role == .user, lastChat.complete == true {
                    self.messageTaskIdentifier = (self.messageTaskIdentifier ?? 0) + 1
                }
            }
            // Triggered on every new user message in the chat via `messageTaskIdentifier`
            // Automatically cancels the LLM inference once view disappears
            .task(id: self.messageTaskIdentifier) {
                // do not run on init of view
                guard self.messageTaskIdentifier != nil else {
                    return
                }

                do {
                    // Trigger an output generation based on the `LLMSession/context`.
                    let stream = try await self.llm.generate()

                    // If injectIntoContext is true, the session manages context automatically.
                    // We still need to consume the stream to allow the generation to complete.
                    if let schemaProvider = llm as? any SchemaProvidingLLMSession,
                       schemaProvider.schema.injectIntoContext {
                        for try await _ in stream { }
                        return
                    }

                    for try await token in stream {
                        self.llm.context.append(assistantOutputDelta: token, isComplete: false)
                    }

                    self.llm.context.markAssistantOutputCompleted()
                } catch is CancellationError {
                    // noop
                } catch let error as any LLMError {
                    self.llm.state = .error(error: error)
                } catch {
                    self.llm.state = .error(error: LLMDefaultError.unknown(error))
                }
            }
    }


    /// Creates a ``LLMChatView`` with a `Binding` of a ``LLMSession`` that provides developers with a basic chat view to interact with a Grove LLM.
    ///
    /// - Parameters:
    ///   - session: A `Binding` of a  ``LLMSession`` that contains the ready-to-use LLM to generate outputs based on user input.
    ///   - exportFormat: An optional `ChatView/ChatExportFormat` to enable the chat export functionality and define the format of the to-be-exported `GroveChat/Chat`.
    ///   - messagesVisibility: Which kinds of messages — tool calls, thinking phases, hidden messages — are surfaced to the user.
    ///   - attachments: What the user may attach to a message. Pass `[]` to take the attach button away.
    public init(
        session: Binding<Session>,
        exportFormat: ChatView.ChatExportFormat? = nil,
        messagesVisibility: MessagesView.MessagesVisibility = .default,
        attachments: ChatAttachmentKinds = .photoLibrary
    ) {
        self._llm = session
        self.exportFormat = exportFormat
        self.messagesVisibility = messagesVisibility
        self.attachments = attachments
    }


    /// Runs the last user message again after a failure.
    ///
    /// The message is still the last thing in the context, so clearing the error and bumping the task identifier is
    /// enough to ask for another answer to it.
    @MainActor
    private func retry() {
        guard case .error = llm.state else {
            return
        }
        llm.state = .ready
        messageTaskIdentifier = (messageTaskIdentifier ?? 0) + 1
    }
}


#if DEBUG
@available(iOS 18, macOS 15, watchOS 11, *)
#Preview {
    @Previewable @State var llm = LLMMockSession(.init(), schema: .init())


    return NavigationStack {
        LLMChatView(session: $llm)
            .speak(llm.context.chat, muted: true)
            .speechToolbarButton(muted: .constant(true))
            .previewWith {
                LLMRunner {
                    LLMMockPlatform()
                }
            }
    }
}
#endif
#endif
