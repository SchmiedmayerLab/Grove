//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order

public import SwiftUI


/// The banners of one chat or of all of them.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ChatInterventionBanners: View {
    let interventions: ChatInterventions
    let chatID: String?
    let cardMessages: Set<ChatEntity.ID>
    let isIncluded: (ChatIntervention) -> Bool
    /// How much room there is for the banners, which scroll if they need more.
    let maximumHeight: CGFloat

    @Environment(\.chatColumns) private var columns

    var body: some View {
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
                .modifier(FloatingBackground())
                .padding(.horizontal)
                .padding(.vertical, 8)
                // As wide as the conversation, or its leading column, where what the participant doesn't write goes.
                .frame(maxWidth: columns?.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .conversationWidth()
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: banners.map(\.category))
    }

    private func list(of banners: [ChatIntervention]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(banners, id: \.category) { banner in
                ChatInterventionNotice(intervention: banner) {
                    interventions.present(banner)
                } dismiss: {
                    interventions.dismissBanner(banner, inChat: chatID, besidesCardsFor: cardMessages, where: isIncluded)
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
    /// As wide as the widest symbols, so that the texts of several notices line up.
    @ScaledMetric(relativeTo: .subheadline) private var symbolWidth = 22.0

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
            .frame(minWidth: symbolWidth)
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


/// Sets banners apart from what scrolls behind them, the way the composer does at the other end of a chat.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct FloatingBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if #available(iOS 26, macOS 26, watchOS 26, *) {
            content
                .clipShape(shape)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .clipShape(shape)
                .background(.regularMaterial, in: shape)
        }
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


/// Shows banners at the top of a view.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ChatInterventionBannerInset: ViewModifier {
    /// How much of the view the banners can take up, which several of them exceed at large text sizes.
    private static let maximumHeightFraction = 0.4

    let interventions: ChatInterventions
    let chatID: String?
    /// The messages below which the view shows their interventions as cards.
    var cardMessages: Set<ChatEntity.ID> = []
    var isIncluded: (ChatIntervention) -> Bool = { _ in true }

    @State private var height = CGFloat.infinity
    /// How far the view is pulled down beyond its start.
    @State private var overscroll: CGFloat = 0

    private var banners: some View {
        ChatInterventionBanners(
            interventions: interventions,
            chatID: chatID,
            cardMessages: cardMessages,
            isIncluded: isIncluded,
            maximumHeight: height * Self.maximumHeightFraction
        )
        // A large navigation title moves down with the content, and would otherwise end up behind the banners.
        .offset(y: overscroll)
    }

    func body(content: Content) -> some View {
        Group {
            let content = content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, -geometry.contentOffset.y - geometry.contentInsets.top)
            } action: { _, newValue in
                overscroll = newValue
            }
            if #available(iOS 26, macOS 26, watchOS 26, *) {
                // Blurs what scrolls behind the banners, like the navigation bar above them does.
                content.safeAreaBar(edge: .top, spacing: 0) {
                    banners
                }
            } else {
                content.safeAreaInset(edge: .top, spacing: 0) {
                    banners
                }
            }
        }
        // Measured with the banners, whose height would otherwise change their own limit.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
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
struct ChatInterventionOverlay: ViewModifier {
    /// The messages that have their interventions below them.
    let cardMessages: Set<ChatEntity.ID>

    @Environment(\.chatInterventions) private var context

    func body(content: Content) -> some View {
        if let context {
            content
                .modifier(ChatInterventionBannerInset(
                    interventions: context.interventions,
                    chatID: context.chatID,
                    cardMessages: cardMessages
                ))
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
    /// The side of the conversation the message is on.
    let alignment: Alignment
    /// Whether an intervention is attached to the message.
    let isFlagged: Bool

    @Environment(\.chatInterventions) private var context

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            if isFlagged, let context {
                ChatInterventionCards(interventions: context.interventions, chatID: context.chatID, messageID: messageID)
                    .readableMessageWidth(alignment: alignment)
                    .frame(maxWidth: .infinity, alignment: alignment)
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

    /// Shows the banners of chats at the top of another screen.
    ///
    /// A chat with the ``SwiftUICore/View/chatInterventions(_:chatID:)`` modifier already shows its banners. Use this one where help
    /// has to stay within reach after the participant left the chat, such as a home screen or a voice conversation.
    ///
    /// Apply it to the list or scroll view at the top of the screen, if there is one: the banners move along when it is pulled
    /// down, so they never cover a large navigation title.
    ///
    /// ### Usage
    ///
    /// ```swift
    /// NavigationStack {
    ///     ChatsList()
    ///         .chatInterventionBanners(interventions) { $0.supportPage != nil }
    /// }
    /// .chatInterventionSupportPage(interventions)
    /// ```
    ///
    /// - Note: The banners only ask for their support page. A view with ``SwiftUICore/View/chatInterventionSupportPage(_:)`` has to
    ///     be on screen to show it.
    ///
    /// - Parameters:
    ///   - interventions: The app's interventions.
    ///   - chatID: The chat whose banners to show, or `nil` for those of every chat.
    ///   - isIncluded: Leaves out the interventions it returns `false` for, such as those that only make sense next to the
    ///     conversation.
    public func chatInterventionBanners(
        _ interventions: ChatInterventions,
        chatID: String? = nil,
        where isIncluded: @escaping (ChatIntervention) -> Bool = { _ in true }
    ) -> some View {
        modifier(ChatInterventionBannerInset(interventions: interventions, chatID: chatID, isIncluded: isIncluded))
    }
}


#if DEBUG
@available(iOS 18, macOS 15, watchOS 11, *)
extension ChatIntervention {
    static let preview = ChatIntervention(
        Category(rawValue: "preview_urgent"),
        urgency: .urgent,
        systemImage: "heart.fill",
        text: LocalizedStringResource(stringLiteral: "An urgent notice stays at the top of the chat, with help one tap away."),
        supportPage: SupportPage(
            buttonTitle: LocalizedStringResource(stringLiteral: "Get Help"),
            title: LocalizedStringResource(stringLiteral: "Who Can Help"),
            message: LocalizedStringResource(stringLiteral: "The app says what the participant should know, and whom to call or text."),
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
        ChatEntity(role: .user, text: "Which message is flagged?"),
        ChatEntity(role: .assistant(.response), text: "This answer is, so its notice is right below it.")
    ]
    ChatView(.constant(messages))
        .chatInterventions(interventions, chatID: "chat")
        .task {
            let notice = ChatIntervention(
                ChatIntervention.Category(rawValue: "preview_notice"),
                urgency: .notice,
                systemImage: "info.circle.fill",
                text: LocalizedStringResource(stringLiteral: "A notice about one message can be dismissed once it's read.")
            )
            interventions.raise(notice.attached(to: messages[1].id), inChat: "chat")
            interventions.raise(.preview, inChat: "chat")
        }
}
#endif
