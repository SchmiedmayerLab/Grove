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
    /// let title: TaskDefinition.Text = "Measure your blood pressure"
    /// let translated = TaskDefinition.Text("Measure your blood pressure", language: "en", translations: ["de": "Blutdruck messen"])
    /// ```
    ///
    /// The text and all its translations are stored with the task. Every device chooses one of them when it shows the task.
    /// All devices that register the same revision of a task have to pass the same texts, whatever their language is.
    public struct Text: Hashable, Sendable {
        /// The text that is used if no translation fits better.
        public let text: String
        /// The language of ``text`` as a BCP 47 tag such as `en` or `en-US`, if it is known.
        public let language: String?
        /// The translations of ``text``, by the BCP 47 tag of their language.
        public let translations: [String: String]

        /// Creates a text.
        ///
        /// - Parameters:
        ///   - text: The text that is used if no translation fits better.
        ///   - language: The language of the text as a BCP 47 tag, such as `en` or `en-US`.
        ///   - translations: The translations by the BCP 47 tag of their language.
        public init(_ text: String, language: String? = nil, translations: [String: String] = [:]) {
            self.text = text
            self.language = language
            self.translations = translations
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
            guard !translations.isEmpty else {
                return text
            }
            let available = translations.keys.sorted { $0.isOrderedBefore($1) } + (language.map { [$0] } ?? [])
            for preferred in language == nil ? Array(preferredLanguages.prefix(1)) : preferredLanguages {
                let code = Locale.Language(identifier: preferred).languageCode
                // `Bundle` returns some other language if none of the available ones fits, so it only gets those that do.
                let candidates = available.filter { Locale.Language(identifier: $0).languageCode == code }
                if !candidates.isEmpty, let match = Bundle.preferredLocalizations(from: candidates, forPreferences: [preferred]).first {
                    return translations[match] ?? text
                }
            }
            return text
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
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text: ExpressibleByStringInterpolation {
    /// Creates a text without translations.
    public init(stringLiteral value: String) {
        self.init(value)
    }
}
