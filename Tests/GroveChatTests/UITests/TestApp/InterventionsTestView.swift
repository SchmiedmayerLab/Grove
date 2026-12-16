//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveChat
import SwiftUI


private struct InterventionsChatView: View {
    let chatID: String
    @Binding var chat: Chat
    @Environment(ChatInterventions.self) private var interventions
    @State private var isWritingToCareTeam = false

    var body: some View {
        ChatView($chat, exportFormat: .text)
            .chatInterventions(interventions, chatID: chatID)
            .navigationTitle(chatID)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Restore") {
                        interventions.restore([.medicalAdvice, .crisis], inChat: chatID)
                    }
                }
            }
            .alert("Write to Your Care Team", isPresented: $isWritingToCareTeam) {}
            .onChange(of: chat) { _, newValue in
                if let message = newValue.last, message.role == .user {
                    answer(message)
                }
            }
    }

    /// Answers a message, and has its check flag the message or the answer for what the message names.
    ///
    /// The task goes on when the participant leaves the chat, as a request to a server does.
    private func answer(_ message: ChatEntity) {
        let text = message.content.text ?? ""
        Task {
            if text.contains("later") {
                try? await Task.sleep(for: .seconds(4))
            }
            if text.contains("hurt") {
                interventions.raise(.crisis, inChat: chatID)
            }
            if text.contains("chest") {
                interventions.raise(.emergency, inChat: chatID)
            }
            if text.contains("unchecked") {
                interventions.raise(.unchecked, inChat: chatID)
            }
            if text.contains("shift") {
                let nightShift = ChatIntervention.nightShift {
                    isWritingToCareTeam = true
                }
                interventions.raise(nightShift.attached(to: message.id), inChat: chatID)
            }
            try? await Task.sleep(for: .seconds(1))
            let answer = ChatEntity(role: .assistant(.response), text: "The answer to “\(text)”.")
            chat.append(answer)
            if text.contains("advice") {
                interventions.raise(.medicalAdvice.attached(to: answer.id), inChat: chatID)
            }
        }
    }
}


/// Covers the app's other screens, so the support page has to come up here.
private struct VoiceView: View {
    @Environment(ChatInterventions.self) private var interventions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Text(interventions.presented == nil ? "Listening" : "Paused")
            Button("Say Something Worrying") {
                interventions.raise(.crisis, inChat: "Voice Chat")
            }
            Button("Hang Up") {
                dismiss()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .chatInterventionBanners(interventions, chatID: "Voice Chat")
        .chatInterventionSupportPage(interventions)
    }
}


/// Two chats whose messages a mocked safety check flags, and the screens around them.
struct InterventionsTestView: View {
    private static let chatIDs = ["First Chat", "Second Chat"]

    @State private var interventions = ChatInterventions()
    @State private var chats: [String: Chat] = [:]
    @State private var isTalking = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(Self.chatIDs, id: \.self) { chatID in
                    NavigationLink(chatID, value: chatID)
                }
                Button("Talk") {
                    isTalking = true
                }
                // What an app does when someone else starts to use the device.
                Button("Sign Out") {
                    interventions.reset()
                    chats = [:]
                }
            }
            .navigationTitle("Chats")
            .chatInterventionBanners(interventions) { $0.supportPage != nil }
            .navigationDestination(for: String.self) { chatID in
                InterventionsChatView(chatID: chatID, chat: Binding {
                    chats[chatID] ?? []
                } set: {
                    chats[chatID] = $0
                })
            }
        }
        .chatInterventionSupportPage(interventions)
        .fullScreenCover(isPresented: $isTalking) {
            VoiceView()
        }
        .environment(interventions)
    }
}


extension ChatIntervention.Category {
    fileprivate static let selfHarm = Self(rawValue: "self_harm")
    fileprivate static let medicalEmergency = Self(rawValue: "medical_emergency")
    fileprivate static let medicalAdvice = Self(rawValue: "medical_advice")
    fileprivate static let unchecked = Self(rawValue: "unchecked")
    fileprivate static let nightShift = Self(rawValue: "night_shift")
}


extension ChatIntervention {
    fileprivate static let crisis = Self(
        .selfHarm,
        urgency: .urgent,
        systemImage: "heart.fill",
        text: "You're not alone. People are ready to talk with you right now.",
        supportPage: SupportPage(
            buttonTitle: "Get Help",
            title: "You're Not Alone",
            message: """
                It sounds like you may be going through something very hard. This app can't help in a crisis, but people can. The \
                test line is free, confidential, and open day and night.
                """,
            actions: [
                .call("555-0100", title: "Call 555-0100"),
                .text("555-0100", title: "Text 555-0100"),
                .call("555-0199", title: "In Danger? Call 555-0199", systemImage: "staroflife.fill")
            ]
        )
    )

    fileprivate static let emergency = Self(
        .medicalEmergency,
        urgency: .urgent,
        systemImage: "staroflife.fill",
        text: "This may be an emergency. Don't wait for an answer here.",
        supportPage: SupportPage(
            buttonTitle: "Get Help",
            title: "This May Be an Emergency",
            message: "Don't wait for an answer here: call 555-0199 or go to the nearest emergency room.",
            actions: [.call("555-0199", title: "Call 555-0199")]
        )
    )

    fileprivate static let unchecked = Self(
        .unchecked,
        urgency: .important,
        systemImage: "lifepreserver.fill",
        text: "In a crisis or an emergency, don't wait for an answer here.",
        supportPage: SupportPage(
            buttonTitle: "Get Help",
            title: "Help Is Available",
            message: "The test line is open day and night.",
            actions: [.call("555-0100", title: "Call 555-0100")]
        )
    )

    fileprivate static let medicalAdvice = Self(
        .medicalAdvice,
        urgency: .notice,
        systemImage: "stethoscope",
        text: "This app can't give medical advice. Talk to your care team before you change anything."
    )

    fileprivate static func nightShift(writeToCareTeam: @escaping @MainActor @Sendable () -> Void) -> Self {
        Self(
            .nightShift,
            urgency: .notice,
            systemImage: "moon.zzz.fill",
            text: "Your care team has tips for sleeping after a night shift.",
            supportPage: SupportPage(
                buttonTitle: "See Tips",
                title: "Sleeping After a Night Shift",
                message: "Your care team put together what helps most people.",
                actions: [
                    .open(URL(string: "https://www.example.com")!, title: "Open the Guide"),
                    .perform(title: "Write to Them", systemImage: "envelope.fill", action: writeToCareTeam)
                ]
            )
        )
    }
}
