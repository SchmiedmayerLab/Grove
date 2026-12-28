//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import XCTest
import XCTestExtensions
import XCTGroveNotifications


final class TestAppUITests: XCTestCase {
    @MainActor private var app = XCUIApplication()

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--reset"]
    }

    @MainActor
    func testCompletionsSurviveARestart() {
        XCTAssert(app.launchAndWait())
        app.buttons["Register Tasks"].tap()
        let open = app.buttons["Blood Pressure: Open"]
        let done = app.buttons["Blood Pressure: Done"]
        XCTAssert(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssert(done.waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Weight: Open"].exists)

        app.terminate()
        app.launchArguments = []
        XCTAssert(app.launchAndWait())
        XCTAssert(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssert(open.waitForExistence(timeout: 5))
    }

    /// Reminders start without asking the user. Once the user allows them, they appear as a banner, and a tap says which task it belongs to.
    @MainActor
    func testReminder() {
        app.deleteAndLaunch(withSpringboardAppName: "TestApp")
        app.buttons["Remind Soon"].tap()
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 10))

        app.buttons["Allow Notifications"].tap()
        app.confirmNotificationAuthorization(requireAlertToAppear: true)
        app.buttons["Remind Soon"].tap()
        // The device is busy after the alert, so the test first makes sure that the new reminder is there.
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notification = springboard.otherElements["Notification"].descendants(matching: .any)["NotificationShortLookView"]
        XCTAssert(notification.waitForExistence(timeout: 30))
        XCTAssert(notification.staticTexts["Walk"].exists)
        XCTAssert(notification.staticTexts["Go for a walk."].exists)
        notification.tap()
        XCTAssert(app.staticTexts["Opened: walk"].waitForExistence(timeout: 10))
    }

    /// A reminder isn't delivered if the user has already done the task.
    @MainActor
    func testReminderDisappears() {
        app.deleteAndLaunch(withSpringboardAppName: "TestApp")
        app.buttons["Remind Soon"].tap()
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 10))
        app.buttons["Walk: Open"].tap()
        XCTAssert(app.staticTexts["Reminders: 0"].waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Walk: Done"].exists)
    }
}
