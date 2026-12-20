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


/// Grove's own words among the questions follow the language the questions render in, or else the locale of the
/// questionnaire sheet.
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

    @Test(arguments: [
        ("en", "Other", "Follow-Up: Fever"), ("es", "Otro", "Seguimiento: Fever"), (nil, "Sonstiges", "Folgefrage: Fever")
    ])
    func otherAndFollowUpFollowTheLanguageOfTheQuestions(language: String?, other: String, followUp: String) {
        let sheetLocale = Locale(identifier: "de_DE")
        #expect(TaskView.otherChoiceTitle(language: language, sheetLocale: sheetLocale) == other)
        #expect(PageNaming.followUpTitle(for: "Fever", language: language, sheetLocale: sheetLocale) == followUp)
    }
}
