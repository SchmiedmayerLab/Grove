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


/// The answer controls the renderer draws, and the kinds an app can bring itself.
final class QuestionKindTests: TestAppUITests, @unchecked Sendable {
    /// How long PencilKit gets to report a stroke or an erase once the pen has lifted. It draws the stroke at once and
    /// mostly reports it within half a second, but on a CI simulator it has taken 11 seconds.
    private static let strokeTimeout: TimeInterval = 20

    #if targetEnvironment(simulator)
    @MainActor
    func testFirstShortStrokeIsRecorded() {
        launchAppAndStartExample("Annotate Image", in: .modelValues)
        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        let canvas = openAnnotationEditor()
        XCTAssertFalse(app.buttons["Done"].exists)
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.6))
        // XCTest holds for 0.1 seconds before dragging at its default velocity.
        start.press(forDuration: 0.1, thenDragTo: end)

        XCTAssert(waitUntil(timeout: Self.strokeTimeout) {
            app.buttons["Done"].exists && app.buttons["Undo"].exists && app.buttons["Undo"].isEnabled
        }, "The first short stroke was not recorded.")
    }
    #endif


    @MainActor
    func testImageAnnotationEditorSupportsDrawingAndNativeZooming() {
        launchAppAndStartExample("Annotate Image", in: .modelValues)

        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        let canvas = openAnnotationEditor()
        // the questionnaire behind the sheet has a Close button of its own
        let closeEditor = app.buttons["CloseImageAnnotationEditor"]
        XCTAssert(app.staticTexts["Where do you feel pain or stiffness?"].exists)
        XCTAssertFalse(app.staticTexts["Region"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["Move & Zoom"].exists)
        XCTAssert(closeEditor.exists)
        XCTAssertFalse(app.buttons["Done"].exists)
        XCTAssertFalse(app.buttons["Undo"].exists)
        XCTAssertFalse(app.buttons["Redo"].exists)

        let painRegion = app.buttons["AnnotationRegion:Pain"]
        let eraser = app.buttons["AnnotationEraser"]
        XCTAssert(painRegion.exists)
        XCTAssert(painRegion.isSelected)
        XCTAssert(eraser.exists)
        XCTAssertFalse(eraser.isSelected)
        for (scale, velocity) in [(2.0, 1.0), (0.5, -1.0)] {
            let before = pictureAtRest(of: canvas)
            XCTAssert(
                questionnaire.perform("Pinch the canvas by \(scale)", until: { canvas.screenshot().pngRepresentation != before }) {
                    canvas.pinch(withScale: scale, velocity: velocity)
                },
                "Pinching by \(scale) did not zoom the canvas."
            )
        }
        _ = pictureAtRest(of: canvas)
        // the stroke is drawn at once but filed into the history a moment after the pen lifts
        XCTAssert(drawAcross(canvas) { app.buttons["Done"].exists })
        XCTAssert(waitUntil(timeout: Self.strokeTimeout) {
            app.buttons["Done"].exists && app.buttons["Undo"].exists && app.buttons["Undo"].isEnabled
        })
        XCTAssert(app.buttons["Undo"].exists)
        XCTAssert(app.buttons["Redo"].exists)
        XCTAssert(app.buttons["Undo"].isEnabled)
        XCTAssertFalse(app.buttons["Redo"].isEnabled)
        XCTAssertFalse(closeEditor.exists)
        // one stroke is one step: whether the tap arrived is asked apart from what it took back, so it is not repeated for that
        XCTAssert(questionnaire.tap(app.buttons["Undo"]) { app.buttons["Redo"].isEnabled })
        XCTAssert(waitUntil(timeout: 2) { closeEditor.exists })
        XCTAssert(questionnaire.tap(app.buttons["Redo"]) { app.buttons["Done"].exists })

        XCTAssert(questionnaire.tap(eraser) { eraser.isSelected && !painRegion.isSelected })
        // the pass along the stroke takes it out entirely, and the erase is one step of the history;
        // PencilKit reports the erase only once the pen lifts, so Undo has to wait for the editor to show it
        XCTAssert(drawAcross(canvas) { closeEditor.exists })
        XCTAssert(waitUntil(timeout: 2) { app.buttons["Undo"].isEnabled })
        XCTAssert(questionnaire.tap(app.buttons["Undo"]) { app.buttons["Redo"].isEnabled })
        XCTAssert(waitUntil(timeout: 2) { app.buttons["Done"].exists })
        XCTAssert(questionnaire.tap(painRegion) { painRegion.isSelected && !eraser.isSelected })
        XCTAssert(questionnaire.tap(app.buttons["Done"]) { !canvas.exists })
        questionnaire.submit()
        assertResponseWasCollected(from: "Annotate Image")
    }


    @MainActor
    func testUndoRightAfterErasingEverythingKeepsTheEditorOpen() {
        launchAppAndStartExample("Annotate Image", in: .modelValues)

        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        let canvas = openAnnotationEditor()
        XCTAssert(drawAcross(canvas) { app.buttons["Done"].exists })
        XCTAssert(waitUntil(timeout: Self.strokeTimeout) {
            app.buttons["Done"].exists && app.buttons["Undo"].exists && app.buttons["Undo"].isEnabled
        })
        let undo = app.buttons["Undo"]
        XCTAssert(undo.waitUntilSettled(timeout: 2))
        let undoFrame = undo.frame

        let eraser = app.buttons["AnnotationEraser"]
        XCTAssert(questionnaire.tap(eraser) { eraser.isSelected })
        XCTAssert(drawAcross(canvas) { !app.buttons["Done"].exists })
        XCTAssertEqual(undo.frame, undoFrame)
        // The tap goes where Undo was while the drawing had its stroke, as soon as the drawing is empty.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: undoFrame.midX, dy: undoFrame.midY))
            .tap()
        XCTAssert(waitUntil(timeout: 2) { app.buttons["Done"].exists })
        XCTAssert(canvas.exists)
        XCTAssert(app.buttons["Redo"].isEnabled)
    }


    @MainActor
    func testFileAttachments() {
        launchAppAndStartExample("File Attachment", in: .modelValues)

        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))

        questionnaire.question("t0").attachFile(from: .photoLibrary)
        let image = app.otherElements["Photos"].scrollViews.otherElements["photos_sectioned_layout"].images.firstMatch
        XCTAssert(waitUntil(timeout: 30) { image.exists })
        XCTAssert(questionnaire.perform("Tap the photo", until: { !image.exists }) {
            image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        })
        do {
            let task0 = app.otherElements["Task:t0"]
            let filename = task0.staticTexts.element(
                matching: "identifier = %@ AND label MATCHES %@", "FileAttachmentFilename", "IMG_.*.jpeg"
            )
            XCTAssert(waitUntil(timeout: 30) { filename.exists })
            let filesize = task0.staticTexts.element(
                matching: "identifier = %@ AND label MATCHES %@", "FileAttachmentFilesize", ".* MB"
            )
            XCTAssert(waitUntil(timeout: 10) { filesize.exists })
        }
        XCTAssertEqual(questionnaire.question("t0").attachedFilenames.count, 1)
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
    }


    /// A coded choice that also takes an answer nobody thought to code (FHIR `open-choice`).
    @MainActor
    func testOpenChoiceTakesAFreeTextAnswer() throws {
        launchAppAndStartExample("Open Choice", in: .modelValues)
        XCTAssert(questionnaire.question("t0").waitUntilAsked())

        questionnaire.question("t0").select("Mango")
        XCTAssert(questionnaire.waitUntilReadiness(.ready))

        // picking "Other" without writing anything is not an answer
        questionnaire.question("t0").select("Other")
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        XCTAssertFalse(questionnaire.question("t0").isSelected("Mango"))

        try questionnaire.question("t0").enterOtherAnswer("Pistachio")
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
    }


    /// The `drop-down` item control: a menu rather than a list of rows.
    @MainActor
    func testDropDownChoice() {
        launchAppAndStartExample("Question Kinds", in: .swiftDSL)
        XCTAssert(questionnaire.question("continent").waitUntilAsked())

        questionnaire.tapPrimaryAction()
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("continent").blockingMark.exists })

        questionnaire.question("continent").chooseFromMenu("Europe")
        XCTAssert(waitUntil(timeout: 5) { !questionnaire.question("continent").blockingMark.exists })
        // The neighbouring unanswered question keeps its mark. Checking it here avoids
        // dragging the sheet back to a question above the drop-down.
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("agrees").blockingMark.exists })
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
    }


    /// The custom question kind the app brings along: its validation rule is what keeps the page from continuing.
    @MainActor
    func testCustomQuestionKindValidation() {
        launchAppAndStartExample("Consent Acknowledgement", in: .modelValues)

        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        questionnaire.question("t1").answer(true)
        // the disclaimer answers itself with a "no", so the page is answered but still invalid
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        XCTAssert(questionnaire.question("t0").showsText("Must agree in order to continue in questionnaire"))

        // The app draws this kind as a plain toggle inside the question's card rather than as a
        // row of the form, so only the switch itself takes a tap — not the width of the label.
        let toggle = app.otherElements["Task:t0"].switches["I Agree"]
        questionnaire.perform("Tap the consent switch", until: { toggle.toggleState != false }, repeatingIf: { toggle.toggleState == false }) {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.question("t0").showsText("Must agree in order to continue in questionnaire") })
    }


    /// A custom kind that collects a measurement rather than a choice, and answers only once it has one.
    @MainActor
    func testCustomQuestionKindCollectingAMeasurement() {
        launchAppAndStartExample("Stopwatch", in: .modelValues)

        XCTAssert(questionnaire.question("t0").waitUntilAsked())
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        XCTAssert(app.descendants(matching: .any).matching(identifier: "StopwatchElapsed").firstMatch.exists)

        let toggles = app.buttons.matching(identifier: "StopwatchToggle")
        let start = toggles["Start"]
        let stop = toggles["Stop"]
        XCTAssert(start.exists)
        XCTAssert(questionnaire.tap(start) { stop.exists })
        XCTAssert(questionnaire.tap(stop) { start.exists })

        // the elapsed time is only written back when the watch is stopped
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
    }


    /// Opens the image annotation editor and returns its canvas once the sheet has come to rest.
    @MainActor
    private func openAnnotationEditor() -> XCUIElement {
        let canvas = app.descendants(matching: .any)["ImageAnnotationCanvas"].firstMatch
        XCTAssert(questionnaire.tap(app.buttons["OpenImageAnnotationEditor"]) { canvas.exists })
        XCTAssert(canvas.waitUntilSettled(timeout: 10))
        return canvas
    }

    /// The canvas once it has stopped zooming; nothing but the picture tells how far it is zoomed.
    @MainActor
    private func pictureAtRest(of canvas: XCUIElement) -> Data {
        var picture = Data()
        XCTAssert(waitUntil(timeout: 10) {
            let last = picture
            picture = canvas.screenshot().pngRepresentation
            return picture == last
        })
        return picture
    }

    /// Draws or erases along one line across the canvas until `hasTakenEffect` holds.
    @MainActor
    private func drawAcross(_ canvas: XCUIElement, until hasTakenEffect: () -> Bool) -> Bool {
        // A stroke that was drawn or erased in part has arrived, and is not to be completed by a second one.
        let before = pictureAtRest(of: canvas)
        return questionnaire.perform(
            "Draw across the canvas",
            timeout: Self.strokeTimeout,
            until: hasTakenEffect,
            repeatingIf: { canvas.screenshot().pngRepresentation == before }
        ) {
            let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.6))
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4)).press(forDuration: 0.1, thenDragTo: end)
        }
    }
}
