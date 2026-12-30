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

    /// The scheduler looks after the reminders when the app becomes active. A reminder isn't delivered if the user has already done the task.
    @MainActor
    func testReminderComesBackAndDisappears() {
        // The reminder would be delivered long after the test, so it can only disappear because the scheduler removes it.
        app.launchArguments += ["-reminderDelay", "3600"]
        app.deleteAndLaunch(withSpringboardAppName: "TestApp")
        app.buttons["Remind Soon"].tap()
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 20))

        app.buttons["Remove Reminders"].tap()
        XCTAssert(app.staticTexts["Reminders: 0"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        XCTAssert(waitUntil(timeout: 10) { app.state != .runningForeground })
        app.activate()
        XCTAssert(app.staticTexts["Reminders: 1"].waitForExistence(timeout: 20))

        app.buttons["Walk: Open"].tap()
        XCTAssert(app.staticTexts["Reminders: 0"].waitForExistence(timeout: 20))
        XCTAssert(app.buttons["Walk: Done"].exists)
    }

    @MainActor
    func testTaskList() {
        XCTAssert(app.launchAndWait())
        app.tabBars.buttons["Today"].tap()
        XCTAssert(app.staticTexts["No Tasks"].waitForExistence(timeout: 5))
        XCTAssert(app.staticTexts["There is nothing to do on this day."].exists)
        app.buttons["Add Tasks"].tap()

        // A task that is completed with a button. The user can take it back.
        let complete = app.buttons["Complete: Temperature"]
        XCTAssert(complete.waitForExistence(timeout: 5))
        XCTAssert(app.staticTexts["Measure your temperature."].exists)
        XCTAssertFalse(app.staticTexts["No Tasks"].exists)
        complete.tap()
        let undo = app.buttons["Undo: Temperature"]
        XCTAssert(undo.waitForExistence(timeout: 5))
        XCTAssertFalse(complete.exists)
        undo.tap()
        XCTAssert(complete.waitForExistence(timeout: 5))

        // A task for which the app does something first. Only the app can take it back.
        app.buttons["Answer Questions: Questions"].tap()
        app.buttons["Finish Questions"].tap()
        XCTAssert(app.buttons["Answer Questions: Questions"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Undo: Questions"].exists)

        app.terminate()
        app.launchArguments = []
        XCTAssert(app.launchAndWait())
        app.tabBars.buttons["Today"].tap()
        XCTAssert(complete.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Answer Questions: Questions"].exists)

        // Tomorrow, nothing is done yet, and the user has to wait to complete it.
        app.buttons["Show Tomorrow"].tap()
        XCTAssert(app.buttons["Answer Questions: Questions"].waitForExistence(timeout: 5))
        XCTAssert(complete.exists)
        XCTAssertFalse(complete.isEnabled)
    }

    /// The texts come from the string catalog of the app, and are stored in all its languages.
    @MainActor
    func testTextsFromTheStringCatalog() {
        app.launchArguments += ["-AppleLanguages", "(de)"]
        XCTAssert(app.launchAndWait())
        app.tabBars.buttons["Today"].tap()
        app.buttons["Add Tasks"].tap()
        XCTAssert(app.buttons["Complete: Temperatur"].waitForExistence(timeout: 5))
        XCTAssert(app.staticTexts["Miss deine Temperatur."].exists)

        // The app doesn't register the tasks again, so this is what is stored.
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)"]
        XCTAssert(app.launchAndWait())
        app.tabBars.buttons["Today"].tap()
        XCTAssert(app.buttons["Complete: Temperature"].waitForExistence(timeout: 5))
        XCTAssert(app.staticTexts["Measure your temperature."].exists)
    }

    /// The button becomes available at the start of the occurrence, also if the app was in the background then.
    @MainActor
    func testButtonBecomesAvailable() {
        // The task starts 20 seconds after it was added, which has to be on the same day.
        let nextDay = Calendar.current.dateInterval(of: .day, for: .now)?.end ?? .distantFuture
        if nextDay.timeIntervalSinceNow < 60 {
            Thread.sleep(until: nextDay.addingTimeInterval(1))
        }
        XCTAssert(app.launchAndWait())
        app.tabBars.buttons["Today"].tap()
        app.buttons["Add Tasks"].tap()
        let complete = app.buttons["Complete: Soon"]
        XCTAssert(complete.waitForExistence(timeout: 5))
        XCTAssertFalse(complete.isEnabled)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 25)
        app.activate()
        XCTAssert(complete.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        complete.tap()
        XCTAssert(app.buttons["Undo: Soon"].waitForExistence(timeout: 5))
    }
}
