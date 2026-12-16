//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(UIKit)
@testable import GroveQuestionnaireUI
import PencilKit
import Testing
import UIKit


/// Covers the image annotation editor's history, which files a drawing change only once the pen rests.
@Suite
@MainActor
struct AnnotationHistoryControllerTests {
    private final class Restorations: AnnotationHistoryControllerDelegate {
        private(set) var drawings: [PKDrawing] = []

        func annotationHistoryDidRestore(_ drawing: PKDrawing) {
            drawings.append(drawing)
        }
    }


    private static let stroke = drawing(atHeight: 20)
    private static let otherStroke = drawing(atHeight: 60)

    private let canvasView: PKCanvasView
    /// The canvas's own empty drawing, which doesn't compare equal to a new `PKDrawing()`.
    private let blankDrawing: PKDrawing
    private let restorations = Restorations()
    private let history = AnnotationHistoryController()


    init() {
        let canvasView = PKCanvasView()
        self.canvasView = canvasView
        blankDrawing = canvasView.drawing
        history.attach(to: canvasView, delegate: restorations)
    }


    private static func drawing(atHeight height: CGFloat) -> PKDrawing {
        let points = [CGPoint(x: 20, y: height), CGPoint(x: 80, y: height)].enumerated().map { index, location in
            PKStrokePoint(
                location: location,
                timeOffset: TimeInterval(index),
                size: CGSize(width: 10, height: 10),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKDrawing(strokes: [
            PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: .now))
        ])
    }


    @Test
    func aChangeIsFiledOnceThePenRests() async throws {
        draw(Self.stroke)
        #expect(!history.canUndo)

        // the delay is 150 ms, but with suites running in parallel the filing can wait longer for the main actor
        let deadline = ContinuousClock.now + .seconds(10)
        while !history.canUndo, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(history.canUndo)
        #expect(!history.canRedo)
    }

    @Test
    func undoRightAfterAChangeTakesItBack() {
        draw(Self.stroke)
        history.undo()

        #expect(canvasView.drawing == blankDrawing)
        #expect(restorations.drawings == [blankDrawing])
        #expect(!history.canUndo, "The change is a single step of the history.")
        #expect(history.canRedo)

        history.redo()

        #expect(canvasView.drawing == Self.stroke)
        #expect(history.canUndo)
        #expect(!history.canRedo)
    }

    /// An erase right after a Redo is waiting to be filed when Undo is tapped; Undo has to take back the erase, not the Redo.
    @Test
    func undoRightAfterAnEraseTakesBackTheErase() async throws {
        draw(Self.stroke)
        history.undo()
        history.redo()
        draw(PKDrawing())
        history.undo()

        #expect(canvasView.drawing == Self.stroke)
        #expect(restorations.drawings.last == Self.stroke)
        #expect(history.canUndo)
        #expect(history.canRedo)

        // the erase was filed by the Undo, so the delayed filing must not add it a second time
        try await Task.sleep(for: .milliseconds(400))
        #expect(history.canUndo)
        #expect(history.canRedo)

        history.undo()
        #expect(canvasView.drawing == blankDrawing)
        #expect(!history.canUndo)
        #expect(history.canRedo)
    }

    @Test
    func aNewChangeLeavesNothingToRedo() {
        draw(Self.stroke)
        history.undo()
        #expect(history.canRedo)

        draw(Self.otherStroke)
        history.redo()

        #expect(canvasView.drawing == Self.otherStroke)
        #expect(history.canUndo)
        #expect(!history.canRedo)

        history.undo()
        #expect(canvasView.drawing == blankDrawing)
    }


    /// Stands in for the canvas, which shows the new drawing and then reports the change.
    private func draw(_ drawing: PKDrawing) {
        let previousDrawing = canvasView.drawing
        canvasView.drawing = drawing
        history.drawingDidChange(from: previousDrawing)
    }
}
#endif
