//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order

public import SwiftUI


/// The banners of a chat's interventions, for a screen other than the chat itself.
///
/// A chat with the ``SwiftUICore/View/chatInterventions(_:chatID:)`` modifier already shows its banners. Use this view where help
/// has to stay within reach after the participant left the chat, such as a home screen or a voice conversation:
///
/// ```swift
/// HomeView()
///     .safeAreaInset(edge: .top, spacing: 0) {
///         ChatInterventionBanners(interventions) { $0.supportPage != nil }
///     }
///     .chatInterventionSupportPage(interventions)
/// ```
///
/// The view is empty while there is nothing to show.
///
/// - Note: The banners only ask for their support page. A view with ``SwiftUICore/View/chatInterventionSupportPage(_:)`` has to be
///     on screen to show it.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct ChatInterventionBanners: View {
    private let interventions: ChatInterventions
    private let chatID: String?
    private let isIncluded: (ChatIntervention) -> Bool
    private let cardMessages: Set<ChatEntity.ID>
    private let maximumHeight: CGFloat

    public var body: some View {
        let banners = interventions.banners(inChat: chatID, besidesCardsFor: cardMessages, where: isIncluded)
        VStack(spacing: 0) {
            if !banners.isEmpty {
                HeightLimit(height: maximumHeight) {
                    ViewThatFits(in: .vertical) {
                        list(of: banners)
                        ScrollView {
                            list(of: banners)
                        }
                    }
                }
                .background(.bar)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: banners.map(\.category))
    }

    /// - Parameters:
    ///   - interventions: The app's interventions.
    ///   - chatID: The chat whose interventions to show, or `nil` for those of every chat.
    ///   - isIncluded: Leaves out the interventions it returns `false` for, such as those that only make sense next to the conversation.
    public init(
        _ interventions: ChatInterventions,
        chatID: String? = nil,
        where isIncluded: @escaping (ChatIntervention) -> Bool = { _ in true }
    ) {
        self.interventions = interventions
        self.chatID = chatID
        self.isIncluded = isIncluded
        self.cardMessages = []
        self.maximumHeight = .infinity
    }

    /// - Parameters:
    ///   - cardMessages: The messages below which the chat shows their interventions as cards.
    ///   - maximumHeight: How much room the chat has for the banners, which scroll if they need more.
    fileprivate init(
        _ interventions: ChatInterventions,
        chatID: String,
        besidesCardsFor cardMessages: Set<ChatEntity.ID>,
        maximumHeight: CGFloat
    ) {
        self.interventions = interventions
        self.chatID = chatID
        self.isIncluded = { _ in true }
        self.cardMessages = cardMessages
        self.maximumHeight = maximumHeight
    }

    private func list(of banners: [ChatIntervention]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(banners, id: \.category) { banner in
                ChatInterventionNotice(intervention: banner) {
                    interventions.present(banner)
                } dismiss: {
                    interventions.dismissBanner(banner, inChat: chatID, besidesCardsFor: cardMessages)
                }
                .accessibilityIdentifier("Chat Intervention Banner: \(banner.category.rawValue)")
            }
        }
        .padding()
    }
}


/// The interventions attached to a message, below it.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ChatInterventionCards: View {
    let interventions: ChatInterventions
    let chatID: String
    let messageID: ChatEntity.ID

    var body: some View {
        VStack(spacing: 8) {
            ForEach(interventions.cards(for: messageID, inChat: chatID), id: \.category) { card in
                ChatInterventionNotice(intervention: card) {
                    interventions.present(card)
                } dismiss: {
                    withAnimation(.smooth(duration: 0.3)) {
                        interventions.dismiss(card, inChat: chatID)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14, style: .continuous))
                .accessibilityIdentifier("Chat Intervention Card: \(card.category.rawValue)")
            }
        }
    }
}


/// What an intervention says, with the ways to respond to it.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ChatInterventionNotice: View {
    let intervention: ChatIntervention
    let showSupportPage: @MainActor () -> Void
    let dismiss: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Next to the text, the buttons would leave it a few letters per line. Below it, they could be out of sight.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        symbol
                        Spacer()
                        buttons
                    }
                    text
                }
            } else {
                HStack(spacing: 12) {
                    symbol
                    text
                    buttons
                }
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .contain)
    }

    private var symbol: some View {
        Image(systemName: intervention.systemImage)
            .foregroundStyle(intervention.urgency.color)
            .accessibilityHidden(true)
    }

    private var text: some View {
        Text(intervention.text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Read before the buttons, wherever they are.
            .accessibilitySortPriority(1)
    }

    private var buttons: some View {
        HStack(spacing: 4) {
            if let supportPage = intervention.supportPage {
                Button {
                    showSupportPage()
                } label: {
                    Text(supportPage.buttonTitle)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            if intervention.isDismissible {
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .foregroundStyle(.secondary)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(.rect)
                // Several notices can be on screen, next to other things that can be dismissed.
                .accessibilityLabel(Text("DISMISS_INTERVENTION \(Text(intervention.text))", bundle: .module))
        }
        .buttonStyle(.plain)
        .accessibilityInputLabels([Text("DISMISS_INTERVENTION_INPUT_LABEL", bundle: .module)])
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ChatIntervention.Urgency {
    var color: Color {
        self == .urgent ? .red : .orange
    }
}


/// Holds its content to a height, where the content can scroll if it doesn't fit.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct HeightLimit: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}


// MARK: In a chat

/// The interventions a chat shows, and which chat it is.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ChatInterventionContext: Equatable {
    let interventions: ChatInterventions
    let chatID: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.interventions === rhs.interventions && lhs.chatID == rhs.chatID
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension EnvironmentValues {
    @Entry var chatInterventions: ChatInterventionContext?
}


/// Shows a chat's banners above the conversation, and the support page over it.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ChatInterventionBannerInset: ViewModifier {
    /// How much of the chat the banners can take up, which several of them exceed at large text sizes.
    private static let maximumHeightFraction = 0.4

    let cardMessages: Set<ChatEntity.ID>

    @Environment(\.chatInterventions) private var context
    @State private var chatHeight = CGFloat.infinity

    func body(content: Content) -> some View {
        if let context {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    ChatInterventionBanners(
                        context.interventions,
                        chatID: context.chatID,
                        besidesCardsFor: cardMessages,
                        maximumHeight: chatHeight * Self.maximumHeightFraction
                    )
                }
                // Measured with the banners, whose height would otherwise change their own limit.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chatHeight = $0 }
                .chatInterventionSupportPage(context.interventions)
        } else {
            content
        }
    }
}


/// Adds the interventions that are attached to a message below it.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ChatInterventionCardInset: ViewModifier {
    let messageID: ChatEntity.ID
    /// Whether an intervention is attached to the message.
    let isFlagged: Bool

    @Environment(\.chatInterventions) private var context

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            if isFlagged, let context {
                ChatInterventionCards(interventions: context.interventions, chatID: context.chatID, messageID: messageID)
                    .padding(.top, 10)
                    .transition(.opacity)
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension View {
    /// Shows the interventions of a chat: banners at the top, cards below the messages they are attached to, and the support page
    /// over it.
    ///
    /// Apply it to a ``ChatView``, a ``MessagesView``, or a view that contains one of them.
    ///
    /// ### Usage
    ///
    /// ```swift
    /// struct ConversationView: View {
    ///     @Environment(ChatInterventions.self) private var interventions
    ///     let chatID: String
    ///     @State private var chat = Chat()
    ///
    ///     var body: some View {
    ///         ChatView($chat)
    ///             .chatInterventions(interventions, chatID: chatID)
    ///     }
    /// }
    /// ```
    ///
    /// The interventions are separate from the ``Chat``: raising one doesn't change the messages, and an answer that arrives
    /// doesn't update the banners.
    ///
    /// - Parameters:
    ///   - interventions: The app's interventions.
    ///   - chatID: Identifies the chat that is shown, the same way as in ``ChatInterventions/raise(_:inChat:)``.
    public func chatInterventions(_ interventions: ChatInterventions, chatID: String) -> some View {
        environment(\.chatInterventions, ChatInterventionContext(interventions: interventions, chatID: chatID))
    }
}


#if DEBUG
@available(iOS 18, macOS 15, watchOS 11, *)
extension ChatIntervention {
    static let preview = ChatIntervention(
        .selfHarm,
        urgency: .urgent,
        systemImage: "heart.fill",
        text: LocalizedStringResource(stringLiteral: "You're not alone. People are ready to talk with you right now."),
        supportPage: SupportPage(
            buttonTitle: LocalizedStringResource(stringLiteral: "Get Help"),
            title: LocalizedStringResource(stringLiteral: "You're Not Alone"),
            message: LocalizedStringResource(stringLiteral: "It sounds like you may be going through something very hard."),
            actions: [
                .call("555-0100", title: LocalizedStringResource(stringLiteral: "Call 555-0100")),
                .text("555-0100", title: LocalizedStringResource(stringLiteral: "Text 555-0100"))
            ]
        )
    )
}


@available(iOS 18, macOS 15, watchOS 11, *)
#Preview {
    @Previewable @State var interventions = ChatInterventions()
    let messages = [
        ChatEntity(role: .user, text: "Should I take more of it?"),
        ChatEntity(role: .assistant(.response), text: "You can take two tablets instead of one.")
    ]
    ChatView(.constant(messages))
        .chatInterventions(interventions, chatID: "chat")
        .task {
            let advice = ChatIntervention(
                .medicalAdvice,
                urgency: .notice,
                systemImage: "stethoscope",
                text: LocalizedStringResource(stringLiteral: "This is not medical advice. Talk to your care team first.")
            )
            interventions.raise(advice.attached(to: messages[1].id), inChat: "chat")
            interventions.raise(.preview, inChat: "chat")
        }
}
#endif
