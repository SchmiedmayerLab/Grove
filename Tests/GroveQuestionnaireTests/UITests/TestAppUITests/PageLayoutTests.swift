//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import XCTest
import XCTestExtensions
@_spi(TestingSupport) import XCTGroveQuestionnaire


/// What a page says about itself: what names it, what heads its content, and how far along it is.
///
/// A short name (SDC `shortText`) names the page and nothing else does; everything the author
/// wrote reaches the page, so no page can lose a name it was given. With the progress bar the navigation
/// bar names the page; without it the name heads the content and rises into the bar as the page scrolls, so
/// ``QuestionnaireSheetNavigator/isTitled(_:)`` reads it from either.
final class PageLayoutTests: TestAppUITests, @unchecked Sendable {
    #if os(iOS)
    @MainActor
    func testEditingAfterRotationKeepsTheAnswerAboveTheFooter() throws {
        try XCTSkipUnless(XCUIScreen.screens.count == 1, "This test rotates a single display.")
        let previousOrientation = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = previousOrientation }
        XCUIDevice.shared.orientation = .portrait
        launchAppAndStartExample("Question Kinds", in: .swiftDSL)

        let question = questionnaire.question("website")
        XCTAssertTrue(question.scrollIntoView())
        let editor = question.element.textFields.firstMatch
        let action = questionnaire.primaryAction
        if editor.frame.maxY > action.frame.minY {
            app.swipeUp()
        }
        XCTAssertTrue(editor.waitUntilSettled(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(questionnaire.tap(editor) { editor.hasKeyboardFocus })
        let window = app.windows.firstMatch
        XCTAssertTrue(waitUntil(timeout: 5) { window.frame.height > window.frame.width })
        let portrait = window.frame
        guard try waitForSoftwareKeyboard() else {
            return
        }
        app.typeText("https://example.org")
        // The keyboard hands the text over key by key, and is not done when `typeText` returns.
        XCTAssertTrue(waitUntil(timeout: 10) { editor.holds("https://example.org") })

        XCUIDevice.shared.orientation = .landscapeLeft
        let navigationBar = app.navigationBars.firstMatch
        func editorIsVisible() -> Bool {
            let landscape = window.frame
            return landscape.width > landscape.height && landscape.width > portrait.width && landscape.height < portrait.height
                && keyboard.exists && landscape.intersects(keyboard.frame) && editor.isHittable && editor.frame.minY >= navigationBar.frame.maxY
                && editor.frame.maxY <= min(action.frame.minY, keyboard.frame.minY)
                && window.frame.contains(editor.frame)
        }
        XCTAssertTrue(waitUntil(timeout: 10, editorIsVisible), "The focused answer should remain above the page action.")
        app.typeText("/visit")
        XCTAssertTrue(waitUntil(timeout: 10) { editor.holds("https://example.org/visit") })
        XCTAssertTrue(
            waitUntil(timeout: 5, editorIsVisible),
            "Editor \(editor.frame) should remain between navigation \(navigationBar.frame) and action \(action.frame) while typing."
        )
        questionnaire.dismissKeyboard()
        XCTAssertTrue(waitUntil(timeout: 10) { editor.holds("https://example.org/visit") }, "The answer stays once editing ends.")
    }

    /// In a wide window the questions sit in a readable column, and the margins beside them still scroll the page.
    @MainActor
    func testMarginsBesideTheQuestionsScrollThePage() throws {
        let previousOrientation = XCUIDevice.shared.orientation
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = previousOrientation }
        XCUIDevice.shared.orientation = .landscapeLeft
        launchAppAndStartExample("Question Kinds", in: .swiftDSL)

        let page = questionnaire.navigationBar.frame
        let form = app.collectionViews["GroveQuestionnaireSection"].firstMatch
        XCTAssert(form.waitForExistence(timeout: 5))
        let action = questionnaire.primaryAction.frame
        try XCTSkipUnless(action.minX - page.minX > 40, "Only a wide page has margins beside the questions.")
        // Found by its text: an index names another element once the ones above it have scrolled away.
        let text = app.staticTexts[form.staticTexts.firstMatch.label].firstMatch
        let before = text.frame
        XCTAssertGreaterThan(form.frame.width, action.width + 80, "The form should reach into the margins.")
        XCTAssertGreaterThanOrEqual(before.minX, action.minX, "The questions should line up with the page's action.")

        let margin = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: form.frame.minX + 12, dy: form.frame.midY))
        margin.press(forDuration: 0.05, thenDragTo: margin.withOffset(CGVector(dx: 0, dy: -form.frame.height / 3)))
        XCTAssertTrue(
            waitUntil(timeout: 5) { !text.exists || text.frame.minY < before.minY - 50 },
            "A drag in the margin should scroll the page."
        )
    }
    #endif


    /// A group's short name names the page, and the text it stands for still heads the questions.
    @MainActor
    func testAGroupsShortNameNamesTheBar() {
        startPageShapes(upTo: "morning-note")

        XCTAssert(questionnaire.waitUntilTitled("Mornings"))
        #if os(iOS)
        XCTAssert(waitUntil(timeout: 10) { questionnaire.navigationBarShows("Page Titles") })
        #endif
        XCTAssert(questionnaire.showsText("Everything you do before you leave the house"))
        XCTAssertFalse(questionnaire.isTitled("Everything you do before you leave the house"))
        XCTAssertFalse(questionnaire.sectionIntro.exists)
    }


    /// With no short name anywhere on the page, the instrument's own name is what names it.
    @MainActor
    func testWithoutAShortNameTheInstrumentNamesTheBar() {
        startPageShapes(upTo: "evening-note")

        XCTAssert(questionnaire.waitUntilTitled("Page Titles"))
        XCTAssert(questionnaire.showsText("Evening wind-down"))
        XCTAssertFalse(questionnaire.isTitled("Evening wind-down"))
    }


    /// A page's name has to describe everything under it, so two groups head themselves
    /// on the page and the section's short name names it.
    ///
    /// The section's own text is a prompt rather than a name, and a prompt stops meaning anything
    /// the moment a bar cuts it — it heads the content, in full.
    @MainActor
    func testEachGroupSharingAPageHeadsItself() {
        startPageShapes(upTo: "weekday-note")

        XCTAssert(questionnaire.waitUntilTitled("Your Week"))
        XCTAssert(questionnaire.showsText("Weekdays"))
        XCTAssert(questionnaire.showsText("Weekends"))
        XCTAssert(waitForSectionIntro { $0 == "How would you describe a normal week for you?" })
        XCTAssertFalse(questionnaire.isTitled("How would you describe a normal week for you?"))
    }


    /// A group the author named only by its short name is headed by that name.
    ///
    /// It shares its page, so the bar is not carrying it; without this the name the author wrote
    /// would appear nowhere at all.
    @MainActor
    func testAGroupNamedOnlyByItsShortNameStillHeadsItsQuestions() {
        startPageShapes(upTo: "daytime-note")

        XCTAssert(questionnaire.showsText("Daytime"))
        XCTAssert(questionnaire.showsText("Sleep"))
        XCTAssert(questionnaire.waitUntilTitled("Page Titles"))
    }


    /// A short name that is the group's title, word for word: the bar names the page, and the page does not
    /// say it again.
    @MainActor
    func testAShortNameIdenticalToTheTitleIsNotRepeatedOnThePage() {
        startPageShapes(upTo: "check-in-note")

        XCTAssert(questionnaire.waitUntilTitled("Check-In"))
        XCTAssertEqual(questionnaire.visibleText.count { $0 == "Check-In" }, 0)
    }


    /// A page with nothing named on it carries the instrument's name and no headings at all.
    @MainActor
    func testAPageWithNothingNamedOnIt() {
        startPageShapes(upTo: "unnamed-note")

        XCTAssert(questionnaire.waitUntilTitled("Page Titles"))
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.sectionIntro.exists })
    }


    /// FHIR nests groups arbitrarily, and a name at any depth reaches the page.
    ///
    /// The enclosing group heads the questions once, where they begin, rather than again above
    /// every group nested inside it.
    @MainActor
    func testAGroupInsideAGroupHeadsThePageTogetherWithIt() {
        startPageShapes(upTo: "people-note")

        XCTAssert(questionnaire.showsText("Your Household"))
        XCTAssert(questionnaire.showsText("People"))
        XCTAssert(questionnaire.showsText("Pets"))
        XCTAssertEqual(questionnaire.visibleText.count { $0 == "Your Household" }, 1)
    }


    /// The section's text captions the questions from above the first of them.
    ///
    /// That the caption is a light line outside the card rather than a card of its own is a
    /// matter of colour and weight, which the captured screenshots show and this cannot: a
    /// header and a card are the same cell, inset the same way, to an accessibility tree.
    @MainActor
    func testTheSectionsTextCaptionsTheQuestionsBelowIt() {
        launchAppAndStartExample("Sleep Check-In", in: .swiftDSL)
        XCTAssert(questionnaire.question("sleep-trouble").waitUntilAsked())

        XCTAssert(waitForSectionIntro { $0 == "Your Week" })
        XCTAssert(questionnaire.sectionIntro.frame.maxY <= questionnaire.question("intro").element.frame.minY)
    }


    /// FHIR that authors no `shortText` names every page after the instrument, and puts each
    /// group's text on the page it heads.
    @MainActor
    func testFHIRWithoutShortTextKeepsTheInstrumentInTheBar() {
        launchAppAndStartFHIRExample("Form Example")

        // the first page holds only the questionnaire's opening note, and has no group of its own
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssertFalse(questionnaire.sectionIntro.exists)
        // "Do you like ice cream?"
        questionnaire.advance(toQuestion: "b5098d46-9e1b-45e2-9082-22ed3a9b821c")

        XCTAssert(waitForSectionIntro { $0 == "Let's talk about ice cream." })
        XCTAssert(questionnaire.waitUntilTitled("Form Example"))
    }


    /// A group's text is as often the stem its questions hang off as it is a name, and the stem
    /// has to stay on the page in full or the questions below it stop making sense.
    @MainActor
    func testALongGroupTextHeadsTheContentRatherThanTheBar() {
        launchAppAndStartFHIRExample("Generalized Anxiety Disorder - 7")

        XCTAssert(waitForSectionIntro { $0.hasPrefix("How often have you been bothered") })
        XCTAssertFalse(questionnaire.isTitled(questionnaire.sectionIntro.label))
        XCTAssert(questionnaire.waitUntilTitled("Generalized Anxiety Disorder - 7"))
    }


    /// Progress is off unless the questionnaire asks for it, and it numbers each question where
    /// it is asked rather than counting the participant's way through from the foot of the page.
    @MainActor
    func testQuestionProgress() {
        launchAppAndStartExample("Patient Health Questionnaire-9", in: .modelValues)
        XCTAssert(questionnaire.question("H1/T1/Q1").waitUntilAsked())

        XCTAssertEqual(questionnaire.question("H1/T1/Q1").progressIndicator.label, "Question 1 of 9")
        XCTAssertEqual(questionnaire.question("H1/T1/Q9").progressIndicator.label, "Question 9 of 9")
        // the number belongs to the question, so answering it does not renumber the page
        questionnaire.question("H1/T1/Q1").select("Not at all")
        XCTAssertEqual(questionnaire.question("H1/T1/Q1").progressIndicator.label, "Question 1 of 9")
    }


    @MainActor
    func testQuestionProgressIsAbsentUnlessAskedFor() {
        launchAppAndStartExample("GAD-7 Anxiety", in: .modelValues)
        XCTAssert(questionnaire.question("q1").waitUntilAsked())
        XCTAssertFalse(questionnaire.progressIndicator.exists)
    }


    /// Opens the example that holds one page per naming shape, and walks forward to the page
    /// that asks `linkId`.
    ///
    /// Every page of it asks instructions only, so walking forward needs no answers.
    @MainActor
    private func startPageShapes(upTo linkId: String) {
        let pages = ["morning-note", "evening-note", "weekday-note", "daytime-note", "check-in-note", "unnamed-note", "people-note"]
        launchAppAndStartExample("Page Titles", in: .modelValues, titled: "Mornings")
        let walk = pages.prefix(while: { $0 != linkId })
        for (page, next) in zip(walk, walk.dropFirst() + [linkId]) {
            XCTAssert(questionnaire.question(page).waitUntilAsked())
            questionnaire.advance(toQuestion: next)
        }
        XCTAssert(questionnaire.question(linkId).waitUntilAsked())
    }

    /// The bar under the navigation bar counts questions and page turns alike: it grows with each answer,
    /// questions an answer rules out leave the count, turning the page is a step, and the completion page has none.
    @MainActor
    func testTheProgressBarFillsAsTheQuestionsAreAnswered() throws {
        launchAppAndStartExample("Sleep Check-In", in: .swiftDSL)
        XCTAssert(questionnaire.question("sleep-trouble").waitUntilAsked())
        XCTAssert(questionnaire.waitUntilProgress(0))

        // One of nine possible questions and a page turn; the answer rules out the four about recent nights.
        questionnaire.question("sleep-trouble").answer(false)
        XCTAssert(questionnaire.waitUntilProgress(1 / 6))
        questionnaire.question("slept-well").enterText("A dark room")
        XCTAssert(questionnaire.waitUntilProgress(2 / 6))
        questionnaire.advance(toQuestion: "evening-drink")
        XCTAssert(questionnaire.waitUntilProgress(0.5))

        questionnaire.question("evening-drink").select("Nothing")
        XCTAssert(questionnaire.waitUntilProgress(0.8))
        questionnaire.question("screen-minutes").enterNumber(20)
        XCTAssert(questionnaire.waitUntilProgress(1))
        questionnaire.submit()
        XCTAssert(questionnaire.waitUntilAtCompletionPage())
        XCTAssert(waitUntil(timeout: 3) { !questionnaire.progressBar.exists })
    }


    /// A question that takes several answers says so under its title; one that takes a single answer says nothing.
    @MainActor
    func testAQuestionWithSeveralAnswersSaysSo() {
        launchAppAndStartExample("Heart Check-In", in: .swiftDSL)
        XCTAssert(questionnaire.question("symptoms").waitUntilAsked())

        let hint = questionnaire.question("symptoms").element.staticTexts["SelectionHint"]
        XCTAssert(hint.exists)
        XCTAssertEqual(hint.label, "Select all that apply")
        XCTAssertFalse(questionnaire.question("energy").element.staticTexts["SelectionHint"].exists)
    }
}
