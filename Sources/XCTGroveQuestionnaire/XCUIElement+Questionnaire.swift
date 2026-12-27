//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import XCTest


extension XCUIElementQuery {
    /// The elements whose accessibility label is exactly `label`.
    ///
    /// The renderer identifies what a test needs to find and labels what it needs to read; a
    /// query by label is the second of those, and is spelled out rather than left to the
    /// subscript, which will happily match an identifier instead.
    func matching(label: String) -> XCUIElementQuery {
        matching(NSPredicate(format: "label == %@", label))
    }

    /// The last element carrying `identifier`.
    ///
    /// A questionnaire keeps every page it has pushed, and a follow-up question stacks a sheet
    /// on top of them all, so several pages answer to the same identifier at once. The one the
    /// participant can see is the last.
    func lastMatch(identifier: String) -> XCUIElement {
        let matches = matching(identifier: identifier)
        return matches.element(boundBy: max(matches.count - 1, 0))
    }
}


extension XCUIElement {
    /// What the element holds, or `nil` while it is not there.
    ///
    /// Asking a missing element for its `value` fails the test, and a field can be gone for a moment while its page moves.
    /// An empty text view has no value, which reads as an empty text here.
    var valueIfPresent: String? {
        guard let snapshot = try? snapshot() else {
            return nil
        }
        return snapshot.value == nil ? "" : snapshot.value as? String
    }

    /// Taps the middle of the element.
    ///
    /// `tap()` leaves the point to XCTest. When SwiftUI lists a button's text beneath the button, as it can after the
    /// keyboard has gone, XCTest picks a corner of the frame, which lies outside a button with round ends.
    func tapMiddle() {
        coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
}


extension XCUIElementSnapshot {
    /// The identifiers of the questions beneath this element, in order.
    @MainActor var taskIdentifiersWithin: [String] {
        (identifier.hasPrefix("Task:") ? [identifier] : []) + children.flatMap(\.taskIdentifiersWithin)
    }

    /// This element if it is a static text, then every static text beneath it, depth first: the
    /// order in which a `staticTexts` query lists them.
    @MainActor var staticTextsWithin: [any XCUIElementSnapshot] {
        (elementType == .staticText ? [self] : []) + children.flatMap(\.staticTextsWithin)
    }

    /// The static texts among ``staticTextsWithin`` that are not part of a button.
    @MainActor var staticTextsOutsideButtons: [any XCUIElementSnapshot] {
        guard elementType != .button else {
            return []
        }
        return (elementType == .staticText ? [self] : []) + children.flatMap(\.staticTextsOutsideButtons)
    }
}
