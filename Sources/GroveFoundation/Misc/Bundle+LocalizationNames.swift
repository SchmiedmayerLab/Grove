//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Algorithms
package import Foundation


@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension Bundle {
    /// Selects the names that fit the first supported language, like `Bundle.preferredLocalizations(from:forPreferences:)` on Apple platforms.
    ///
    /// If none of the languages is supported, English is used, else the first name.
    package static func localizationNames(_ names: [String], for languages: some Collection<Locale.Language>) -> [String] {
        let available = names.map { (name: $0, language: Locale.Language(identifier: $0)) }
        for language in languages.map({ Locale.Language(identifier: $0.minimalIdentifier) }) + [Locale.Language(identifier: "en-US")] {
            // e.g. en-AU, en-GB, en-001, en, root; the root language is its own parent
            let ancestors = sequence(first: language) { $0.parent == $0 ? nil : $0.parent }
            let matches = ancestors.flatMap { ancestor in
                // pt and pt-BR are equivalent, so if a bundle has both, only the exact one is used.
                // There can be several names for one language, e.g. en-GB and en_GB, if the Info.plist and the folders differ.
                let equivalent = available.filter { $0.language.isEquivalent(to: ancestor) }
                let exact = equivalent.filter { $0.language == ancestor }
                return (exact.isEmpty ? equivalent : exact).map(\.name)
            }
            if !matches.isEmpty {
                return Array(matches.uniqued())
            }
            // e.g. fr-CA for fr
            if let other = available.first(where: { $0.language.languageCode == language.languageCode && $0.language.script == language.script }) {
                return [other.name]
            }
        }
        return Array(names.prefix(1))
    }
    
    
    /// The names of the bundle's localizations that fit the first supported language, best match first.
    ///
    /// The names are written like the bundle's `.lproj` folders, e.g. `pt-BR` or `en_GB`, so they can be used to find files.
    /// A language's `minimalIdentifier` can't: it is `pt` for `pt-BR`, and `zh` for `zh-Hans`.
    package func localizationNames(for languages: some Collection<Locale.Language>) -> [String] {
        #if canImport(Darwin)
        Bundle.preferredLocalizations(from: localizations, forPreferences: languages.map(\.minimalIdentifier))
        #else
        // Foundation on Linux doesn't compare languages: it returns the first localization, whatever the preferences are.
        Self.localizationNames(localizations, for: languages)
        #endif
    }
}
