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


/// The one button floating over the foot of a section page: where it sits, what it says, and what
/// it does when the page is not answered yet.
final class PrimaryActionTests: TestAppUITests, @unchecked Sendable {
    @MainActor
    func testTheButtonNamesTheStepItTakes() {
        launchAppAndStartExample("Cross-Section Condition", in: .modelValues)
        XCTAssert(questionnaire.question("ice-cream").waitUntilAsked())

        // more pages to come, and nothing answered yet
        XCTAssertEqual(questionnaire.offeredAction, .continue)
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        // the button stays enabled while the page is unfinished, because it is what explains why
        XCTAssert(questionnaire.primaryAction.isEnabled)

        questionnaire.question("ice-cream").answer(false)
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssertEqual(questionnaire.offeredAction, .continue)

        // answering "No" empties the middle page, so the next one is the last
        questionnaire.advance()
        XCTAssert(waitUntil(timeout: 10) { app.staticTexts["All Done!"].exists })
        XCTAssert(questionnaire.waitUntilOffering(.submit))
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
    }


    /// The button floats over the page rather than ending it: it is within reach from the start,
    /// and the questions scroll underneath it while it stays where it is.
    @MainActor
    func testTheButtonFloatsOverThePage() {
        launchAppAndStartExample("Patient Health Questionnaire-9", in: .modelValues)
        XCTAssert(questionnaire.question("H1/T1/Q1").waitUntilAsked())

        let button = questionnaire.primaryAction
        XCTAssert(button.isHittable)
        let restingFrame = button.frame
        XCTAssertGreaterThan(restingFrame.minY, questionnaire.question("H1/T1/Q1").element.frame.maxY)

        let seen = questionnaire.visibleText
        questionnaire.scrollDown()
        XCTAssert(waitUntil(timeout: 10) { questionnaire.visibleText != seen })
        XCTAssertEqual(button.frame, restingFrame)
    }


    /// The button stays at the foot of the screen while the keyboard is up, under it: riding on the keyboard, it read as
    /// the end of the page while questions still waited below the field.
    @MainActor
    func testTheButtonStaysUnderTheKeyboard() throws {
        launchAppAndStartExample("Simple Number Entry", in: .modelValues)
        let field = questionnaire.question("t0").element.textFields.firstMatch
        XCTAssert(waitUntil(timeout: 10) { field.exists })
        let button = questionnaire.primaryAction
        let restingFrame = button.frame

        XCTAssert(questionnaire.tap(field) { field.hasKeyboardFocus })
        let keyboard = app.keyboards.firstMatch
        let screenBottom = app.windows.firstMatch.frame.maxY
        // With a hardware keyboard attached, the software one is parked below the screen.
        guard waitUntil(timeout: 3, { keyboard.exists && keyboard.frame.minY < screenBottom }) else {
            throw XCTSkip("A hardware keyboard is attached; there is no keyboard to cover the button.")
        }
        XCTAssert(waitUntil(timeout: 3) { keyboard.frame.minY < restingFrame.minY }, "the keyboard covers the button")
        XCTAssertEqual(button.frame, restingFrame, "which stays where it was")
        XCTAssert(waitUntil(timeout: 3) { questionnaire.question("t1").element.isHittable }, "the next question shows above the keyboard")

        questionnaire.dismissKeyboard()
        XCTAssert(waitUntil(timeout: 3) { button.isHittable })
    }


    /// A consumer editing a record it can reopen asks for `Done`; the completion page's button always reads that way.
    @MainActor
    func testDoneReplacesSubmitWhenNothingIsHandedOff() {
        launchAppAndStartExample("Completion Page, Done", in: .completionFlow, titled: "Reopenable Survey")

        XCTAssertEqual(questionnaire.offeredAction, .done)
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        questionnaire.question("flavour").select("Strawberry")
        questionnaire.submit()

        XCTAssert(questionnaire.waitUntilAtCompletionPage())
        XCTAssert(questionnaire.waitUntilOffering(.done))
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        // the completion page is the hand-off, so it offers no way back and no way out
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.closeButton.isHittable })
        questionnaire.finish()

        XCTAssert(questionnaire.waitUntilDismissed())
        assertResponseWasCollected(from: "Completion Page, Done")
    }


    @MainActor
    func testSubmittingWithoutACompletionPage() {
        launchAppAndStartExample("No Completion Page", in: .completionFlow, titled: "Reopenable Survey")

        questionnaire.question("flavour").select("Mango")
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssertEqual(questionnaire.offeredAction, .submit)
        questionnaire.submit()

        // the responses go straight to the consumer, with no page in between
        XCTAssert(questionnaire.waitUntilDismissed())
        XCTAssertFalse(questionnaire.isAtCompletionPage)
        assertResponseWasCollected(from: "No Completion Page")
    }


    /// Tapping the button on an unanswered page answers the tap: it marks everything that blocks
    /// the page, and brings the first of it back into view.
    @MainActor
    func testAnIncompletePageMarksEveryQuestionThatBlocksIt() {
        launchAppAndStartExample("GAD-7 Anxiety", in: .modelValues)
        XCTAssert(questionnaire.question("q1").waitUntilAsked())
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        XCTAssertFalse(questionnaire.question("q1").isMarkedAsBlocking)

        // scroll the blocking questions out of sight, so the tap has somewhere to bring them back from
        questionnaire.scrollDown()
        questionnaire.scrollDown()
        XCTAssertFalse(questionnaire.question("q1").option("Not at all").isHittable)

        questionnaire.tapPrimaryAction()
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("q1").option("Not at all").isHittable })
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("q1").blockingMark.exists })
        // every question that blocks is marked, not only the one that was scrolled to
        XCTAssert(questionnaire.question("q2").isMarkedAsBlocking)
        XCTAssertFalse(questionnaire.isAtCompletionPage)

        // answering clears that question's mark, and leaves the rest of them alone
        questionnaire.question("q1").select("Not at all")
        XCTAssert(waitUntil(timeout: 5) { !questionnaire.question("q1").blockingMark.exists })
        XCTAssert(questionnaire.question("q2").isMarkedAsBlocking)

        for question in ["q2", "q3", "q4", "q5", "q6", "q7"] {
            questionnaire.question(question).select("Not at all")
        }
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        questionnaire.submit()
        XCTAssert(questionnaire.waitUntilDismissed())
    }


    /// The marks belong to the page that earned them; the next one starts clean.
    @MainActor
    func testMovingOnClearsTheMarks() {
        launchAppAndStartExample("Cross-Section Condition", in: .modelValues)
        XCTAssert(questionnaire.question("ice-cream").waitUntilAsked())

        questionnaire.tapPrimaryAction()
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("ice-cream").blockingMark.exists })
        questionnaire.question("ice-cream").answer(true)
        XCTAssert(waitUntil(timeout: 5) { !questionnaire.question("ice-cream").blockingMark.exists })
        questionnaire.advance()

        XCTAssert(questionnaire.question("ice-cream-flavor").waitUntilAsked())
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        XCTAssertFalse(questionnaire.question("ice-cream-flavor").isMarkedAsBlocking)
        questionnaire.tapPrimaryAction()
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("ice-cream-flavor").blockingMark.exists })
    }
}
