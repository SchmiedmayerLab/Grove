//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_length

public import Foundation
public import XCTest
private import XCTestExtensions


extension QuestionnaireSheetNavigator {
    /// The question the questionnaire asks under `linkId`.
    ///
    /// The question does not have to be on screen: everything on the returned value reads the
    /// live app, so it can be asked for before a condition elsewhere brings it into being.
    public func question(_ linkId: String) -> Question {
        Question(navigator: self, linkId: linkId)
    }
}


extension QuestionnaireSheetNavigator {
    /// One question of a questionnaire, and everything a test can do with it.
    ///
    /// Which members apply depends on what the question asks: ``select(_:timeout:file:line:)``
    /// and its neighbours answer a choice, ``enterText(_:file:line:)`` a free-text question,
    /// ``enterNumber(_:file:line:)`` a numeric one. Reaching for one that does not fit fails the
    /// test rather than quietly doing nothing. For a question kind the app brought itself, use
    /// ``element`` and query it directly.
    ///
    /// ## Topics
    ///
    /// ### Whether the Question Is Asked
    /// - ``isAsked``
    /// - ``waitUntilAsked(timeout:)``
    /// - ``waitUntilNoLongerAsked(timeout:)``
    ///
    /// ### Reading the Question
    /// - ``element``
    /// - ``scrollIntoView()``
    /// - ``text``
    /// - ``showsText(_:)``
    /// - ``progressIndicator``
    /// - ``blockingMark``
    /// - ``isMarkedAsBlocking``
    ///
    /// ### Answering a Choice
    /// - ``option(_:)``
    /// - ``isSelected(_:)``
    /// - ``select(_:timeout:file:line:)``
    /// - ``select(_:timeout:file:line:answeringFollowUp:)``
    /// - ``deselect(_:timeout:file:line:)``
    /// - ``answer(_:timeout:file:line:)``
    /// - ``chooseFromMenu(_:timeout:file:line:)``
    /// - ``enterOtherAnswer(_:labelled:file:line:)``
    ///
    /// ### Answering Text, Numbers, Dates and Files
    /// - ``enterText(_:file:line:)``
    /// - ``clearText(file:line:)``
    /// - ``enterNumber(_:file:line:)``
    /// - ``moveSlider(to:)``
    /// - ``fieldValue``
    /// - ``datePicker``
    /// - ``FileSource``
    /// - ``attachFile(from:file:line:)``
    /// - ``attachedFilenames``
    @MainActor
    public struct Question {
        /// Where a file answer comes from.
        public enum FileSource: String {
            /// The camera.
            case camera = "Take Photo"
            /// The photo library.
            case photoLibrary = "Select Photo"
            /// The Files app.
            case files = "Select File"
        }

        /// The `linkId` the questionnaire gives this question.
        public let linkId: String

        private let navigator: QuestionnaireSheetNavigator

        private var app: XCUIApplication {
            navigator.app
        }

        init(navigator: QuestionnaireSheetNavigator, linkId: String) {
            self.navigator = navigator
            self.linkId = linkId
        }

        /// Taps a control of this question and waits for its effect, bringing it onto the screen first.
        ///
        /// The renderer scrolls a page to the question it is asking about, so this only has work
        /// to do when a test reaches past where the participant is — in either direction: a page
        /// builds a row shortly before it shows it, so reaching a control is not touching it.
        @discardableResult
        fileprivate func tap(
            _ element: XCUIElement,
            timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout,
            until hasTakenEffect: () -> Bool
        ) -> Bool {
            navigator.waitUntilPageIsAtRest()
            navigator.scan { navigator.isReachable(element) }
            return navigator.tap(element, timeout: timeout, until: hasTakenEffect)
        }
    }
}


// MARK: Whether the Question Is Asked

extension QuestionnaireSheetNavigator.Question {
    /// The card the renderer draws the question in.
    ///
    /// One question is one card, so this is also the scope every other member queries within.
    /// A follow-up sheet can put a second copy of the same question on screen; this is the one
    /// on top.
    public var element: XCUIElement {
        app.otherElements.lastMatch(identifier: "Task:\(linkId)")
    }

    /// Whether the questionnaire is asking this question right now.
    ///
    /// A question a condition has switched off, one the questionnaire declares as hidden, and
    /// one on a page the participant has not reached are all equally not asked. One further down
    /// this page is not among them, and telling the two apart takes a scroll through the page.
    public var isAsked: Bool {
        scrollIntoView()
    }

    /// Waits until the question is being asked, scrolling the page to look for it.
    @discardableResult
    public func waitUntilAsked(timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if scrollIntoView() {
                return true
            }
        } while Date() < deadline
        return false
    }

    /// Waits until the question is no longer being asked.
    @discardableResult
    public func waitUntilNoLongerAsked(timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout) -> Bool {
        waitUntil(timeout: timeout) { !element.exists } && !scrollIntoView()
    }
}


// MARK: Reading the Question

extension QuestionnaireSheetNavigator.Question {
    /// Everything the question says: its title and subtitle, its footer, and any message the
    /// renderer has added beneath it.
    ///
    /// Choice options are buttons rather than text; ask ``isSelected(_:)`` about those.
    public var text: [String] {
        scrollIntoView()
        return lines.map(\.label)
    }

    /// The question's place in the run, on the questionnaires that asked for one to be shown.
    public var progressIndicator: XCUIElement {
        scrollIntoView()
        return element.staticTexts.matching(identifier: "QuestionProgress").firstMatch
    }

    /// The footer the renderer puts under a question that is keeping its page from continuing.
    ///
    /// It appears when the primary action is tapped on an unfinished page, and stays until the
    /// question is answered rather than fading, so a test never has to race it.
    public var blockingMark: XCUIElement {
        scrollIntoView()
        return element.descendants(matching: .any).matching(label: QuestionnaireSheetNavigator.blockingMarkLabel).firstMatch
    }

    /// Whether the question is marked as a reason its page cannot continue.
    public var isMarkedAsBlocking: Bool {
        blockingMark.exists
    }

    /// Scrolls the page until the question's card is on it, and reports whether it ever was.
    ///
    /// The members that read and answer the question do this first, so a test can reach further
    /// down a page than the participant has.
    @discardableResult
    public func scrollIntoView() -> Bool {
        navigator.scan { element.exists }
    }

    /// Whether `text` appears anywhere in the question's card.
    ///
    /// This is how a test reads a validation message: a rejected answer is explained in terms
    /// of the answer, right below the question.
    public func showsText(_ text: String) -> Bool {
        scrollIntoView()
        return element.descendants(matching: .any).matching(label: text).firstMatch.exists
    }
}


// MARK: Answering a Choice

extension QuestionnaireSheetNavigator.Question {
    /// The option titled `title`, whether or not it is selected.
    public func option(_ title: String) -> XCUIElement {
        element.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Option: \(title), ")).firstMatch
    }

    /// Whether the option titled `title` is selected.
    public func isSelected(_ title: String) -> Bool {
        scrollIntoView()
        return element.buttons.matching(label: "Option: \(title), Selected").firstMatch.exists
    }

    /// Selects the option titled `title`, unless it is already selected.
    ///
    /// Yes/no questions are choices too, with options titled `Yes` and `No`; ``answer(_:timeout:file:line:)``
    /// says the same thing in the caller's own terms.
    public func select(
        _ title: String,
        timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard !isSelected(title) else {
            return
        }
        scrollIntoView()
        let option = element.buttons.matching(label: "Option: \(title), Not Selected").firstMatch
        // The card can be on screen while the option is not: a long option list is realised a row
        // at a time, so reaching the question is not the same as reaching the answer.
        guard waitUntil(timeout: timeout, { option.exists }) || navigator.scan(for: { option.exists }) else {
            XCTFail("Question '\(linkId)' does not offer an option titled '\(title)'.", file: file, line: line)
            return
        }
        let selected = element.buttons.matching(label: "Option: \(title), Selected").firstMatch
        // The page moves on after a selection, so the question can be beneath the option's own questions, or gone from the
        // page together with the option; its answer is read back then, which scrolls to it.
        let tookEffect = tap(option, timeout: timeout) {
            !option.exists && (selected.exists || navigator.isTitled("Follow-Up: \(title)") || !element.exists)
        }
        // The follow-up sheet comes a moment after the question leaves; the answer is only read back once the page has
        // come to rest without it, so that reading it does not scroll a sheet on its way in.
        if tookEffect && !selected.exists {
            navigator.waitUntilPageIsAtRest()
        }
        let isFollowedUp = selected.exists || navigator.isTitled("Follow-Up: \(title)")
        XCTAssert(
            tookEffect && (isFollowedUp || isSelected(title)),
            "Question '\(linkId)' did not select option '\(title)'.",
            file: file,
            line: line
        )
    }

    /// Selects the option titled `title`, and answers the follow-up questions it opens.
    ///
    /// A choice option can carry questions of its own; selecting it presents them on a sheet,
    /// which the closure answers. The closure gets a navigator scoped to nothing in particular —
    /// the follow-up sheet is a questionnaire page like any other, primary action included.
    public func select(
        _ title: String,
        timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line,
        answeringFollowUp: (QuestionnaireSheetNavigator) -> Void
    ) {
        select(title, timeout: timeout, file: file, line: line)
        guard navigator.waitUntilTitled("Follow-Up: \(title)", timeout: timeout) else {
            XCTFail("Selecting '\(title)' on question '\(linkId)' did not open any follow-up questions.", file: file, line: line)
            return
        }
        answeringFollowUp(navigator)
    }

    /// Deselects the option titled `title`, if it is selected.
    public func deselect(
        _ title: String,
        timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard isSelected(title) else {
            return
        }
        scrollIntoView()
        let option = element.buttons.matching(label: "Option: \(title), Selected").firstMatch
        guard waitUntil(timeout: timeout, { option.exists }) else {
            XCTFail("Question '\(linkId)' does not offer an option titled '\(title)'.", file: file, line: line)
            return
        }
        let cleared = element.buttons.matching(label: "Option: \(title), Not Selected").firstMatch
        XCTAssert(
            tap(option, timeout: timeout) { cleared.exists },
            "Question '\(linkId)' did not clear option '\(title)'.",
            file: file,
            line: line
        )
    }

    /// Answers a yes/no question.
    public func answer(
        _ value: Bool,
        timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        select(value ? "Yes" : "No", timeout: timeout, file: file, line: line)
    }

    /// Picks `title` out of a drop-down question, unless it is already chosen.
    public func chooseFromMenu(
        _ title: String,
        timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        scrollIntoView()
        let dropDown = element.buttons.firstMatch
        guard waitUntil(timeout: timeout, { dropDown.exists }) else {
            XCTFail("Question '\(linkId)' has no drop-down.", file: file, line: line)
            return
        }
        // Nothing to choose, and a tap beside the menu could not be told from one on the item.
        guard dropDown.valueIfPresent != title else {
            return
        }
        // The menu is presented above the questionnaire rather than inside the question's card.
        let item = app.buttons.matching(label: title).firstMatch
        guard tap(dropDown, timeout: timeout, until: { item.exists }) else {
            XCTFail("The drop-down of question '\(linkId)' does not offer '\(title)'.", file: file, line: line)
            return
        }
        // Closing the menu is not enough: a tap beside the item closes it too. The page moves on after a selection, so the
        // question can be out of view.
        XCTAssert(
            navigator.tap(item, timeout: timeout) { !item.exists && scrollIntoView() && dropDown.valueIfPresent == title },
            "The drop-down of question '\(linkId)' did not take '\(title)'.",
            file: file,
            line: line
        )
    }

    /// Selects the free-text option of an open choice and writes `text` into it.
    ///
    /// - parameter text: What to write into the option's field.
    /// - parameter label: The option's title, which the questionnaire may have renamed.
    /// - parameter file: The test source file reported when the interaction fails.
    /// - parameter line: The test source line reported when the interaction fails.
    public func enterOtherAnswer(
        _ text: String,
        labelled label: String = "Other",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        select(label, file: file, line: line)
        // The search field of an autocomplete question is a text field as well.
        let field = element.textFields["OtherAnswer"]
        guard waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout, { field.exists }) else {
            XCTFail("Selecting '\(label)' on question '\(linkId)' did not offer a field to write in.", file: file, line: line)
            return
        }
        enter(text, into: field, file: file, line: line)
    }
}


// MARK: Answering Text, Numbers, Dates and Files

extension QuestionnaireSheetNavigator.Question {
    /// What the question's entry field currently holds, if it has one.
    public var fieldValue: String? {
        scrollIntoView()
        let field = element.textFields.firstMatch
        return field.exists ? field.value as? String : nil
    }

    /// The date picker of a date, time, or date-and-time question, opened from its pill.
    ///
    /// A calendar or wheel is a control the participant scrolls, and there is no short, reliable way
    /// to set one from a test — so this opens it and hands it over rather than pretending.
    public var datePicker: XCUIElement {
        scrollIntoView()
        let picker = app.datePickers.firstMatch
        if !picker.exists {
            // The row reads as one control, and its pill sits at the trailing end; a tap in the middle lands on
            // the label.
            let row = element.buttons.firstMatch
            navigator.waitUntilPageIsAtRest()
            navigator.scan { navigator.isReachable(row) }
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            XCTAssert(
                waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) { picker.exists },
                "Tapping the pill of question '\(linkId)' did not open a date picker."
            )
        }
        return picker
    }

    /// The files attached to the question so far, by filename.
    public var attachedFilenames: [String] {
        scrollIntoView()
        return lines.filter { $0.identifier == "FileAttachmentFilename" }.map(\.label)
    }

    /// Every text in the question's card, read off one snapshot of it.
    private var lines: [any XCUIElementSnapshot] {
        guard let card = try? element.snapshot() else {
            return []
        }
        return card.children.flatMap(\.staticTextsWithin)
    }

    /// Where a free-text answer is typed.
    ///
    /// A short answer is a text field and a long one a text view, so the question could be
    /// answered by either — asking for only one of them missed half the questions.
    private func freeTextField(file: StaticString, line: UInt) -> XCUIElement? {
        scrollIntoView()
        var editor: XCUIElement?
        waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) {
            editor = [element.textFields.firstMatch, element.textViews.firstMatch].first(where: \.exists)
            return editor != nil
        }
        if editor == nil {
            XCTFail("Question '\(linkId)' has no free-text field.", file: file, line: line)
        }
        return editor
    }

    /// Taps `field` so that it takes what is typed, unless it does already.
    private func focus(_ field: XCUIElement, file: StaticString, line: UInt) -> Bool {
        let focused = NSPredicate(format: "hasKeyboardFocus == YES")
        let isFocused = focused.evaluate(with: field) || tap(field) { focused.evaluate(with: field) }
        XCTAssert(isFocused, "The field of question '\(linkId)' did not gain keyboard focus.", file: file, line: line)
        return isFocused
    }

    /// Writes `text` into a free-text question and lets the keyboard go afterwards.
    public func enterText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let editor = freeTextField(file: file, line: line) else {
            return
        }
        enter(text, into: editor, file: file, line: line)
    }

    /// Taps `editor` behind the answer it holds, which focuses it with the insertion point there.
    ///
    /// XCTest taps a text view at the start of its text. A key such as ⌘↓ does not correct that dependably: while the
    /// software keyboard is up, the first key of a hardware keyboard can hide it and move nothing.
    ///
    /// An answer too long for its field ends beneath the fold, where the tap does not reach, and a tap on a word that the
    /// spell checker marks selects that word; what is typed or deleted then differs from what the caller expects, and the
    /// caller fails.
    private func focusBehindText(of editor: XCUIElement, file: StaticString, line: UInt) -> Bool {
        let focused = NSPredicate(format: "hasKeyboardFocus == YES")
        let action = navigator.primaryAction
        let bar = navigator.navigationBar
        // Low in the field, behind the last line. A tall field may reach beneath the bar with its top.
        let corner = CGVector(dx: 0.98, dy: 0.95)
        navigator.dismissKeyboard()
        navigator.waitUntilPageIsAtRest()
        let isCornerInReach = navigator.scan {
            guard editor.exists, editor.isHittable else {
                return false
            }
            let page = navigator.scrollablePage.frame
            let tapHeight = editor.frame.minY + corner.dy * editor.frame.height
            return tapHeight > (bar.exists ? bar.frame.maxY : page.minY) && tapHeight < min(page.maxY, action.exists ? action.frame.minY : page.maxY)
        }
        guard isCornerInReach else {
            XCTFail("The end of the field of question '\(linkId)' cannot be brought onto the screen.", file: file, line: line)
            return false
        }
        editor.coordinate(withNormalizedOffset: corner).tap()
        let isFocused = waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) { focused.evaluate(with: editor) }
        XCTAssert(isFocused, "The field of question '\(linkId)' did not gain keyboard focus.", file: file, line: line)
        return isFocused
    }

    /// Types `text` into `editor`, after what it holds, ends editing, and checks that the answer stays.
    private func enter(_ text: String, into editor: XCUIElement, file: StaticString, line: UInt) {
        guard let expected = type(text, into: editor, file: file, line: line) else {
            return
        }
        navigator.dismissKeyboard(file: file, line: line)
        if !editor.exists {
            scrollIntoView()
        }
        // A field can write its answer anew once editing ends, as one for numbers does, and be gone for a moment meanwhile.
        waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) { editor.valueIfPresent != nil }
        XCTAssertEqual(editor.valueIfPresent, expected, "The field of question '\(linkId)' did not keep its answer.", file: file, line: line)
        // An answer that reads like the placeholder reads the same once it is gone; the field is asked again.
        guard editor.elementType == .textField, expected == editor.placeholderValue else {
            return
        }
        XCTAssertEqual(focusedAnswer(of: editor, file: file, line: line), expected, "The field of question '\(linkId)' did not keep its answer.", file: file, line: line)
        navigator.dismissKeyboard(file: file, line: line)
    }

    /// Types `text` into `editor`, after what it holds, and waits until it is all there.
    ///
    /// An answer that reads like the placeholder is typed in two parts, so that the first part, which is shorter, shows
    /// that the keystrokes arrive before the last one completes the answer.
    ///
    /// - Returns: The whole answer that the field has to hold now, or `nil` if it does not.
    private func type(_ text: String, into editor: XCUIElement, file: StaticString, line: UInt) -> String? {
        guard let written = focusedAnswer(of: editor, file: file, line: line) else {
            return nil
        }
        // An answer already there reads differently from the placeholder, so only an empty field needs two parts.
        let readsLikePlaceholder = written.isEmpty && editor.elementType == .textField && text == editor.placeholderValue
        guard !readsLikePlaceholder || text.count > 1 else {
            XCTFail("'\(text)' is the one-character placeholder of question '\(linkId)', so nothing shows whether it was typed.", file: file, line: line)
            return nil
        }
        let parts = readsLikePlaceholder ? [String(text.dropLast()), String(text.suffix(1))] : [text]
        var expected = written
        for part in parts {
            editor.typeText(part)
            expected += part
            // The keyboard hands the text over key by key, and is not done when `typeText` returns.
            guard waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout, { editor.valueIfPresent == expected }) else {
                XCTFail(
                    "The field of question '\(linkId)' did not take '\(text)', it holds '\(editor.valueIfPresent ?? "nothing, it is gone")'.",
                    file: file,
                    line: line
                )
                return nil
            }
        }
        return expected
    }

    /// Focuses `editor` behind its answer and returns the answer.
    ///
    /// An empty text field can read as its placeholder, as one that holds the placeholder as its answer does. Such a field
    /// is told apart by a digit typed behind the answer, which shows what precedes it, and deleted again.
    private func focusedAnswer(of editor: XCUIElement, file: StaticString, line: UInt) -> String? {
        var held: String?
        waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) {
            held = editor.valueIfPresent
            return held != nil
        }
        guard let reading = held else {
            XCTFail("The field of question '\(linkId)' is gone.", file: file, line: line)
            return nil
        }
        let placeholder = editor.elementType == .textField ? editor.placeholderValue ?? "" : ""
        guard !placeholder.isEmpty, reading == placeholder else {
            let isFocused = reading.isEmpty ? focus(editor, file: file, line: line) : focusBehindText(of: editor, file: file, line: line)
            return isFocused ? reading : nil
        }
        guard focusBehindText(of: editor, file: file, line: line) else {
            return nil
        }
        editor.typeText("0")
        var answer: String?
        waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) {
            answer = ["", placeholder].first { editor.valueIfPresent == $0 + "0" }
            return answer != nil
        }
        guard let answer else {
            // Without the digit, a deletion would take a character of the answer.
            XCTFail("The field of question '\(linkId)' did not take a digit; it holds '\(editor.valueIfPresent ?? "nothing")'.", file: file, line: line)
            return nil
        }
        // The field reads as before once the digit is gone; an empty one being edited can also read as nothing.
        editor.typeText(XCUIKeyboardKey.delete.rawValue)
        let readings: Set = answer.isEmpty ? ["", placeholder] : [placeholder]
        guard waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout, { editor.valueIfPresent.map(readings.contains) ?? false }) else {
            XCTFail(
                "The field of question '\(linkId)' did not take the deletion of the digit, it holds '\(editor.valueIfPresent ?? "nothing, it is gone")'.",
                file: file,
                line: line
            )
            return nil
        }
        return answer
    }

    /// Empties a free-text question, so that the next ``enterText(_:file:line:)`` replaces the
    /// answer rather than adding to it.
    ///
    /// Selecting the answer and deleting the selection takes a hardware keyboard the simulator
    /// may not have, and quietly deleted a single character when it did not; both editors are
    /// emptied a keystroke per character instead.
    public func clearText(file: StaticString = #filePath, line: UInt = #line) {
        guard let editor = freeTextField(file: file, line: line), let answer = focusedAnswer(of: editor, file: file, line: line) else {
            return
        }
        // An empty text field reads as nothing or as its placeholder, as an answer that is only partly deleted can when
        // the placeholder begins it. Such an answer is deleted down to a shorter part of the placeholder first.
        let placeholder = editor.elementType == .textField ? editor.placeholderValue ?? "" : ""
        let empty: Set = ["", placeholder]
        var steps = [(deletions: answer.count, readings: empty)]
        if !placeholder.isEmpty, answer.hasPrefix(placeholder) {
            guard placeholder.count > 1 else {
                XCTFail("The answer of question '\(linkId)' begins with its one-character placeholder, so nothing shows whether it was deleted.", file: file, line: line)
                return
            }
            steps = [(answer.count - placeholder.count + 1, [String(placeholder.dropLast())]), (placeholder.count - 1, empty)]
        }
        for step in steps where step.deletions > 0 {
            editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: step.deletions))
            guard waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout, { editor.valueIfPresent.map(step.readings.contains) == true }) else {
                XCTFail(
                    "The free-text field for question '\(linkId)' was not emptied, it holds '\(editor.valueIfPresent ?? "nothing, it is gone")'.",
                    file: file,
                    line: line
                )
                return
            }
        }
        navigator.dismissKeyboard()
        waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) { editor.valueIfPresent != nil }
        XCTAssert(
            editor.valueIfPresent.map(empty.contains) ?? false,
            "The free-text field for question '\(linkId)' did not stay empty, it holds '\(editor.valueIfPresent ?? "nothing")'.",
            file: file,
            line: line
        )
    }

    /// Enters `value` into a numeric question that is drawn as a field.
    public func enterNumber(_ value: Double, file: StaticString = #filePath, line: UInt = #line) {
        scrollIntoView()
        let field = element.textFields.firstMatch
        guard waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout, { field.exists }) else {
            XCTFail("Question '\(linkId)' has no numeric field.", file: file, line: line)
            return
        }
        // Written as the field itself writes a number.
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 10
        enter(formatter.string(from: NSNumber(value: value)) ?? "\(value)", into: field, file: file, line: line)
    }

    /// Moves a numeric question that is drawn as a slider, where 0 is its minimum and 1 its maximum.
    public func moveSlider(to position: Double) {
        scrollIntoView()
        navigator.waitUntilPageIsAtRest()
        element.sliders.firstMatch.adjust(toNormalizedSliderPosition: position)
    }

    /// Opens the question's file picker and chooses `source`, which has to present the picker of that source.
    ///
    /// Only the photo library is checked by what it presents, the `Photos` view. The camera and the Files app cover the
    /// questionnaire, so for them the question's file picker button has to stop being reachable.
    public func attachFile(from source: FileSource, file: StaticString = #filePath, line: UInt = #line) {
        scrollIntoView()
        let button = element.buttons["FilePickerButton"]
        let option = app.buttons.matching(label: source.rawValue).firstMatch
        // The menu item exists from the moment the menu opens, but its label takes a moment to settle.
        guard tap(button, until: { option.exists }) else {
            XCTFail("The file picker of question '\(linkId)' does not offer '\(source.rawValue)'.", file: file, line: line)
            return
        }
        let isPresented = {
            source == .photoLibrary ? app.otherElements["Photos"].exists : !button.isHittable
        }
        XCTAssert(
            navigator.tap(option) { !option.exists && isPresented() },
            "Tapping '\(source.rawValue)' did not present its picker.",
            file: file,
            line: line
        )
    }
}


extension QuestionnaireSheetNavigator {
    /// Ends editing with a tap on the navigation bar, the one spot never under a field or the keyboard.
    ///
    /// A field can be edited without a keyboard on screen: while the keyboard is on its way, or with a hardware keyboard.
    public func dismissKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        let focused = NSPredicate(format: "hasKeyboardFocus == YES")
        let isEditing = {
            app.keyboards.firstMatch.exists || [app.textFields, app.textViews].contains { $0.matching(focused).firstMatch.exists }
        }
        guard isEditing() else {
            return
        }
        navigationBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(
            waitUntil(timeout: Self.defaultTimeout) { !isEditing() },
            "A tap on the navigation bar did not end editing.",
            file: file,
            line: line
        )
    }
}
