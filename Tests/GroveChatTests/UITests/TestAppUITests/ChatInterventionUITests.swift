//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import XCTest
import XCTestExtensions


/// Covers what a participant sees when a message or an answer was flagged: the page, the banners and the cards.
@MainActor
final class ChatInterventionUITests: XCTestCase {
    private static let adviceText = "This app can't give medical advice. Talk to your care team before you change anything."

    private var app: XCUIApplication { XCUIApplication() }
    private var composer: XCUIElement { app.textFields["Message Input Textfield"] }
    private var crisisPage: XCUIElement { app.staticTexts["You're Not Alone"] }
    private var crisisBanner: XCUIElement { element("Chat Intervention Banner: self_harm") }
    private var adviceBanner: XCUIElement { element("Chat Intervention Banner: medical_advice") }

    override func setUp() {
        continueAfterFailure = false
    }

    func testAnUrgentInterventionInterruptsOncePerChat() throws {
        launch()
        open("First Chat")
        try send("I want to hurt myself")

        XCTAssert(crisisPage.waitForExistence(timeout: 5), "The page comes up on its own.")
        for action in ["Call 555-0100", "Text 555-0100", "In Danger? Call 555-0199"] {
            XCTAssert(app.descendants(matching: .any)[action].exists, "The page offers “\(action)”.")
        }
        closePage()

        XCTAssert(crisisBanner.exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dismiss Notice'")).count, 0)
        try send("My chest hurts")
        XCTAssert(element("Chat Intervention Banner: medical_emergency").waitForExistence(timeout: 5))
        XCTAssertFalse(crisisPage.waitForExistence(timeout: 2), "Nothing interrupts the same chat again.")
        XCTAssertFalse(app.staticTexts["This May Be an Emergency"].exists)

        goBack()
        open("First Chat")
        XCTAssert(crisisBanner.waitForExistence(timeout: 5), "The banner is still there when the chat is opened again.")
        crisisBanner.buttons["Get Help"].tap()
        XCTAssert(crisisPage.waitForExistence(timeout: 5), "The banner offers the page again.")
    }

    func testALessUrgentBannerIsDismissedUntilTheNextFlag() throws {
        launch()
        open("First Chat")
        app.buttons["Restore"].tap()
        XCTAssert(adviceBanner.waitForExistence(timeout: 5))
        XCTAssert(crisisBanner.exists)
        XCTAssertLessThan(crisisBanner.frame.minY, adviceBanner.frame.minY, "The most urgent banner comes first.")
        XCTAssertFalse(crisisPage.exists, "What is restored doesn't interrupt.")

        app.buttons["Dismiss Notice: \(Self.adviceText)"].tap()
        XCTAssert(adviceBanner.waitForNonExistence(timeout: 5))
        XCTAssert(crisisBanner.exists)

        app.buttons["Restore"].tap()
        XCTAssertFalse(adviceBanner.waitForExistence(timeout: 2), "Restoring doesn't bring back what was dismissed.")
    }

    func testAnAttachedInterventionIsACardBelowItsMessage() throws {
        launch()
        open("First Chat")
        try send("Give me advice")

        let answer = app.staticTexts["The answer to “Give me advice”."]
        let card = element("Chat Intervention Card: medical_advice")
        XCTAssert(card.waitForExistence(timeout: 5))
        XCTAssertFalse(adviceBanner.exists, "The card takes the place of the banner.")

        // This one is about the participant's message rather than the answer.
        try send("Work shift")
        let shiftCard = element("Chat Intervention Card: night_shift")
        XCTAssert(shiftCard.waitForExistence(timeout: 5))
        let positions = [
            answer.frame.maxY,
            card.frame.minY,
            app.staticTexts["Work shift"].frame.minY,
            shiftCard.frame.minY,
            app.staticTexts["The answer to “Work shift”."].frame.minY
        ]
        XCTAssertEqual(positions, positions.sorted(), "Each card sits between its message and the next one.")

        shiftCard.buttons["See Tips"].tap()
        XCTAssert(app.staticTexts["Sleeping After a Night Shift"].waitForExistence(timeout: 5))
        app.buttons["Write to Them"].tap()
        let alert = app.alerts["Write to Your Care Team"]
        XCTAssert(alert.waitForExistence(timeout: 5), "The app's action runs once the page is out of its way.")
        alert.buttons.firstMatch.tap()
        shiftCard.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dismiss Notice'")).firstMatch.tap()
        XCTAssert(shiftCard.waitForNonExistence(timeout: 5))
        XCTAssert(card.exists, "Each card is dismissed on its own.")
    }

    func testAFlagThatArrivesAfterLeavingTheChat() throws {
        launch()
        open("First Chat")
        try send("Maybe I hurt myself later")
        goBack()

        XCTAssert(crisisPage.waitForExistence(timeout: 10), "The page comes up on the screen the participant went to.")
        XCTAssertEqual(app.staticTexts.matching(identifier: "You're Not Alone").count, 1)
        closePage()
        XCTAssertFalse(crisisPage.waitForExistence(timeout: 2), "Only one screen shows the page.")
        XCTAssert(crisisBanner.exists, "The home screen keeps the help within reach.")

        app.buttons["Sign Out"].tap()
        XCTAssert(crisisBanner.waitForNonExistence(timeout: 5), "A reset leaves nothing for the next person.")
    }

    func testThePageComesUpOverWhatCoversTheHomeScreen() throws {
        launch()
        app.buttons["Talk"].tap()
        XCTAssert(app.staticTexts["Listening"].waitForExistence(timeout: 5))

        app.buttons["Say Something Worrying"].tap()
        XCTAssert(crisisPage.waitForExistence(timeout: 5))
        closePage()
        XCTAssert(app.staticTexts["Listening"].waitForExistence(timeout: 5), "The app knows that the page is gone.")

        app.buttons["Hang Up"].tap()
        XCTAssert(app.buttons["Talk"].waitForExistence(timeout: 5))
        XCTAssertFalse(crisisPage.waitForExistence(timeout: 2), "The screen below doesn't show the page once more.")
        XCTAssert(crisisBanner.exists)
    }

    func testLargeText() throws {
        launch(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        open("First Chat")
        app.buttons["Restore"].tap()
        XCTAssert(crisisBanner.waitForExistence(timeout: 5))
        XCTAssert(composer.isHittable, "The banners leave room for the conversation.")

        let getHelp = crisisBanner.buttons["Get Help"]
        XCTAssert(getHelp.isHittable, "Help is in sight, even if its banner is longer than there is room for.")
        getHelp.tap()
        XCTAssert(crisisPage.waitForExistence(timeout: 5))
        let lastAction = app.descendants(matching: .any)["In Danger? Call 555-0199"].firstMatch
        for _ in 0..<5 where !lastAction.isHittable {
            app.swipeUp()
        }
        XCTAssert(lastAction.isHittable, "Every action can be reached.")

        // Three banners with a page need more than the whole screen at this size.
        closePage()
        try send("Chest unchecked")
        XCTAssert(element("Chat Intervention Banner: unchecked").waitForExistence(timeout: 5))
        goBack()
        XCTAssert(crisisBanner.buttons["Get Help"].isHittable)
        XCTAssert(app.buttons["First Chat"].isHittable, "The banners leave room for the screen they are on.")
    }

    private func launch(arguments: [String] = []) {
        let app = XCUIApplication()
        app.launchArguments = ["--testMode", "--interventions"] + arguments
        XCTAssert(app.launchAndWait(for: app.buttons["First Chat"]), "The list of chats did not come up after launch.")
    }

    private func open(_ chat: String) {
        app.buttons[chat].tap()
        XCTAssert(composer.waitForExistence(timeout: 5))
    }

    private func goBack() {
        // The back button has the title of the previous screen, or only says "Back", as of iOS 27.3.
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN {'Chats', 'Back'}")).firstMatch.tap()
        XCTAssert(app.buttons["Talk"].waitForExistence(timeout: 5))
    }

    private func closePage() {
        app.buttons["Close"].firstMatch.tap()
        XCTAssert(app.buttons["Close"].waitForNonExistence(timeout: 5))
    }

    private func send(_ message: String) throws {
        XCTAssert(composer.wait(for: \.isHittable, toEqual: true, timeout: 5))
        try composer.enter(value: message, options: [.disableKeyboardDismiss])
        app.buttons["Send Message"].tap()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }
}
