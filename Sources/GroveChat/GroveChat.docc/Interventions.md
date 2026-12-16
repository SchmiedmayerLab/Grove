# Interventions

<!--

This source file is part of the Grove open-source project

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

Offer help when a message or an answer in a chat was flagged.

## Overview

An app whose participants talk to a language model often checks the conversation, for example for signs of self-harm, for a medical emergency, or for answers that give medical advice. GroveChat provides what the participant sees when such a check finds something:

- A **support page** with the people who can help, one tap away.
- A **banner** at the top of the chat, which keeps the page within reach.
- A **card** below the message that was flagged.

The check itself is up to the app. It tells ``ChatInterventions`` what it found and remembers it across launches. GroveChat doesn't look at messages, and what reaches a language model stays as it is.

> Important: GroveChat has no categories, texts, phone numbers or links of its own, so that an update can't change what was approved for a study. What to look for, what to say and whom to send participants to depends on the study and the country. Have clinicians and the IRB review it.

### Declare What Can Be Flagged

Declare a ``ChatIntervention/Category-swift.struct`` for everything the app's check can find:

```swift
extension ChatIntervention.Category {
    /// The participant may be at risk of hurting themselves.
    static let selfHarm = Self(rawValue: "self_harm")
    /// The participant writes about taking their medication differently than prescribed.
    static let medicationChange = Self(rawValue: "medication_change")
}
```

A category only identifies what was flagged: a chat has one banner for each. If the check runs on a server, its names for what it finds make good raw values.

### Describe What to Show

A ``ChatIntervention`` describes what the participant sees when something in a category was flagged. Its ``ChatIntervention/Urgency-swift.enum`` decides how it behaves:

| | ``ChatIntervention/Urgency-swift.enum/notice`` and ``ChatIntervention/Urgency-swift.enum/important`` | ``ChatIntervention/Urgency-swift.enum/urgent`` |
| --- | --- | --- |
| Support page | Opens from the banner or the card | Also comes up on its own, once per chat |
| Dismissing | Possible, unless the app prevents it | Not possible |
| Order | Below urgent ones | At the top |

This example offers the 988 Lifeline to participants in the United States:

```swift
extension ChatIntervention {
    static let crisis = ChatIntervention(
        .selfHarm,
        urgency: .urgent,
        systemImage: "heart.fill",
        text: "You're not alone. People are ready to talk with you right now.",
        supportPage: SupportPage(
            buttonTitle: "Get Help",
            title: "You're Not Alone",
            message: "The 988 Suicide & Crisis Lifeline is free, confidential, and open day and night.",
            actions: [
                .call("988", title: "Call 988"),
                .text("988", title: "Text 988"),
                .call("911", title: "In Danger? Call 911", systemImage: "staroflife.fill")
            ]
        )
    )
}
```

An action can also run code in the app, for example to let the participant write to their care team:

```swift
extension ChatIntervention {
    static func medicationChange(writeToCareTeam: @escaping @MainActor @Sendable () -> Void) -> Self {
        Self(
            .medicationChange,
            urgency: .important,
            systemImage: "pills.fill",
            text: "Talk to your care team before you change how you take your medication.",
            supportPage: SupportPage(
                buttonTitle: "Contact",
                title: "Your Care Team Can Help",
                message: "They know your medication and can tell you what is safe to change.",
                actions: [
                    .perform(title: "Write a Message", systemImage: "envelope.fill", action: writeToCareTeam),
                    .call("(650) 555-0100", title: "Call (650) 555-0100")
                ]
            )
        )
    }
}
```

### Show Interventions in a Chat

Create one ``ChatInterventions`` for the app. It is a `Module`, so it can be part of the app's `Configuration`. Then tell the chat which interventions are its own:

```swift
struct ConversationView: View {
    @Environment(ChatInterventions.self) private var interventions
    let chatID: String
    @State private var chat = Chat()

    var body: some View {
        ChatView($chat)
            .chatInterventions(interventions, chatID: chatID)
    }
}
```

When the app learns that something was flagged, it raises an intervention. The chat doesn't have to be on screen:

```swift
interventions.raise(.crisis, inChat: chatID)
```

### Show What Was Flagged

Attach an intervention to a message to show it as a card right below that message, instead of as a banner:

```swift
let medicationChange = ChatIntervention.medicationChange {
    isWritingToCareTeam = true
}
interventions.raise(medicationChange.attached(to: message.id), inChat: chatID)
```

Every flagged message has its own card, which the participant dismisses on its own. An urgent intervention keeps its banner too, so help is still there when the card is scrolled away. If the chat doesn't show the message, the banner takes the card's place.

### Bring Interventions Back After a Relaunch

``ChatInterventions`` only keeps its state in memory. When a chat is opened again, restore what your app has on record:

```swift
ChatView($chat)
    .chatInterventions(interventions, chatID: chatID)
    .onChange(of: flags, initial: true) {
        interventions.restore(flags.map(\.intervention), inChat: chatID)
    }
```

Restoring never brings up a support page on its own, and leaves alone what the participant dismissed since the app was launched.

### Offer Help Outside the Chat

A check can take longer than the participant stays in the chat. Apply ``SwiftUICore/View/chatInterventionSupportPage(_:)`` to the screens around the chat, so that the page still comes up, and ``SwiftUICore/View/chatInterventionBanners(_:chatID:where:)`` where help has to stay within reach:

```swift
NavigationStack {
    ChatsList()
        .chatInterventionBanners(interventions) { $0.supportPage != nil }
}
.chatInterventionSupportPage(interventions)
```

Also apply `chatInterventionSupportPage(_:)` to what covers these screens, such as a voice conversation in a `fullScreenCover`. Only the view that appeared last shows the page, so it never comes up twice.

When another person starts to use the device, forget everything with ``ChatInterventions/reset()``.

## Topics

### Describing an intervention

- ``ChatIntervention``

### Raising interventions

- ``ChatInterventions``

### Showing interventions

- ``SwiftUICore/View/chatInterventions(_:chatID:)``
- ``SwiftUICore/View/chatInterventionSupportPage(_:)``
- ``SwiftUICore/View/chatInterventionBanners(_:chatID:where:)``
