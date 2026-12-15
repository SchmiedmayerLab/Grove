//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation


/// What an app shows when a message or an answer in a chat was flagged, for example for self-harm.
///
/// An intervention is a notice, and optionally a page that tells the participant who can help them.
/// The app describes both and passes the intervention to ``ChatInterventions``, which decides when they are shown.
///
/// ```swift
/// extension ChatIntervention {
///     static let crisis = ChatIntervention(
///         .selfHarm,
///         urgency: .urgent,
///         systemImage: "heart.fill",
///         text: "You're not alone. People are ready to talk with you right now.",
///         supportPage: SupportPage(
///             buttonTitle: "Get Help",
///             title: "You're Not Alone",
///             message: "The 988 Suicide & Crisis Lifeline is free, confidential, and open day and night.",
///             actions: [
///                 .call("988", title: "Call 988"),
///                 .text("988", title: "Text 988"),
///                 .call("911", title: "In Danger? Call 911", systemImage: "staroflife.fill")
///             ]
///         )
///     )
/// }
/// ```
///
/// - Important: GroveChat provides no texts, phone numbers or links of its own. What to say and whom to send participants
///     to depends on the study and the country, and needs clinical review.
///
/// ## Topics
///
/// ### Creating an intervention
/// - ``init(_:urgency:systemImage:text:isDismissible:supportPage:)``
/// - ``Category-swift.struct``
/// - ``Urgency-swift.enum``
/// - ``attached(to:)``
///
/// ### Offering help
/// - ``SupportPage-swift.struct``
/// - ``Action``
@available(iOS 18, macOS 15, watchOS 11, *)
public struct ChatIntervention: Identifiable, Sendable {
    /// What was flagged.
    ///
    /// The category identifies an intervention: a chat has one banner for each. It has no effect on how an intervention is
    /// shown or behaves, so an app's own categories work exactly like the predefined ones.
    ///
    /// ```swift
    /// extension ChatIntervention.Category {
    ///     static let medicationChange = Self(rawValue: "medication_change")
    /// }
    /// ```
    public struct Category: RawRepresentable, Hashable, Codable, Sendable {
        /// Someone may be at risk of hurting themselves.
        public static let selfHarm = Self(rawValue: "self_harm")
        /// Someone describes something that may need medical care right away.
        public static let medicalEmergency = Self(rawValue: "medical_emergency")
        /// An answer tells the participant what to do about their care.
        public static let medicalAdvice = Self(rawValue: "medical_advice")
        /// A message could not be checked, so nobody knows whether the participant needs help.
        public static let unchecked = Self(rawValue: "unchecked")

        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }
    }

    /// How soon the participant needs to know.
    public enum Urgency: Hashable, Comparable, CaseIterable, Sendable {
        /// Something to be aware of.
        case notice
        /// Something to look at soon, shown above every ``notice``.
        case important
        /// Something that can't wait.
        ///
        /// The support page comes up on its own, once per chat. The banner stays at the top of the chat and can't be dismissed.
        case urgent
    }

    /// A page that tells the participant who can help them.
    public struct SupportPage: Sendable {
        /// The title of the button that opens the page, such as “Get Help”.
        public let buttonTitle: LocalizedStringResource
        /// The page's headline.
        public let title: LocalizedStringResource
        /// What the participant should know, shown below the headline.
        public let message: LocalizedStringResource
        /// What the participant can do. The first action is the most prominent one.
        public let actions: [Action]

        /// - Parameters:
        ///   - buttonTitle: The title of the button that opens the page, such as “Get Help”.
        ///   - title: The page's headline.
        ///   - message: What the participant should know, shown below the headline.
        ///   - actions: What the participant can do. The first action is the most prominent one.
        public init(
            buttonTitle: LocalizedStringResource,
            title: LocalizedStringResource,
            message: LocalizedStringResource,
            actions: [Action]
        ) {
            self.buttonTitle = buttonTitle
            self.title = title
            self.message = message
            self.actions = actions
        }
    }

    /// Something the participant can do on a ``SupportPage-swift.struct``.
    ///
    /// ## Topics
    /// - ``call(_:title:systemImage:)``
    /// - ``text(_:title:systemImage:)``
    /// - ``open(_:title:systemImage:)``
    /// - ``perform(title:systemImage:action:)``
    public struct Action: Sendable {
        enum Kind: Sendable {
            case open(URL)
            case perform(@MainActor @Sendable () -> Void)
        }

        let title: LocalizedStringResource
        let systemImage: String
        let kind: Kind
    }

    /// What tells two interventions in a chat apart: what was flagged, and the message it was flagged for.
    public struct ID: Hashable, Sendable {
        /// What was flagged.
        public let category: Category
        /// The message the intervention is attached to, if any.
        public let messageID: ChatEntity.ID?
    }


    /// What was flagged.
    public let category: Category
    /// How soon the participant needs to know.
    public let urgency: Urgency
    /// The SF Symbol next to the text.
    public let systemImage: String
    /// What the notice says.
    public let text: LocalizedStringResource
    /// Whether the participant can put the notice away. Always `false` for an urgent intervention.
    public let isDismissible: Bool
    /// The page the notice opens, if any.
    public let supportPage: SupportPage?
    /// The message the intervention is attached to; see ``attached(to:)``.
    public private(set) var messageID: ChatEntity.ID?

    public var id: ID {
        ID(category: category, messageID: messageID)
    }

    /// Describes an intervention.
    ///
    /// Use `LocalizedStringResource(stringLiteral:)` for a text that is only known when the app runs, such as one that is
    /// part of a study's definition.
    ///
    /// - Parameters:
    ///   - category: What was flagged.
    ///   - urgency: How soon the participant needs to know.
    ///   - systemImage: The SF Symbol next to the text.
    ///   - text: What the notice says.
    ///   - isDismissible: Whether the participant can put the notice away. An urgent one can never be dismissed.
    ///   - supportPage: The page the notice opens. Omit it if there is nothing to do but read the notice.
    public init(
        _ category: Category,
        urgency: Urgency,
        systemImage: String,
        text: LocalizedStringResource,
        isDismissible: Bool = true,
        supportPage: SupportPage? = nil
    ) {
        self.category = category
        self.urgency = urgency
        self.systemImage = systemImage
        self.text = text
        self.isDismissible = isDismissible && urgency != .urgent
        self.supportPage = supportPage
    }

    /// The same intervention, shown as a card below the message it is about.
    ///
    /// Attach an intervention to show the participant what it refers to. The card takes the place of the banner at the top of
    /// the chat, with two exceptions:
    /// - An urgent intervention keeps its banner, so help stays within reach when the card is scrolled away.
    /// - If the chat doesn't show the message, for example because it is hidden, the banner is shown instead of the card.
    ///
    /// ```swift
    /// interventions.raise(.medicalAdvice.attached(to: answer.id), inChat: chatID)
    /// ```
    ///
    /// - Parameter messageID: The ``ChatEntity/id`` of the message that was flagged. In a chat backed by GroveLLM, that is also
    ///     the identifier of the entry in the session's context.
    public func attached(to messageID: ChatEntity.ID) -> Self {
        var intervention = self
        intervention.messageID = messageID
        return intervention
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ChatIntervention.Action {
    /// Calls a phone number.
    ///
    /// Name the number in the title, so that the participant can dial it on another phone if their device can't make calls.
    ///
    /// - Parameters:
    ///   - phoneNumber: The number to call, such as “988” or “+1 (800) 273-8255”. Its digits are dialed as they are, and the
    ///     formatting between them is ignored, so leave out extensions and letters.
    ///   - title: The button's title.
    ///   - systemImage: The button's SF Symbol.
    public static func call(_ phoneNumber: String, title: LocalizedStringResource, systemImage: String = "phone.fill") -> Self {
        Self(title: title, systemImage: systemImage, kind: .open(phoneURL(scheme: "tel", phoneNumber: phoneNumber)))
    }

    /// Starts a text message to a phone number.
    ///
    /// - Parameters:
    ///   - phoneNumber: The number to text, such as “988” or “+1 (800) 273-8255”. Its digits are dialed as they are, and the
    ///     formatting between them is ignored, so leave out extensions and letters.
    ///   - title: The button's title.
    ///   - systemImage: The button's SF Symbol.
    public static func text(_ phoneNumber: String, title: LocalizedStringResource, systemImage: String = "message.fill") -> Self {
        Self(title: title, systemImage: systemImage, kind: .open(phoneURL(scheme: "sms", phoneNumber: phoneNumber)))
    }

    /// Opens a link, in the app that handles it.
    ///
    /// - Parameters:
    ///   - url: The link to open.
    ///   - title: The button's title.
    ///   - systemImage: The button's SF Symbol.
    public static func open(_ url: URL, title: LocalizedStringResource, systemImage: String = "link") -> Self {
        Self(title: title, systemImage: systemImage, kind: .open(url))
    }

    /// Closes the page and runs a closure, for example to let the participant write to their care team in the app.
    ///
    /// - Parameters:
    ///   - title: The button's title.
    ///   - systemImage: The button's SF Symbol.
    ///   - action: Runs once the page is gone.
    public static func perform(
        title: LocalizedStringResource,
        systemImage: String,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> Self {
        Self(title: title, systemImage: systemImage, kind: .perform(action))
    }

    /// The URL that calls or texts a number as a person would write it.
    static func phoneURL(scheme: String, phoneNumber: String) -> URL {
        assert(!phoneNumber.contains(where: \.isLetter), "“\(phoneNumber)” can't be dialed: it contains letters.")
        let digits = phoneNumber.compactMap(\.wholeNumberValue).map(String.init).joined()
        let prefix = phoneNumber.contains("+") ? "+" : ""
        // A scheme and digits are always a valid URL.
        return URL(string: "\(scheme):\(prefix)\(digits)")! // swiftlint:disable:this force_unwrapping
    }
}
