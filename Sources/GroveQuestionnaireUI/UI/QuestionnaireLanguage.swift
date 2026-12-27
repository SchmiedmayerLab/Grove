//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveLocalization
import SwiftUI


extension EnvironmentValues {
    /// The language the questionnaire renders in, selected once for the whole sheet from its locale.
    @Entry var questionnaireLanguage: String?
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalizedStringResource {
    /// The string in the language the questions render in, for a word of Grove's own that stands among them.
    ///
    /// That is not always the sheet's: a questionnaire that doesn't offer the sheet's language renders in its base
    /// language. Without a rendering language, the string follows the sheet, which may differ from the process locale.
    func localizedString(inQuestionnaireLanguage language: String?, sheetLocale: Locale) -> String {
        localizedString(for: language.map { Locale(identifier: $0) } ?? sheetLocale)
    }
}
