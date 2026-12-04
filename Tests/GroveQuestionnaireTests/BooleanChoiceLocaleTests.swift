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


/// The Yes and No choices follow the locale of the questionnaire sheet.
@Suite
@MainActor
struct BooleanChoiceLocaleTests {
    @Test(arguments: [("en", "Yes", "No"), ("de", "Ja", "Nein"), ("es", "Sí", "No")])
    func choicesFollowTheSheetLocale(locale: String, yesTitle: String, noTitle: String) {
        #expect(TaskView.booleanChoiceTitle(true, locale: Locale(identifier: locale)) == yesTitle)
        #expect(TaskView.booleanChoiceTitle(false, locale: Locale(identifier: locale)) == noTitle)
    }
}
