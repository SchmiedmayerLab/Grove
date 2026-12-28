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

    /// A task that moves disappears from the lists and the reminders of the old scheduler, also after a restart.
    @MainActor
    func testMovingFromTheOldScheduler() {
        app.deleteAndLaunch(withSpringboardAppName: "TestApp")
        app.buttons["Create Old Tasks"].tap()
        XCTAssert(app.staticTexts["Reminders: 2"].waitForExistence(timeout: 20))
        app.buttons["Old medication: Open"].tap()
        XCTAssert(app.buttons["Old medication: Done"].waitForExistence(timeout: 5))

        app.buttons["Move Medication"].tap()
        XCTAssert(app.buttons["Medicine: Done"].waitForExistence(timeout: 10))
        XCTAssert(app.buttons["Old medication: Done"].waitForNonExistence(timeout: 10))
        XCTAssert(app.buttons["Old stretching: Open"].exists)
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 20))

        app.terminate()
        app.launchArguments = []
        XCTAssert(app.launchAndWait())
        XCTAssert(app.buttons["Medicine: Done"].waitForExistence(timeout: 10))
        XCTAssert(app.buttons["Old stretching: Open"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Old medication: Done"].exists)
    }

    /// Reminders start without asking the user. Once the user allows them, they appear as a banner, and a tap says which task it belongs to.
    @MainActor
    func testReminder() {
        let delay: TimeInterval = 45
        app.launchArguments += ["-reminderDelay", "\(delay)"]
        app.deleteAndLaunch(withSpringboardAppName: "TestApp")
        app.buttons["Remind Soon"].tap()
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 20))

        app.buttons["Allow Notifications"].tap()
        app.confirmNotificationAuthorization(requireAlertToAppear: true)
        // This moves the reminder, so there is enough time to leave the app.
        app.buttons["Remind Soon"].tap()
        XCUIDevice.shared.press(.home)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notification = springboard.otherElements["Notification"].descendants(matching: .any)["NotificationShortLookView"]
        XCTAssert(notification.waitForExistence(timeout: delay + 20))
        XCTAssert(notification.staticTexts["Walk"].exists)
        XCTAssert(notification.staticTexts["Go for a walk."].exists)
        notification.tap()
        XCTAssert(app.staticTexts["Opened: walk"].waitForExistence(timeout: 10))
    }

    /// A reminder isn't delivered if the user has already done the task.
    @MainActor
    func testReminderDisappears() {
        // The reminder would be delivered long after the test, so it can only disappear because the scheduler removes it.
        app.launchArguments += ["-reminderDelay", "3600"]
        app.deleteAndLaunch(withSpringboardAppName: "TestApp")
        app.buttons["Remind Soon"].tap()
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 20))
        app.buttons["Walk: Open"].tap()
        XCTAssert(app.staticTexts["Reminders: 0"].waitForExistence(timeout: 20))
        XCTAssert(app.buttons["Walk: Done"].exists)
    }
}
