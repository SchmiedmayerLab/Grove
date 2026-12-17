//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveChat
import Testing


@Suite("Chat interventions")
@MainActor
struct ChatInterventionsTests {
    private static let page = ChatIntervention.SupportPage(
        buttonTitle: "Help",
        title: "Title",
        message: "Message",
        actions: [.call("555-0100", title: "Call")]
    )

    private let crisis = ChatIntervention(.selfHarm, urgency: .urgent, systemImage: "heart", text: "Crisis", supportPage: page)
    private let emergency = ChatIntervention(.medicalEmergency, urgency: .urgent, systemImage: "staroflife", text: "Emergency", supportPage: page)
    private let unchecked = ChatIntervention(.unchecked, urgency: .important, systemImage: "lifepreserver", text: "Unchecked", supportPage: page)
    private let advice = ChatIntervention(.medicalAdvice, urgency: .notice, systemImage: "stethoscope", text: "Advice")
    private let nightShift = ChatIntervention(.nightShift, urgency: .urgent, systemImage: "moon", text: "Shift", supportPage: page)

    private let interventions = ChatInterventions()
    private let presenter = ChatInterventions.Presenter()

    init() {
        interventions.add(presenter)
    }


    // MARK: Support page

    @Test("The page comes up on its own once per chat, whatever is flagged next")
    func interruptsOncePerChat() {
        interventions.raise(crisis, inChat: "A")
        #expect(interventions.presented?.category == .selfHarm)
        closePage()

        interventions.raise(crisis, inChat: "A")
        interventions.raise(emergency, inChat: "A")
        #expect(interventions.presented == nil)

        interventions.raise(emergency, inChat: "B")
        #expect(interventions.presented?.category == .medicalEmergency, "Another chat has its own page.")
    }

    @Test("Only an urgent intervention that has a page brings it up")
    func interruptsForUrgentPagesOnly() {
        interventions.raise(unchecked, inChat: "A")
        interventions.raise(advice, inChat: "A")
        interventions.raise(ChatIntervention(.selfHarm, urgency: .urgent, systemImage: "heart", text: "No page"), inChat: "A")
        #expect(interventions.presented == nil)

        interventions.raise(emergency, inChat: "A")
        #expect(interventions.presented?.category == .medicalEmergency, "What had no page to show hasn't used up the chat's one.")
    }

    @Test("The banner opens the page again, also after a relaunch")
    func presentsOnRequest() {
        interventions.restore([crisis], inChat: "A")
        #expect(interventions.presented == nil)

        interventions.present(crisis)
        #expect(interventions.presented?.category == .selfHarm)
        closePage()

        interventions.raise(crisis, inChat: "A")
        #expect(interventions.presented?.category == .selfHarm, "What is flagged now still comes up on its own.")
    }

    @Test("A page doesn't replace the one that is being read, it follows it")
    func pagesFollowEachOther() {
        interventions.raise(crisis, inChat: "A")
        interventions.raise(emergency, inChat: "B")
        interventions.raise(crisis, inChat: "C")
        #expect(interventions.presented?.category == .selfHarm)

        closePage()
        #expect(interventions.presented?.category == .medicalEmergency)
        closePage()
        #expect(interventions.presented == nil, "The same help doesn't come up twice in a row.")
    }

    @Test("Only the view that appeared last shows the page")
    func onePresenter() {
        let cover = ChatInterventions.Presenter()
        interventions.add(cover)
        interventions.raise(crisis, inChat: "A")
        #expect(interventions.presentation(for: cover) != nil)
        #expect(interventions.presentation(for: presenter) == nil)

        interventions.remove(cover)
        #expect(interventions.presentation(for: presenter) != nil, "The page moves on with the participant.")
    }

    @Test("A view that went away without disappearing doesn't keep the page")
    func abandonedPresenter() {
        do {
            let window = ChatInterventions.Presenter()
            interventions.add(window)
        }
        interventions.raise(crisis, inChat: "A")
        #expect(interventions.presentation(for: presenter) != nil)
    }

    @Test("A page that nobody can show waits for the next view that can")
    func pageWaitsForPresenter() {
        interventions.remove(presenter)
        interventions.raise(crisis, inChat: "A")
        #expect(interventions.presentation(for: presenter) == nil)

        interventions.add(presenter)
        #expect(interventions.presentation(for: presenter) != nil)
    }


    // MARK: Banners

    @Test("The most urgent banner comes first, and the last one raised among equals")
    func bannerOrder() {
        for intervention in [advice, crisis, unchecked, emergency] {
            interventions.raise(intervention, inChat: "A")
        }
        #expect(banners() == [.medicalEmergency, .selfHarm, .unchecked, .medicalAdvice])

        interventions.raise(crisis, inChat: "A")
        #expect(banners() == [.selfHarm, .medicalEmergency, .unchecked, .medicalAdvice])
    }

    @Test("An urgent banner can't be dismissed, whatever the app asks for")
    func urgentBannerStays() {
        #expect(!crisis.isDismissible)
        interventions.raise(crisis, inChat: "A")

        interventions.dismissBanner(crisis, inChat: "A")
        interventions.dismiss(crisis)

        #expect(banners() == [.selfHarm])
    }

    @Test("An app can keep the participant from dismissing a less urgent banner")
    func lastingNotice() {
        let notice = ChatIntervention(.unchecked, urgency: .notice, systemImage: "info", text: "Stays", isDismissible: false)
        interventions.raise(notice, inChat: "A")
        interventions.dismiss(notice, inChat: "A")
        #expect(banners() == [.unchecked])
    }

    @Test("A dismissed banner comes back with the next flag of its kind only")
    func dismissedBannerReturns() {
        interventions.raise(advice, inChat: "A")
        interventions.raise(advice, inChat: "B")
        interventions.dismissBanner(advice, inChat: "A")
        #expect(banners().isEmpty)
        #expect(banners(inChat: "B") == [.medicalAdvice], "Another chat keeps its own.")

        interventions.raise(unchecked, inChat: "A")
        interventions.restore([advice], inChat: "A")
        #expect(banners() == [.unchecked])

        interventions.raise(advice, inChat: "A")
        #expect(banners() == [.unchecked, .medicalAdvice])
    }

    @Test("Restoring adds what is missing, in its order and behind what was raised since")
    func restoring() {
        interventions.raise(emergency, inChat: "A")
        interventions.restore([nightShift, crisis, crisis, emergency], inChat: "A")

        #expect(banners() == [.medicalEmergency, .selfHarm, .nightShift])
        #expect(interventions.active(inChat: "A").count == 3)
        #expect(interventions.active(inChat: "B").isEmpty)
    }

    @Test("A screen outside the chats sees every chat, with one banner per category")
    func acrossChats() {
        interventions.raise(advice, inChat: "A")
        interventions.raise(crisis, inChat: "B")
        interventions.raise(advice, inChat: "C")

        #expect(interventions.active().map(\.category) == [.selfHarm, .medicalAdvice, .medicalAdvice])
        #expect(banners(inChat: nil) == [.selfHarm, .medicalAdvice])

        interventions.dismissBanner(advice, inChat: nil)
        #expect(interventions.active().map(\.category) == [.selfHarm])
    }

    @Test("What a screen leaves out doesn't hide another intervention of the same category")
    func filteredBanners() {
        let withoutPage = ChatIntervention(.selfHarm, urgency: .urgent, systemImage: "heart", text: "No page")
        interventions.raise(crisis, inChat: "A")
        interventions.raise(withoutPage, inChat: "B")

        #expect(interventions.banners(inChat: nil).map(\.text) == ["No page"])
        #expect(interventions.banners(inChat: nil) { $0.supportPage != nil }.map(\.text) == ["Crisis"])
    }

    @Test("Dismissing a banner keeps what the screen left out")
    func dismissingFilteredBanner() {
        let adviceWithPage = ChatIntervention(.medicalAdvice, urgency: .notice, systemImage: "stethoscope", text: "Page", supportPage: Self.page)
        interventions.raise(adviceWithPage, inChat: "A")
        interventions.raise(advice, inChat: "B")

        interventions.dismissBanner(adviceWithPage, inChat: nil) { $0.supportPage != nil }
        #expect(banners().isEmpty)
        #expect(banners(inChat: "B") == [.medicalAdvice])
    }

    @Test("A reset leaves nothing for the next person")
    func reset() {
        interventions.raise(crisis, inChat: "A")
        interventions.raise(advice, inChat: "A")
        interventions.dismiss(advice, inChat: "A")

        interventions.reset()
        #expect(interventions.presented == nil)
        #expect(interventions.active().isEmpty)

        interventions.restore([advice], inChat: "A")
        #expect(banners() == [.medicalAdvice], "What the previous person dismissed is forgotten.")
        interventions.raise(crisis, inChat: "A")
        #expect(interventions.presented?.category == .selfHarm, "And so is that their page already came up.")
    }


    // MARK: Cards

    @Test("An attached intervention is a card below its message instead of a banner")
    func cardInsteadOfBanner() {
        let first = UUID()
        let second = UUID()
        interventions.raise(advice.attached(to: first), inChat: "A")
        interventions.raise(advice.attached(to: second), inChat: "A")

        #expect(interventions.flaggedMessages(inChat: "A") == [first, second])
        #expect(interventions.cards(for: first, inChat: "A").map(\.category) == [.medicalAdvice])
        #expect(interventions.cards(for: first, inChat: "B").isEmpty)
        #expect(banners(besidesCardsFor: [first, second]).isEmpty)

        interventions.dismiss(advice.attached(to: first), inChat: "A")
        #expect(interventions.flaggedMessages(inChat: "A") == [second], "Every card is dismissed on its own.")
        interventions.restore([advice], inChat: "A")
        #expect(
            banners(besidesCardsFor: [first, second]).isEmpty,
            "A record that doesn't name the message adds no banner to what the chat already shows."
        )
    }

    @Test("An urgent intervention has a banner besides its card")
    func urgentCardKeepsBanner() {
        let message = UUID()
        interventions.raise(crisis.attached(to: message), inChat: "A")

        #expect(interventions.cards(for: message, inChat: "A").map(\.category) == [.selfHarm])
        #expect(banners(besidesCardsFor: [message]) == [.selfHarm])
        #expect(interventions.presented?.category == .selfHarm)
    }

    @Test("Without the message in the conversation, a banner stands in for the cards")
    func bannerStandsInForCards() {
        let shown = UUID()
        interventions.raise(advice.attached(to: shown), inChat: "A")
        interventions.raise(advice.attached(to: UUID()), inChat: "A")
        interventions.raise(advice.attached(to: UUID()), inChat: "A")
        #expect(banners(besidesCardsFor: [shown]) == [.medicalAdvice], "One banner stands for both.")

        interventions.dismissBanner(advice, inChat: "A", besidesCardsFor: [shown])
        #expect(banners(besidesCardsFor: [shown]).isEmpty)
        #expect(interventions.flaggedMessages(inChat: "A") == [shown], "The card that is on screen stays.")
    }


    // MARK: Actions

    @Test("Phone numbers are dialed as a person would read them", arguments: [
        ("988", "tel:988"),
        ("+1 (800) 273-8255", "tel:+18002738255"),
        ("116 123", "tel:116123"),
        ("٩٨٨", "tel:988")
    ])
    func phoneNumbers(number: String, url: String) {
        #expect(ChatIntervention.Action.phoneURL(scheme: "tel", phoneNumber: number).absoluteString == url)
    }


    private func closePage() {
        if let presentation = interventions.presentation(for: presenter) {
            interventions.close(presentation)
        }
    }

    private func banners(inChat chatID: String? = "A", besidesCardsFor messages: Set<UUID> = []) -> [ChatIntervention.Category] {
        interventions.banners(inChat: chatID, besidesCardsFor: messages).map(\.category)
    }
}


/// GroveChat has no categories of its own, so the tests declare theirs, as an app does.
extension ChatIntervention.Category {
    fileprivate static let selfHarm = Self(rawValue: "self_harm")
    fileprivate static let medicalEmergency = Self(rawValue: "medical_emergency")
    fileprivate static let medicalAdvice = Self(rawValue: "medical_advice")
    fileprivate static let unchecked = Self(rawValue: "unchecked")
    fileprivate static let nightShift = Self(rawValue: "night_shift")
}
