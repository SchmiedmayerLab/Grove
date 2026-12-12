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


/// Covers Undo and Redo while a drawing change still waits for the pen to settle.
///
/// The history files a change 150 ms after the pen lifts. These tests act before that, so they do not
/// depend on how long the pause actually takes.
@Suite
@MainActor
struct AnnotationHistoryControllerTests {
    private final class Restorations: AnnotationHistoryControllerDelegate {
        func annotationHistoryDidRestore(_ drawing: PKDrawing) {}
    }

    private static func drawing(strokes count: Int) -> PKDrawing {
        PKDrawing(strokes: (0..<count).map { index in
            let row = CGFloat(20 + 30 * index)
            let points = [CGPoint(x: 20, y: row), CGPoint(x: 80, y: row)].enumerated().map { offset, location in
                PKStrokePoint(
                    location: location,
                    timeOffset: TimeInterval(offset),
                    size: CGSize(width: 10, height: 10),
                    opacity: 1,
                    force: 1,
                    azimuth: 0,
                    altitude: .pi / 2
                )
            }
            return PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: .now))
        })
    }

    @Test
    func undoRightAfterAChangeTakesBackThatChange() {
        let restorations = Restorations()
        let canvas = PKCanvasView()
        let history = AnnotationHistoryController()
        history.attach(to: canvas, delegate: restorations)

        canvas.drawing = Self.drawing(strokes: 1)
        history.drawingDidChange(from: PKDrawing())
        history.undo()

        #expect(canvas.drawing.strokes.isEmpty)
        #expect(history.canRedo)
    }

    @Test
    func redoAfterANewChangeKeepsThatChange() {
        let restorations = Restorations()
        let canvas = PKCanvasView()
        let history = AnnotationHistoryController()
        history.attach(to: canvas, delegate: restorations)
        canvas.drawing = Self.drawing(strokes: 1)
        history.drawingDidChange(from: PKDrawing())
        history.undo()
        #expect(history.canRedo)

        let newDrawing = Self.drawing(strokes: 2)
        canvas.drawing = newDrawing
        history.drawingDidChange(from: PKDrawing())
        history.redo()

        #expect(canvas.drawing.strokes.count == newDrawing.strokes.count)
        #expect(!history.canRedo)
        #expect(history.canUndo)
    }
}
#endif
