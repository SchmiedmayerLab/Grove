//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import XCTest
import XCTestExtensions


/// Tests the views of `GroveFHIRSchedulerUI` with the examples of the test app.
final class ViewTests: XCTestCase {
    @MainActor private var app = XCUIApplication()

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// VoiceOver reads the title, the status and the time of a task as one text.
    @MainActor
    func testStatuses() throws {
        open("Statuses")
        // The system puts special spaces into times.
        for label in [
            "Questions, Questionnaire",
            "Reading, Not Done, 8:00?AM",
            "Pulse, Completed, 9:00?AM",
            "Walk, Missed, 11:45?AM?–?12:15?PM",
            "Exercise, 5:30?PM",
            "Pills, Skipped, 6:00?PM",
            "Sleep, Measurement, 10:00?PM – 7:00?AM"
        ] {
            XCTAssert(waitUntil(timeout: 5) { text(label).exists }, label)
        }
        XCTAssert(app.staticTexts["Wear your watch at night."].exists)
        let buttons = app.buttons.matching(NSPredicate(format: "identifier CONTAINS ': '")).allElementsBoundByIndex
        XCTAssertEqual(buttons.map(\.identifier), ["Answer Questions: Questions", "Undo: Pulse", "Start: Exercise", "Complete: Sleep"])
        for button in buttons {
            XCTAssertGreaterThanOrEqual(button.frame.height.rounded(), 44, button.identifier)
        }
        // The other checks report the colors of the system, and tiles that are fine.
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion])
    }

    /// The texts grow with the text size of the user, and get more lines instead of being cut off.
    @MainActor
    func testLargestTextSize() {
        open("Statuses", arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssert(waitUntil(timeout: 5) { app.staticTexts["Pulse"].exists })
        for (title, longTexts) in [
            ("Questions", []),
            ("Reading", ["Not Done, 8:00?AM"]),
            ("Pulse", ["Completed, 9:00?AM"]),
            ("Sleep", ["Measurement, 10:00?PM – 7:00?AM", "Wear your watch at night."])
        ] {
            for _ in 0..<5 where !app.buttons["Complete: Sleep"].exists && !app.staticTexts[title].exists {
                app.swipeUp()
            }
            // A title has 20 points in the normal size.
            XCTAssertGreaterThan(app.staticTexts[title].frame.height, 50, title)
            for longText in longTexts {
                XCTAssertGreaterThan(text(longText).frame.height, 100, longText)
            }
        }
    }

    /// The errors of the scheduler and those of the app get a text that the user can read.
    @MainActor
    func testActionsOfTiles() {
        open("Statuses")
        // The scheduler believes that this task hasn't started yet.
        let complete = app.buttons["Complete: Sleep"]
        XCTAssert(waitUntil(timeout: 5) { complete.exists })
        complete.tap()
        confirmAlert("You can't do this task at the moment.")
        app.buttons["Answer Questions: Questions"].tap()
        confirmAlert("The questions can't be shown.")

        // The action goes on although its tile isn't there any more.
        app.buttons["Start: Exercise"].tap()
        XCTAssert(app.staticTexts["Finished"].waitForExistence(timeout: 10))
    }

    /// An empty list says why it is empty.
    @MainActor
    func testLoadingStates() {
        open("Loading States")
        XCTAssert(waitUntil(timeout: 5) { app.staticTexts["No Tasks"].exists })
        app.buttons["Connect"].tap()
        XCTAssert(waitUntil(timeout: 5) { app.activityIndicators.firstMatch.exists && !app.staticTexts["No Tasks"].exists })
        for (step, text) in [
            ("Refuse", "Your tasks can't be loaded at the moment."),
            ("Go Offline", "Your tasks haven't been loaded yet. This can take a moment, and your device has to be online."),
            ("Load Stored Tasks", "There is nothing to do on this day.")
        ] {
            app.buttons[step].tap()
            XCTAssert(waitUntil(timeout: 5) { app.staticTexts[text].exists }, text)
            XCTAssert(app.staticTexts["No Tasks"].exists)
            XCTAssertFalse(app.activityIndicators.firstMatch.exists)
        }
    }

    @MainActor
    func testLanguages() {
        for (language, missed, questionnaire, undo, error) in [
            ("de", "Verpasst", "Fragebogen", "Rückgängig", "Du kannst diese Aufgabe gerade nicht erledigen."),
            ("es", "No realizada a tiempo", "Cuestionario", "Deshacer", "No puedes completar esta tarea en este momento.")
        ] {
            open("Statuses", language: language, region: language.uppercased())
            XCTAssert(waitUntil(timeout: 5) { text("Walk, \(missed), 11:45*12:15*").exists }, missed)
            XCTAssert(text("Questions, \(questionnaire)").exists, questionnaire)
            XCTAssertEqual(app.buttons["Undo: Pulse"].label, undo)
            app.buttons["Complete: Sleep"].tap()
            confirmAlert(error)
        }
    }

    /// The list shows the next day as soon as it begins, or as soon as the user is in a time zone in which it has begun.
    @MainActor
    func testNewDay() {
        let firstDay = app.buttons["Complete: First Day"]
        let secondDay = app.buttons["Complete: Second Day"]
        open("New Day")
        app.buttons["Show List"].tap()
        XCTAssert(waitUntil(timeout: 15) { firstDay.exists })
        XCTAssert(waitUntil(timeout: 40) { secondDay.exists && !firstDay.exists })

        // The app travels to a time zone in which it is exactly one day later.
        app.launchEnvironment["TZ"] = "Pacific/Honolulu"
        open("New Time Zone")
        XCTAssert(waitUntil(timeout: 5) { firstDay.exists })
        app.buttons["Travel"].tap()
        XCTAssert(waitUntil(timeout: 5) { secondDay.exists && !firstDay.exists })
    }

    @MainActor
    private func open(_ example: String, language: String = "en", region: String = "US", arguments: [String] = []) {
        app.launchArguments = ["-example", example, "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language)_\(region)"] + arguments
        XCTAssert(app.launchAndWait())
    }

    /// A text with a label, in which a question mark stands for any character. The texts at the top of a tile also form a single one, for VoiceOver.
    @MainActor
    private func text(_ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label LIKE %@", label)).firstMatch
    }

    @MainActor
    private func confirmAlert(_ text: String) {
        let alert = app.alerts.firstMatch
        XCTAssert(waitUntil(timeout: 5) { alert.staticTexts[text].exists }, text)
        alert.buttons.firstMatch.tap()
        XCTAssert(waitUntil(timeout: 5) { !alert.exists })
    }
}
