//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import XCTest
import XCTestExtensions


/// Covers the parts of the chat that only exist as behaviour: what the composer does mid-answer, what fills an
/// empty conversation, how a failure is reported, and where a message's actions live.
@MainActor
final class ChatInteractionUITests: XCTestCase {
    override func setUp() async throws {
        try super.setUpWithError()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--testMode"]
        XCTAssert(app.launchAndWait(for: app.textFields["Message Input Textfield"]), "The chat did not come up after launch.")
    }

    func testEmptyStateAppearsForAFreshChat() throws {
        let app = XCUIApplication()

        XCTAssert(app.staticTexts["Assistant Message!"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.staticTexts["Ask Me Anything"].exists, "A conversation with messages should not show a placeholder.")

        app.buttons["New Chat"].tap()

        XCTAssert(app.staticTexts["Ask Me Anything"].waitForExistence(timeout: 2), "An empty chat should show its placeholder.")
        XCTAssert(app.staticTexts["Assistant Message!"].waitForNonExistence(timeout: 2))
    }

    func testTheComposerStopsAndLocksWhileAnswering() throws {
        let app = XCUIApplication()

        try app.textFields["Message Input Textfield"].enter(value: "Hello there", options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()

        let stopButton = app.buttons["Stop Generating"]
        XCTAssert(stopButton.waitForExistence(timeout: 3), "The send button should become a stop button while answering.")
        XCTAssertFalse(app.buttons["Send Message"].exists, "A second message must not be sendable mid-answer.")

        stopButton.tap()

        XCTAssert(stopButton.waitForNonExistence(timeout: 3), "Stopping should hand the composer back.")
        XCTAssert(app.otherElements["Typing Indicator"].waitForNonExistence(timeout: 3))
    }

    func testAMessageWrittenMidAnswerWaitsForTheAnswer() throws {
        let app = XCUIApplication()

        try app.textFields["Message Input Textfield"].enter(value: "Answer slowly", options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()
        XCTAssert(app.buttons["Stop Generating"].waitForExistence(timeout: 3))

        // The field stays open while the answer arrives; what is written goes once the answer is in.
        // It asks for a slow answer too, so that answer is still arriving when the test looks for it: XCTest notices the
        // queue go up to a second late, and each wait checks only a second in, which can outlast a quick answer.
        let followUp = "And answer this one slowly too"
        try app.textFields["Message Input Textfield"].enter(value: followUp, options: [.disableKeyboardDismiss])
        let queueButton = app.buttons["Queue Message"]
        XCTAssert(queueButton.waitForExistence(timeout: 2), "Mid-answer the send button queues the message.")
        queueButton.tap()
        let queuedMessage = app.descendants(matching: .any)["Queued Message"]
        XCTAssert(queuedMessage.waitForExistence(timeout: 2), "The queued message waits above the field.")
        XCTAssert(app.buttons["Stop Generating"].exists, "The answer in flight goes on while a message waits.")

        XCTAssert(queuedMessage.waitForNonExistence(timeout: 40), "The queued message goes once the answer is in.")
        XCTAssert(app.staticTexts[followUp].waitForExistence(timeout: 3), "The queued message is in the conversation.")
        XCTAssert(app.buttons["Stop Generating"].waitForExistence(timeout: 3), "The queued message gets an answer of its own.")
    }

    func testWhatIsTypedWhileSendingStartsTheNextMessage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--testMode", "--tapWhileTyping"]
        let textField = app.textFields["Message Input Textfield"]
        XCTAssert(app.launchAndWait(for: textField), "The chat did not come up after launch.")
        let emptyValue = textField.value as? String

        textField.tap()
        // The test app taps Send at the exclamation mark. Digits, as autocorrection leaves them alone.
        textField.typeText("Answer slowly!0123456789")
        XCTAssert(app.staticTexts["Answer slowly!"].waitForExistence(timeout: 3))
        XCTAssertEqual(textField.value as? String, "0123456789", "Only what was typed after tapping Send is left in the field.")

        let queueButton = app.buttons["Queue Message"]
        XCTAssert(queueButton.waitForExistence(timeout: 3), "What is left in the field can be sent.")
        queueButton.tap()
        XCTAssert(app.descendants(matching: .any)["Queued Message"].waitForExistence(timeout: 3))
        XCTAssertEqual(textField.value as? String, emptyValue, "Queueing a message empties the field.")

        // Fails unless the field still has the keyboard.
        textField.typeText("Done")
        XCTAssertEqual(textField.value as? String, "Done")
    }

    func testAConfirmedCompositionLeavesTheFieldWhenSent() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--testMode", "--composeOnFocus"]
        let textField = app.textFields["Message Input Textfield"]
        XCTAssert(app.launchAndWait(for: textField), "The chat did not come up after launch.")
        let emptyValue = textField.value as? String

        textField.tap()
        let entered = expectation(for: NSPredicate(format: "value == %@", "にほん"), evaluatedWith: textField)
        wait(for: [entered], timeout: 5)
        // Long after the word was confirmed: nothing is being typed when the message goes.
        sleep(2)
        app.buttons["Send Message"].tap()
        XCTAssert(app.staticTexts["にほん"].waitForExistence(timeout: 3))
        XCTAssertEqual(textField.value as? String, emptyValue, "Sending a message empties the field.")
    }

    func testAQueuedMessageIsTakenBackInFrontOfWhatIsBeingTyped() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--testMode", "--tapWhileTyping"]
        let textField = app.textFields["Message Input Textfield"]
        XCTAssert(app.launchAndWait(for: textField), "The chat did not come up after launch.")

        try textField.enter(value: "Answer slowly", options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()
        XCTAssert(app.buttons["Stop Generating"].waitForExistence(timeout: 3))
        try textField.enter(value: "Queued", options: [.disableKeyboardDismiss])
        app.buttons["Queue Message"].tap()
        XCTAssert(app.descendants(matching: .any)["Queued Message"].waitForExistence(timeout: 3))

        // The test app taps Edit at the question mark.
        textField.typeText("Draft?0123456789")
        XCTAssert(app.descendants(matching: .any)["Queued Message"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(textField.value as? String, "Queued\nDraft?0123456789")
    }

    func testSeveralQueuedMessagesStackAndFanOut() throws {
        let app = XCUIApplication()

        try app.textFields["Message Input Textfield"].enter(value: "Answer slowly", options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()
        XCTAssert(app.buttons["Stop Generating"].waitForExistence(timeout: 3))
        for text in ["First follow-up", "Second follow-up"] {
            try app.textFields["Message Input Textfield"].enter(value: text, options: [.disableKeyboardDismiss])
            app.buttons["Queue Message"].tap()
        }

        let stack = app.buttons["Show Queued Messages"]
        XCTAssert(stack.waitForExistence(timeout: 5), "Two queued messages show as a stack with a way to fan it out.")
        stack.tap()
        let fanOut = app.descendants(matching: .any)["Queued Messages"]
        XCTAssert(fanOut.waitForExistence(timeout: 3), "The stack fans out over the conversation.")
        // Whether a covered button still takes a tap differs between iOS versions, so the layout is checked instead.
        let close = app.buttons["Hide Queued Messages"]
        XCTAssertLessThanOrEqual(
            app.scrollViews["Queued Messages"].frame.maxY,
            close.frame.minY,
            "The fanned-out queue leaves the composer uncovered."
        )
        XCTAssert(app.staticTexts["Second follow-up"].waitForExistence(timeout: 2))
        app.staticTexts["Second follow-up"].swipeLeft()
        XCTAssert(app.staticTexts["Second follow-up"].waitForNonExistence(timeout: 3), "A swipe drops the message.")
        close.tap()
        XCTAssert(fanOut.waitForNonExistence(timeout: 3))
        XCTAssert(app.buttons["Edit Queued Message"].waitForExistence(timeout: 2), "One message left is a single card again.")
    }

    func testStoppingHoldsQueuedMessagesUntilResumed() throws {
        let app = XCUIApplication()
        try app.textFields["Message Input Textfield"].enter(value: "Answer slowly", options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()
        XCTAssert(app.buttons["Stop Generating"].waitForExistence(timeout: 3))
        try app.textFields["Message Input Textfield"].enter(value: "A queued question", options: [.disableKeyboardDismiss])
        app.buttons["Queue Message"].tap()
        app.buttons["Stop Generating"].tap()

        let resume = app.buttons["Resume Queued Messages"]
        XCTAssert(resume.waitForExistence(timeout: 3))
        XCTAssert(app.buttons["Stop Generating"].waitForNonExistence(timeout: 3))
        XCTAssert(app.descendants(matching: .any)["Queued Message"].exists, "Stopping leaves the next question queued.")

        resume.tap()
        XCTAssert(app.descendants(matching: .any)["Queued Message"].waitForNonExistence(timeout: 3))
        XCTAssert(app.buttons["Stop Generating"].waitForExistence(timeout: 3), "Resuming starts the queued question's answer.")
    }

    func testFailureHoldsQueuedMessagesAndItsErrorUntilResumed() throws {
        let app = XCUIApplication()
        try app.textFields["Message Input Textfield"].enter(value: "Please fail slowly", options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()
        XCTAssert(app.buttons["Stop Generating"].waitForExistence(timeout: 3))
        try app.textFields["Message Input Textfield"].enter(value: "A queued question", options: [.disableKeyboardDismiss])
        app.buttons["Queue Message"].tap()

        let resume = app.buttons["Resume Queued Messages"]
        XCTAssert(resume.waitForExistence(timeout: 40))
        let failure = app.staticTexts["The assistant could not be reached. Check your connection and try again."]
        XCTAssert(failure.exists, "The next queued question must not erase the failure.")
        XCTAssert(app.descendants(matching: .any)["Queued Message"].exists)

        resume.tap()
        XCTAssert(app.descendants(matching: .any)["Queued Message"].waitForNonExistence(timeout: 3))
        XCTAssert(failure.waitForNonExistence(timeout: 3), "Explicit resume starts a fresh attempt.")
    }

    func testAFailedAnswerIsReportedInlineAndCanBeRetried() throws {
        let app = XCUIApplication()

        try app.textFields["Message Input Textfield"].enter(value: "please fail", options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()

        let failureText = app.staticTexts["The assistant could not be reached. Check your connection and try again."]
        XCTAssert(failureText.waitForExistence(timeout: 10), "A failed answer should be reported in the conversation.")

        let retry = app.buttons["Try Again"]
        XCTAssert(retry.exists, "A reported failure should offer a retry.")
        retry.tap()

        // The retry re-runs the same prompt, so the failure returns — what matters is that it ran at all.
        XCTAssert(failureText.waitForExistence(timeout: 10))
    }

    func testMessageActionsLiveBehindALongPress() throws {
        let app = XCUIApplication()

        let assistantMessage = app.staticTexts["Assistant Message!"]
        XCTAssert(assistantMessage.waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["Copy"].exists, "Actions should stay out of the conversation until asked for.")

        assistantMessage.press(forDuration: 1.2)

        XCTAssert(app.buttons["Copy"].waitForExistence(timeout: 3), "A long press should offer the message's actions.")
        XCTAssert(app.buttons["Share"].exists)
    }
}
