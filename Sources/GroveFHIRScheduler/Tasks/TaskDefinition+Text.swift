//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import GroveLocalization


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// A title or instructions, with translations.
    ///
    /// ```swift
    /// // From the app's string catalog
    /// let title = TaskDefinition.Text(localized: "Measure your blood pressure")
    /// // From data
    /// let translated = TaskDefinition.Text("Measure your blood pressure", language: "en", translations: ["de": "Blutdruck messen"])
    /// // Without translations. This doesn't look into the string catalog.
    /// let plain: TaskDefinition.Text = "Measure your blood pressure"
    /// ```
    ///
    /// The text and all its translations are stored with the task. Every device chooses one of them when it shows the task.
    ///
    /// All devices that register the same revision of a task have to pass the same texts, whatever their language is. Only texts from a string catalog can be
    /// different, see ``init(localized:)``.
    public struct Text: Hashable, Sendable {
        /// The text that is used if no translation fits better.
        public let text: String
        /// The language of ``text`` as a BCP 47 tag such as `en` or `en-US`, if it is known.
        public let language: String?
        /// The translations of ``text``, by the BCP 47 tag of their language.
        public let translations: [String: String]
        /// Whether the app has just read the text from its string catalog. This is never stored, and doesn't matter when texts are compared.
        let isFromCatalog: Bool

        /// Creates a text.
        ///
        /// - Parameters:
        ///   - text: The text that is used if no translation fits better.
        ///   - language: The language of the text as a BCP 47 tag, such as `en` or `en-US`.
        ///   - translations: The translations by the BCP 47 tag of their language.
        public init(_ text: String, language: String? = nil, translations: [String: String] = [:]) {
            self.init(text, language: language, translations: translations, isFromCatalog: false)
        }

        init(_ text: String, language: String?, translations: [String: String], isFromCatalog: Bool) {
            self.text = text
            self.language = language
            self.translations = translations
            self.isFromCatalog = isFromCatalog
        }

        /// Creates a text from a dictionary of translations, for example from a study.
        ///
        /// - Parameter translations: The text in different languages. The one in US English is used if no other fits better, or the first one in
        ///     the alphabetical order of their languages if there is none in US English.
        /// - Returns: `nil` if the dictionary is empty.
        public init?(_ translations: LocalizationsDictionary<String>) {
            var texts = Dictionary(translations.map { ($0.key.description, $0.value) }) { first, _ in first }
            let fallback = LocalizationKey.enUS.description
            guard let language = texts[fallback] != nil ? fallback : texts.keys.min(by: { $0.isOrderedBefore($1) }),
                  let text = texts.removeValue(forKey: language) else {
                return nil
            }
            self.init(text, language: language, translations: texts)
        }

        /// The text in the language that fits best.
        ///
        /// If the language of ``text`` isn't known, a translation is only used for the most preferred language. The user might understand ``text`` better than
        /// a translation into a language further down their list.
        ///
        /// - Parameter preferredLanguages: The languages that the user prefers, the most preferred one first.
        public func localized(for preferredLanguages: [String] = Locale.preferredLanguages) -> String {
            guard !translations.isEmpty, !preferredLanguages.isEmpty else {
                return text
            }
            let available = translations.keys.sorted { $0.isOrderedBefore($1) } + (language.map { [$0] } ?? [])
            // `Bundle` chooses the language of the app in the same way. It returns the first available language if none fits, so that has to be one that
            // never does: "zxx" stands for "no language".
            let match = Bundle.preferredLocalizations(
                from: ["zxx"] + available,
                forPreferences: language == nil ? Array(preferredLanguages.prefix(1)) : preferredLanguages
            ).first
            return match.flatMap { translations[$0] } ?? text
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text {
    /// Compares the texts character by character. Swift treats different ways of writing a character such as "é" as equal, but other platforms don't.
    public static func == (lhs: TaskDefinition.Text, rhs: TaskDefinition.Text) -> Bool {
        lhs.text.unicodeScalars.elementsEqual(rhs.text.unicodeScalars)
            && lhs.language == rhs.language
            && lhs.translations.count == rhs.translations.count
            && lhs.translations.allSatisfy { language, text in
                rhs.translations[language].map { $0.unicodeScalars.elementsEqual(text.unicodeScalars) } ?? false
            }
    }

    @_documentation(visibility: internal)
    public func hash(into hasher: inout Hasher) { // swiftlint:disable:this missing_docs
        hasher.combine(text)
        hasher.combine(language)
        hasher.combine(translations)
    }
}


#if canImport(Darwin)
@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text {
    /// Creates a text from a string catalog, in all languages that the catalog has for it.
    ///
    /// ```swift
    /// TaskDefinition(id: "bp", title: .init(localized: "Measure your blood pressure"), schedule: .daily(at: "09:00"))
    /// ```
    ///
    /// If you change such a text or add a translation, you don't have to increase the revision of the task set. The app shows its new text as soon as it has
    /// registered the tasks. Other platforms and servers get it with the next revision.
    ///
    /// Increase the revision if the text means something else now. The task then gets a new version, and what the user did before keeps the old text.
    ///
    /// The result is plain text, so Markdown and automatic grammar agreement don't have an effect. Texts in the folder `Base.lproj`, which older projects can
    /// have, aren't found.
    ///
    /// - Parameter resource: The text. Its values have to be the same on all devices. Numbers are formatted for each language, and not for the region of the
    ///     device. A date needs a format with a fixed calendar and time zone, because it uses those of the device otherwise.
    public init(localized resource: LocalizedStringResource) {
        let bundle = resource.bundle.bundle
        let language = bundle.developmentLocalization
        let translations = bundle.localizations
            .filter { $0 != language && $0 != "Base" && bundle.hasTranslation(of: resource, in: $0) }
            .map { (Self.languageTag($0), resource.localizedString(for: Locale(identifier: $0))) }
            .filter { !$0.1.isEmpty }
        self.init(
            resource.localizedString(for: Locale(identifier: language ?? "")),
            language: language.map(Self.languageTag),
            translations: Dictionary(translations) { first, _ in first },
            isFromCatalog: true
        )
    }

    /// Older projects name their languages in the form `en_GB`.
    private static func languageTag(_ localization: String) -> String {
        localization.replacing("_", with: "-")
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalizedStringResource.BundleDescription {
    fileprivate var bundle: Bundle {
        switch self {
        case .main: .main
        case .forClass(let type): Bundle(for: type)
        case .atURL(let url): Bundle(url: url) ?? .main
        @unknown default: .main
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Bundle {
    /// Whether a text is translated into a language. Without this check, a missing translation would look like one that is the same as the key.
    fileprivate func hasTranslation(of resource: LocalizedStringResource, in localization: String) -> Bool {
        guard let url = url(forResource: localization, withExtension: "lproj"), let bundle = Bundle(url: url) else {
            return false
        }
        return bundle.localizedString(forKey: resource.key, tables: [resource.table.map { .custom($0) } ?? .default]) != nil
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text: ExpressibleByStringInterpolation {
    /// Creates a text without translations.
    public init(stringLiteral value: String) {
        self.init(value)
    }
}
