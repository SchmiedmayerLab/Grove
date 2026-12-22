//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension Locale {
    /// The language to render a multilingual resource in, among its base language and its translation languages (BCP 47 tags).
    ///
    /// An exact tag match wins, then a language sharing the locale's primary language, then the base language.
    /// Among the languages sharing the primary language, the first written in the locale's script wins, else the first
    /// of them; the base language comes first in both.
    package func renderingLanguage(base: String?, translations: [String]) -> String? {
        let offered = (base.map { [$0] } ?? []) + translations
        var exactTags = [identifier(.bcp47)]
        if let code = language.languageCode?.identifier, let region = region?.identifier {
            // zh-HK is written in Traditional Chinese, so it is no exact match for zh-Hans-HK.
            let regionalTag = "\(code)-\(region)"
            if Locale.Language(identifier: regionalTag).script == language.script {
                exactTags.append(regionalTag)
            }
            // Foundation can minimize an ICU identifier such as zh_Hant_TW to zh-TW.
            // Try its script-bearing form if the application offers no exact regional match.
            if let script = language.script?.identifier {
                exactTags.append("\(code)-\(script)-\(region)")
            }
        }
        for tag in exactTags {
            if let match = offered.first(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                return match
            }
        }
        guard let code = language.languageCode?.identifier else {
            return base
        }
        let candidates = offered.filter { $0.primaryLanguageSubtag.caseInsensitiveCompare(code) == .orderedSame }
        // A tag that names no script, such as zh-TW, has the one its language and region are written in.
        return candidates.first { Locale.Language(identifier: $0).script == language.script } ?? candidates.first ?? base
    }
}


extension String {
    /// The primary language subtag of a BCP 47 language tag, e.g. `es` for `es-US`.
    fileprivate var primaryLanguageSubtag: Substring {
        prefix { $0 != "-" && $0 != "_" }
    }
}
