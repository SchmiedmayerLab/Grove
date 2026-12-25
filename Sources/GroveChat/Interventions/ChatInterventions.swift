//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
public import Grove
public import Observation


/// The interventions in an app's chats, and which of them to show.
///
/// An app tells `ChatInterventions` what was flagged, in which chat, and the chat shows it. How an app finds out that a message
/// was flagged is up to the app: GroveChat neither checks messages nor talks to a server.
///
/// Create one instance and keep it for as long as the app runs, because it remembers in which chats a support page already came
/// up on its own. It is a `Module`, so the app's `Configuration` is a good place for it:
///
/// ```swift
/// Configuration {
///     ChatInterventions()
/// }
/// ```
///
/// Show a chat's interventions with ``SwiftUICore/View/chatInterventions(_:chatID:)``, and raise one when something was flagged:
///
/// ```swift
/// interventions.raise(.crisis, inChat: chatID)
/// ```
///
/// ### What the participant sees
///
/// - The support page of an urgent intervention comes up on its own, once per chat. After that, the banner offers it.
/// - The banners are at the top of the chat, one for each ``ChatIntervention/Category-swift.struct``. The most urgent one comes
///   first; of equally urgent ones, the one raised last.
/// - An intervention that is attached to a message is a card below that message; see ``ChatIntervention/attached(to:)``.
/// - A dismissed intervention comes back when it is raised again.
///
/// Interventions belong to a chat, not to the view that shows it. One that is raised after the participant left the chat is still
/// there when they return, and its page comes up on any screen with
/// ``SwiftUICore/View/chatInterventionSupportPage(_:)``.
///
/// ## Topics
///
/// ### Raising interventions
/// - ``raise(_:inChat:)``
/// - ``restore(_:inChat:)``
///
/// ### Reading what is shown
/// - ``active(inChat:)``
/// - ``presented``
///
/// ### Responding to the participant
/// - ``present(_:)``
/// - ``dismiss(_:inChat:)``
/// - ``reset()``
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
@Observable
public final class ChatInterventions: Module, EnvironmentAccessible, DefaultInitializable, Sendable {
    /// An intervention in one of the chats.
    private struct Entry {
        struct ID: Hashable {
            let chatID: String
            let intervention: ChatIntervention.ID
        }

        let chatID: String
        let intervention: ChatIntervention

        var id: ID {
            ID(chatID: chatID, intervention: intervention.id)
        }
    }

    /// A support page that is on screen, or waits for the one that is.
    struct Presentation: Identifiable {
        let id = UUID()
        let intervention: ChatIntervention
        let page: ChatIntervention.SupportPage
    }

    /// Identifies a view that can show the support page.
    final class Presenter {}

    private struct WeakPresenter {
        weak var presenter: Presenter?
    }


    /// What is shown in any of the chats, in the order it was raised.
    private var entries: [Entry] = []
    @ObservationIgnored private var dismissed: Set<Entry.ID> = []
    /// The chats in which a support page already came up on its own.
    @ObservationIgnored private var interruptedChats: Set<String> = []
    /// The support pages to show, one after the other.
    private var presentations: [Presentation] = []
    /// The views on screen that can show the support page, the one that appeared last at the end.
    ///
    /// Weak, because a view that goes away with its whole window doesn't always get to disappear first.
    private var presenters: [WeakPresenter] = []

    /// The intervention whose support page is open, or opens as soon as a screen that can show it appears.
    ///
    /// Use it to pause what the page covers, such as a voice conversation.
    public var presented: ChatIntervention? {
        presentations.first?.intervention
    }


    nonisolated public init() {}


    /// Shows an intervention in a chat, because a message or an answer was just flagged.
    ///
    /// If the intervention is urgent, its support page also comes up on its own, unless one already did in this chat.
    ///
    /// Raising an intervention that the chat already shows replaces it, and one that the participant dismissed comes back.
    ///
    /// - Parameters:
    ///   - intervention: What to show.
    ///   - chatID: The chat the message belongs to. It doesn't have to be the one on screen.
    public func raise(_ intervention: ChatIntervention, inChat chatID: String) {
        let entry = Entry(chatID: chatID, intervention: intervention)
        dismissed.remove(entry.id)
        entries.removeAll { $0.id == entry.id }
        entries.append(entry)
        if intervention.urgency == .urgent, intervention.supportPage != nil, interruptedChats.insert(chatID).inserted {
            present(intervention)
        }
    }

    /// Shows what a chat was flagged for earlier, for example when the chat is opened again after a relaunch.
    ///
    /// No support page comes up on its own. What the chat already shows and what the participant dismissed stays as it is, so this
    /// can be called whenever the app's record of the flags changes.
    ///
    /// - Parameters:
    ///   - interventions: What to show, in the order it was raised.
    ///   - chatID: The chat that was flagged.
    public func restore(_ interventions: [ChatIntervention], inChat chatID: String) {
        var known = dismissed.union(entries.map(\.id)).filter { $0.chatID == chatID }.map(\.intervention)
        var missing: [Entry] = []
        for intervention in interventions {
            // A record may only say what a chat was flagged for, and not for which of its messages.
            let isKnown = intervention.messageID == nil
                ? known.contains { $0.category == intervention.category }
                : known.contains(intervention.id)
            if !isKnown {
                known.append(intervention.id)
                missing.append(Entry(chatID: chatID, intervention: intervention))
            }
        }
        guard !missing.isEmpty else {
            return
        }
        entries.insert(contentsOf: missing, at: 0)
    }

    /// The interventions that the participant has not dismissed, the most urgent first.
    ///
    /// - Parameter chatID: The chat to look at, or `nil` for all of them.
    public func active(inChat chatID: String? = nil) -> [ChatIntervention] {
        activeEntries(inChat: chatID).map(\.intervention)
    }

    /// Shows an intervention's support page, on the screen that the participant is looking at.
    ///
    /// If another page is open, this one follows once the participant closes it. An intervention without a page has nothing to show.
    public func present(_ intervention: ChatIntervention) {
        guard let page = intervention.supportPage,
              // The same help twice in a row says nothing new, even if it is for another chat.
              !presentations.contains(where: { $0.intervention.category == intervention.category }) else {
            return
        }
        presentations.append(Presentation(intervention: intervention, page: page))
    }

    /// Puts an intervention away until it is raised again, if it is dismissible.
    ///
    /// - Parameters:
    ///   - intervention: What to put away.
    ///   - chatID: The chat to put it away in, or `nil` for all of them.
    public func dismiss(_ intervention: ChatIntervention, inChat chatID: String? = nil) {
        dismiss { $0.intervention.id == intervention.id && (chatID == nil || $0.chatID == chatID) }
    }

    /// Forgets every chat, for example because another person uses the device.
    public func reset() {
        entries = []
        dismissed = []
        interruptedChats = []
        presentations = []
    }

    private func activeEntries(inChat chatID: String?) -> [Entry] {
        entries
            .filter { chatID == nil || $0.chatID == chatID }
            .reversed()
            // Sorting is stable, so the one raised last stays first among equally urgent ones.
            .sorted { $0.intervention.urgency > $1.intervention.urgency }
    }

    private func dismiss(where shouldDismiss: (Entry) -> Bool) {
        let dismissing = entries.filter { $0.intervention.isDismissible && shouldDismiss($0) }.map(\.id)
        guard !dismissing.isEmpty else {
            return
        }
        dismissed.formUnion(dismissing)
        entries.removeAll { dismissing.contains($0.id) }
    }
}


// MARK: Banners and cards

@available(iOS 18, macOS 15, watchOS 11, *)
extension ChatInterventions {
    /// The messages in a chat that an intervention is attached to.
    func flaggedMessages(inChat chatID: String) -> Set<ChatEntity.ID> {
        Set(entries.lazy.filter { $0.chatID == chatID }.compactMap(\.intervention.messageID))
    }

    /// The interventions to show below a message.
    func cards(for messageID: ChatEntity.ID, inChat chatID: String) -> [ChatIntervention] {
        active(inChat: chatID).filter { $0.messageID == messageID }
    }

    /// The interventions to show as banners, at most one for each category.
    ///
    /// - Parameters:
    ///   - chatID: The chat to look at, or `nil` for all of them.
    ///   - cardMessages: The messages whose interventions are on screen as cards, and only need a banner if they are urgent.
    ///   - isIncluded: Leaves out the interventions it returns `false` for.
    func banners(
        inChat chatID: String?,
        besidesCardsFor cardMessages: Set<ChatEntity.ID> = [],
        where isIncluded: (ChatIntervention) -> Bool = { _ in true }
    ) -> [ChatIntervention] {
        var categories: Set<ChatIntervention.Category> = []
        return active(inChat: chatID).filter { intervention in
            needsBanner(intervention, besidesCardsFor: cardMessages)
                && isIncluded(intervention)
                && categories.insert(intervention.category).inserted
        }
    }

    /// Puts a banner away, and with it every intervention that it stands for.
    ///
    /// The parameters have to be the ones that the banner was read with.
    func dismissBanner(
        _ banner: ChatIntervention,
        inChat chatID: String?,
        besidesCardsFor cardMessages: Set<ChatEntity.ID> = [],
        where isIncluded: (ChatIntervention) -> Bool = { _ in true }
    ) {
        dismiss { entry in
            entry.intervention.category == banner.category
                && (chatID == nil || entry.chatID == chatID)
                && needsBanner(entry.intervention, besidesCardsFor: cardMessages)
                && isIncluded(entry.intervention)
        }
    }

    private func needsBanner(_ intervention: ChatIntervention, besidesCardsFor cardMessages: Set<ChatEntity.ID>) -> Bool {
        guard intervention.urgency != .urgent, let messageID = intervention.messageID else {
            return true
        }
        return !cardMessages.contains(messageID)
    }
}


// MARK: Support page

@available(iOS 18, macOS 15, watchOS 11, *)
extension ChatInterventions {
    /// The page that a view has to show now. At most one view at a time gets it.
    func presentation(for presenter: Presenter) -> Presentation? {
        presenters.last { $0.presenter != nil }?.presenter === presenter ? presentations.first : nil
    }

    func add(_ presenter: Presenter) {
        remove(presenter)
        presenters.append(WeakPresenter(presenter: presenter))
    }

    func remove(_ presenter: Presenter) {
        presenters.removeAll { $0.presenter == nil || $0.presenter === presenter }
    }

    /// The participant closed a page, so the next one can follow.
    func close(_ presentation: Presentation) {
        presentations.removeAll { $0.id == presentation.id }
    }
}
