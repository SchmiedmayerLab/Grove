//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaireUI
import Testing


/// The Yes and No choices follow the language the questions render in, or else the locale of the questionnaire sheet.
@Suite
@MainActor
struct BooleanChoiceLocaleTests {
    @Test(arguments: [("en", "Yes", "No"), ("de", "Ja", "Nein"), ("es", "Sí", "No")])
    func choicesFollowTheSheetLocale(locale: String, yesTitle: String, noTitle: String) {
        let sheetLocale = Locale(identifier: locale)
        #expect(TaskView.booleanChoiceTitle(true, language: nil, sheetLocale: sheetLocale) == yesTitle)
        #expect(TaskView.booleanChoiceTitle(false, language: nil, sheetLocale: sheetLocale) == noTitle)
    }

    /// An English-only questionnaire renders its questions in English in a German sheet.
    @Test(arguments: [("en", "Yes", "No"), ("en-US", "Yes", "No"), ("es", "Sí", "No")])
    func choicesFollowTheLanguageOfTheQuestions(language: String, yesTitle: String, noTitle: String) {
        let sheetLocale = Locale(identifier: "de_DE")
        #expect(TaskView.booleanChoiceTitle(true, language: language, sheetLocale: sheetLocale) == yesTitle)
        #expect(TaskView.booleanChoiceTitle(false, language: language, sheetLocale: sheetLocale) == noTitle)
    }
}
