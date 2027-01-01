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

// documentation-screenshots: copy Overview Sources/Grove/Grove.docc/Resources/Questionnaire.png
// documentation-screenshots: launch-arguments -AppleICUForce24HourTime NO

/// Walks the Heart Check-In, the Sleep Check-In and the question kinds to the states the documentation shows; run through `Scripts/documentation-screenshots.sh`.
final class DocumentationScreenshots: TestAppUITests, @unchecked Sendable {
    /// The name of the morning in the simulator's locale, such as `AM` in English (US) and `am` in English (Australia).
    private static var morning: String {
        DateFormatter().amSymbol
    }

    override func setUpWithError() throws {
        // The walk needs the app the script launched and the states it prepared; a plain test run skips it.
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["GROVE_DOCUMENTATION_SCREENSHOTS"] == "1",
            "Run through Scripts/documentation-screenshots.sh"
        )
        try super.setUpWithError()
        continueAfterFailure = false
    }

    @MainActor
    func testCaptureDocumentationScreenshots() throws {
        if app.state == .notRunning {
            // The script launches the app with the arguments above; a run without it launches the app the same way.
            app.launchArguments = ["-AppleICUForce24HourTime", "NO"]
            app.launch()
        } else if app.state != .runningForeground {
            app.activate()
        }
        XCTAssert(app.buttons["Route:Swift DSL"].waitForExistence(timeout: 10))
        open(.swiftDSL)

        // The weekly check-in shows four kinds on its first page, two of them answered.
        startExample("Heart Check-In")
        XCTAssert(questionnaire.question("energy").waitUntilAsked())
        questionnaire.question("energy").select("Good")
        questionnaire.question("symptoms").select("Swollen ankles")
        // Reaching the second card scrolled the page; the overview shows it from the top.
        app.swipeDown()
        sleep(1)
        capture("Overview")
        questionnaire.closeDiscardingAnswers()

        startExample("Sleep Check-In")
        XCTAssert(questionnaire.question("sleep-trouble").waitUntilAsked())
        questionnaire.question("sleep-trouble").answer(true)
        XCTAssert(questionnaire.question("falling-asleep").waitUntilAsked())
        questionnaire.question("falling-asleep").select("Some nights")
        questionnaire.question("waking-up").select("Most nights")
        // One question is still open, so the action marks it rather than moving on.
        questionnaire.tapPrimaryAction { questionnaire.question("daytime-tiredness").blockingMark.exists }
        sleep(1)
        capture("Validation")
        questionnaire.question("daytime-tiredness").select("Every day")
        sleep(1)
        capture("Score")
        questionnaire.closeDiscardingAnswers()

        // One page per family of question kinds, answered far enough to show the controls at work.
        startExample("Question Kinds")
        XCTAssert(questionnaire.question("flavour").waitUntilAsked())
        questionnaire.question("flavour").select("Mango")
        questionnaire.question("books").select("A Game of Thrones")
        questionnaire.question("agrees").answer(true)
        questionnaire.question("about").enterText("I walk to work most days.")
        questionnaire.question("continent").chooseFromMenu("Europe")
        questionnaire.question("website").enterText("https://heart.stanford.edu")
        questionnaire.dismissKeyboard()
        sleep(1)
        capture("TextAndChoice")
        questionnaire.tapPrimaryAction { questionnaire.question("day").isAsked }
        // Opening a pill answers it with today or now; the times are then turned to a morning.
        _ = questionnaire.question("day").datePicker
        closePopover()
        turn(questionnaire.question("moment").datePicker, toHour: "7", minute: "30")
        closePopover()
        XCTAssert(waitUntil(timeout: 10) { self.isAnswer(of: "moment", morningTime: "7:30") })
        let calendar = questionnaire.question("day-and-moment").datePicker
        // The calendar keeps its time behind a button; tapping it brings the wheels out.
        let time = calendar.buttons.matching(NSPredicate(format: "label CONTAINS ':'")).firstMatch
        XCTAssert(time.waitForExistence(timeout: 10))
        time.tap()
        turn(calendar, toHour: "7", minute: "45")
        closePopover()
        XCTAssert(waitUntil(timeout: 10) { self.isAnswer(of: "day-and-moment", morningTime: "7:45") })
        sleep(1)
        capture("DatesAndTimes")
        questionnaire.tapPrimaryAction { questionnaire.question("rating").isAsked }
        questionnaire.question("rating").moveSlider(to: 0.7)
        questionnaire.question("decimal").enterNumber(3.5)
        questionnaire.question("count").enterNumber(8)
        questionnaire.question("acceleration").enterNumber(9.8)
        sleep(1)
        capture("Numbers")
        questionnaire.closeDiscardingAnswers()
        returnToRootPage()

        // Marking a region on an image, and a question kind an app defined itself.
        open(.modelValues)
        startExample("Annotate Image")
        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        app.descendants(matching: .any)["OpenImageAnnotationEditor"].firstMatch.tap()
        let canvas = app.descendants(matching: .any)["ImageAnnotationCanvas"].firstMatch
        XCTAssert(canvas.waitForExistence(timeout: 5))
        // The canvas takes strokes once the editor has selected a region to draw.
        let region = app.buttons["AnnotationRegion:Pain"]
        XCTAssert(waitUntil(timeout: 10) { region.exists && region.isSelected })
        XCTAssert(canvas.waitUntilSettled(timeout: 10))
        // One stroke over the left knee: Undo shows that it was recorded, which it could not tell for each of several.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
            .press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.43, dy: 0.55)))
        // PencilKit reports a stroke late on a slow simulator.
        let undo = app.buttons["Undo"]
        XCTAssert(waitUntil(timeout: 20) { app.buttons["Done"].exists && undo.exists && undo.isEnabled })
        sleep(1)
        capture("AnnotateImage")
        XCTAssert(questionnaire.tap(app.buttons["Done"].firstMatch) { !canvas.exists })
        questionnaire.closeDiscardingAnswers()
        startExample("Stopwatch")
        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        let toggle = app.buttons["StopwatchToggle"].firstMatch
        XCTAssert(questionnaire.tap(toggle) { toggle.label == "Stop" })
        sleep(3)
        capture("CustomKind")
    }

    /// A popover closes on a tap outside it; the navigation bar is always outside.
    @MainActor
    private func closePopover() {
        // A compact date picker can leave its calendar up behind the time wheels; one tap outside closes only the top.
        // Each layer holds one picker, and the page itself has none.
        let pickers = app.datePickers
        XCTAssert(pickers.firstMatch.waitForExistence(timeout: 10))
        while pickers.firstMatch.exists {
            let layers = pickers.count
            XCTAssert(
                questionnaire.tap(app.navigationBars.firstMatch) { pickers.count < layers },
                "A tap outside closed no layer of the popover."
            )
        }
    }

    /// Turns a time picker's wheels to a morning time.
    ///
    /// The documentation shows a 12-hour clock, as English (US) has: a wheel for the hour, the minute and AM or PM.
    /// The app is launched with the 24-hour setting turned off and keeps the simulator's locale, which the test runner
    /// formats numbers and names the morning in as well; a locale whose clock has 24 hours fails the walk.
    @MainActor
    private func turn(_ picker: XCUIElement, toHour hour: String, minute: String) {
        let wheels = picker.pickerWheels
        guard waitUntil(timeout: 10, { wheels.count == 3 }) else {
            XCTFail("The walk needs a 12-hour clock, with a wheel for the hour, the minute and AM or PM.")
            return
        }
        for (index, value) in [hour, minute, Self.morning].enumerated() {
            wheels.element(boundBy: index).adjust(toPickerWheelValue: value)
        }
    }

    /// Whether a date or time question's pill shows `time` in the morning; a pill that is gone for a moment shows nothing.
    @MainActor
    private func isAnswer(of linkId: String, morningTime time: String) -> Bool {
        let pill = (try? questionnaire.question(linkId).element.buttons.firstMatch.snapshot())?.value as? String ?? ""
        return pill.contains(time) && pill.contains(Self.morning)
    }

    /// Announces a state worth a picture; `Scripts/documentation-screenshots.sh` shoots the simulator on this line.
    private func capture(_ name: String) {
        print("CAPTURE \(name)")
        sleep(12) // long enough for the script's two shots and their checks
    }
}
