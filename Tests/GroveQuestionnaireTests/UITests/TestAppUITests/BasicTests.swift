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


final class BasicTests: TestAppUITests, @unchecked Sendable {
    /// One run end to end, driven through the raw identifiers rather than through the navigator.
    ///
    /// It is the contract test for the identifiers ``QuestionnaireSheetNavigator`` is built on:
    /// if this one breaks, everything written against the helper breaks with it.
    @MainActor
    func testGroveQuestionnaire() {
        launchApp()
        XCTAssert(app.staticTexts["Authoring"].exists)
        XCTAssert(app.staticTexts["Completed, 0"].exists)

        open(.fhir)
        startFHIRExample("Glasgow Coma Score")

        // An option is one element, labelled with its title and its selection state: the row
        // ignores its own children so that VoiceOver reads "Confused, Not Selected" and not
        // the checkmark beside it.
        for (task, title) in [("1.1", "Confused"), ("1.2", "Obeys commands"), ("1.3", "Eye opening to verbal command")] {
            let buttons = app.otherElements["Task:\(task)"].buttons
            XCTAssert(tap(buttons["Option: \(title), Not Selected"]) { buttons["Option: \(title), Selected"].exists })
        }

        let primaryAction = app.buttons.matching(identifier: "PrimaryAction").allElementsBoundByIndex.last
        XCTAssertEqual(primaryAction?.label, "Submit")
        XCTAssertEqual(primaryAction?.value as? String, "Ready")
        // this example asks for no completion page, so submitting hands the answers straight over
        questionnaire.submit()
        XCTAssert(questionnaire.waitUntilDismissed())

        assertResponseWasCollected(from: "Glasgow Coma Score")
    }


    /// The same run, said through ``QuestionnaireSheetNavigator``.
    @MainActor
    func testTheSameRunThroughTheNavigator() {
        launchAppAndStartFHIRExample("Glasgow Coma Score")

        XCTAssert(questionnaire.question("1.1").waitUntilAsked())
        questionnaire.question("1.1").select("Confused")
        questionnaire.question("1.2").select("Obeys commands")
        questionnaire.question("1.3").select("Eye opening to verbal command")
        XCTAssert(questionnaire.question("1.3").isSelected("Eye opening to verbal command"))

        // No completion page here, so submitting hands the answers straight to the app; the page
        // itself is exercised by the Completion Flow examples, which ask for one.
        XCTAssertEqual(questionnaire.offeredAction, .submit)
        questionnaire.submit()
        XCTAssert(questionnaire.waitUntilDismissed())

        assertResponseWasCollected(from: "Glasgow Coma Score")
    }


    /// Looking for something a page does not have leaves the page as it was.
    ///
    /// A scan walks a page to its foot and back, and dragging a page that has nowhere left to go
    /// is the sheet's own dismissal gesture — so a search that comes up empty must not be what
    /// ends the run.
    @MainActor
    func testScanningForSomethingThePageDoesNotHave() {
        launchAppAndStartExample("Patient Health Questionnaire-9", in: .modelValues)
        XCTAssert(questionnaire.question("H1/T1/Q1").waitUntilAsked())

        XCTAssertFalse(questionnaire.showsText("Nothing on this page"))
        XCTAssert(questionnaire.section.exists)
        XCTAssert(questionnaire.question("H1/T1/Q1").element.exists)
    }


    /// Nothing on the Glasgow Coma Score is required, so the page is ready before it is answered.
    @MainActor
    func testOptionalQuestionsNeverBlockAPage() {
        launchAppAndStartFHIRExample("Glasgow Coma Score")

        XCTAssert(questionnaire.question("1.1").waitUntilAsked())
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssertFalse(questionnaire.question("1.1").isMarkedAsBlocking)

        // and tapping through leaves the unanswered questions unanswered rather than objecting
        questionnaire.advance()
        XCTAssert(questionnaire.waitUntilDismissed())
    }


    @MainActor
    func testSimpleNumberEntry() throws {
        // tapped through by hand, so a catalog row is still reached the way a person reaches it
        launchApp()
        open(.modelValues)
        startExample("Simple Number Entry")
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))

        try questionnaire.question("t0").enterNumber(5)
        XCTAssertFalse(questionnaire.isReadyToAdvance)
        try questionnaire.question("t1").enterNumber(7)
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssertEqual(questionnaire.question("t0").fieldValue, "5")
        XCTAssertEqual(questionnaire.question("t1").fieldValue, "7")
    }


    /// The sheet does not have to own its responses: answered once, the same object reopens with the answer in place.
    @MainActor
    func testExistingResponsesObject() {
        // tapped through by hand, so a renderer page is still reached the way a person reaches it
        launchApp()
        open(.existingResponses)

        let answerButton = app.buttons["AnswerQuestionnaire"]
        let reopenButton = app.buttons["ReopenQuestionnaire"]
        XCTAssert(waitUntil(timeout: 10) { answerButton.isHittable })
        XCTAssert(answerButton.isEnabled)
        XCTAssert(reopenButton.exists)
        XCTAssertFalse(reopenButton.isEnabled)

        questionnaire.tap(answerButton) { questionnaire.isPresented }
        XCTAssert(questionnaire.question("flavour").waitUntilAsked())
        XCTAssertFalse(questionnaire.question("flavour").isSelected("Strawberry"))
        XCTAssertFalse(questionnaire.question("flavour").isSelected("Mango"))

        questionnaire.question("flavour").select("Mango")
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssertTrue(questionnaire.question("flavour").isSelected("Mango"))
        XCTAssertFalse(questionnaire.question("flavour").isSelected("Strawberry"))

        // this example turns the completion page off, so the primary action hands the answers straight back
        XCTAssertEqual(questionnaire.offeredAction, .submit)
        questionnaire.submit()
        XCTAssert(questionnaire.waitUntilDismissed())
        XCTAssertFalse(questionnaire.isAtCompletionPage)

        // the answers outlived the sheet, so the page can show them and hand them back to a second one
        XCTAssert(waitUntil(timeout: 10) { app.staticTexts["Held Answers"].exists })
        // a labelled row reads as one element, so the answer is part of what it says rather than a text of its own
        let heldFlavour = app.descendants(matching: .any).matching(identifier: "HeldAnswer:flavour").firstMatch
        XCTAssert(waitUntil(timeout: 10) { (try? heldFlavour.snapshot())?.label.contains("Mango") == true })
        XCTAssert(waitUntil(timeout: 10) { reopenButton.exists && reopenButton.isEnabled })
        XCTAssert(answerButton.isEnabled)
        questionnaire.tap(reopenButton) { questionnaire.isPresented }

        XCTAssert(questionnaire.question("flavour").waitUntilAsked())
        XCTAssertTrue(questionnaire.question("flavour").isSelected("Mango"))
        XCTAssertFalse(questionnaire.question("flavour").isSelected("Strawberry"))
        // reopened for review rather than for handing off, so the last button says so
        XCTAssertEqual(questionnaire.offeredAction, .done)
    }

    /// The keyboard goes the way a form lets it go: moving between fields keeps it, a tap beside them lets it go.
    @MainActor
    func testATapBesideTheFieldsDismissesTheKeyboard() throws {
        launchAppAndStartExample("Simple Number Entry", in: .modelValues)
        let first = questionnaire.question("t0").element.textFields.firstMatch
        XCTAssert(waitUntil(timeout: 10) { first.exists })
        XCTAssert(questionnaire.tap(first) { first.hasKeyboardFocus })
        guard waitUntil(timeout: 3, { app.keyboards.firstMatch.exists }) else {
            throw XCTSkip("A hardware keyboard is attached; there is no keyboard to dismiss.")
        }

        let second = questionnaire.question("t1").element.textFields.firstMatch
        XCTAssert(questionnaire.perform(
            "Tap the second field",
            until: { second.hasKeyboardFocus },
            repeatingIf: { first.hasKeyboardFocus && app.keyboards.firstMatch.exists },
            second.tap
        ))
        XCTAssert(app.keyboards.firstMatch.exists, "moving to the next field keeps the keyboard")

        // The form's margin beside the first card: above the keyboard, and on no field.
        XCTAssert(questionnaire.perform("Tap beside the fields", until: { !app.keyboards.firstMatch.exists }) {
            questionnaire.section.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.25)).tap()
        }, "a tap beside the fields lets it go")
    }

    /// A number's row leads into its field: a tap on the unit beside the field types into it, from another field too.
    @MainActor
    func testATapOnTheUnitTypesIntoTheNumberField() throws {
        launchAppAndStartExample("Simple Number Entry", in: .modelValues)
        let integerField = questionnaire.question("t0").element.textFields.firstMatch
        let decimalField = questionnaire.question("t1").element.textFields.firstMatch
        XCTAssert(waitUntil(timeout: 10) { decimalField.exists })
        // The unit is drawn just past the field's trailing edge, and is hidden from accessibility.
        let unit = decimalField.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 16, dy: 0))

        XCTAssert(questionnaire.tap(integerField) { integerField.hasKeyboardFocus })
        guard waitUntil(timeout: 3, { app.keyboards.firstMatch.exists }) else {
            throw XCTSkip("A hardware keyboard is attached; there is no keyboard to watch.")
        }
        XCTAssert(questionnaire.perform(
            "Tap the unit",
            until: { decimalField.hasKeyboardFocus },
            repeatingIf: { integerField.hasKeyboardFocus && app.keyboards.firstMatch.exists },
            unit.tap
        ), "the tap moves the keyboard over from another field")
        XCTAssert(app.keyboards.firstMatch.exists, "and keeps it up on the way")
        unit.tap()
        XCTAssert(decimalField.hasKeyboardFocus, "a tap on the focused field's unit keeps the field focused")
        XCTAssert(app.keyboards.firstMatch.exists, "and keeps the keyboard")

        questionnaire.dismissKeyboard()
        XCTAssert(waitUntil(timeout: 3) { !app.keyboards.firstMatch.exists })
        XCTAssert(questionnaire.perform("Tap the unit", until: { app.keyboards.firstMatch.exists }, unit.tap), "a tap on the unit brings the keyboard back")
        XCTAssert(waitUntil(timeout: 3) { decimalField.hasKeyboardFocus }, "for the field beside it")
        app.typeText("7")
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("t1").fieldValue == "7" })
    }
}
