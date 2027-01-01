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


/// Answers a `QuestionnaireSheet` from a UI test.
///
/// A navigator is a handle on the running app rather than a snapshot of it: every member reads the
/// questionnaire as it is at that moment, so one navigator lasts a whole run — across pages,
/// follow-up sheets, and the completion page.
///
/// ```swift
/// let questionnaire = QuestionnaireSheetNavigator(app)
/// app.buttons["Answer the GAD-7"].tap()
/// XCTAssert(questionnaire.waitUntilPresented())
///
/// questionnaire.question("q1").select("Several days")
/// questionnaire.question("q2").select("Not at all")
/// questionnaire.submit()
/// questionnaire.finish()
/// ```
///
/// Everything here is driven through the accessibility identifiers and labels the renderer
/// publishes, so the same code works against any questionnaire, however it was authored.
///
/// ## Topics
///
/// ### Finding the Questionnaire
/// - ``isPresented``
/// - ``waitUntilPresented(timeout:)``
/// - ``waitUntilDismissed(timeout:)``
/// - ``section``
///
/// ### Reading the Page
/// - ``pageTitle``
/// - ``progressBar``
/// - ``progress``
/// - ``isTitled(_:)``
/// - ``waitUntilTitled(_:timeout:)``
/// - ``navigationBar``
/// - ``navigationBarShows(_:)``
/// - ``sectionIntro``
/// - ``progressIndicator``
/// - ``visibleText``
/// - ``showsText(_:)``
///
/// ### The Questions
/// - ``question(_:)``
/// - ``Question``
///
/// ### The Primary Action
/// - ``primaryAction``
/// - ``Action``
/// - ``offeredAction``
/// - ``Readiness``
/// - ``readiness``
/// - ``isReadyToAdvance``
/// - ``waitUntilReadiness(_:timeout:)``
/// - ``waitUntilOffering(_:timeout:)``
///
/// ### Moving Through the Questionnaire
/// - ``advance(toQuestion:timeout:file:line:)``
/// - ``submit(timeout:file:line:)``
/// - ``tapPrimaryAction(timeout:file:line:until:)``
/// - ``goBack(timeout:file:line:)``
/// - ``scrollDown()``
///
/// ### Finishing
/// - ``completionPage``
/// - ``isAtCompletionPage``
/// - ``waitUntilAtCompletionPage(timeout:)``
/// - ``finish(timeout:file:line:)``
///
/// ### Leaving Early
/// - ``closeButton``
/// - ``ExitChoice``
/// - ``isShowingExitConfirmation``
/// - ``exitOption(_:)``
/// - ``close(timeout:file:line:)``
/// - ``close(choosing:timeout:file:line:)``
/// - ``closeDiscardingAnswers(timeout:file:line:)``
@MainActor
public struct QuestionnaireSheetNavigator {
    /// What the primary action is currently offering to do.
    ///
    /// The renderer floats one button over the bottom of every page, and what it says is a fact
    /// about where the page sits in the questionnaire.
    public enum Action: String {
        /// More pages follow this one.
        case `continue` = "Continue"
        /// The last page of a questionnaire whose answers are handed to the app.
        case submit = "Submit"
        /// The app has the answers and has not finished with them yet.
        case submitting = "Submitting…"
        /// The last page of a questionnaire that hands nothing off, and the completion page's own button.
        case done = "Done"
    }

    /// What a page reports about the answers it is holding.
    public enum Readiness: String {
        /// Every question that has to be answered is answered, and every answer passes its rules.
        case ready = "Ready"
        /// Something on the page is missing or invalid.
        case incomplete = "Incomplete"
    }

    /// What the participant can choose when they close a questionnaire that holds answers.
    public enum ExitChoice: String {
        /// Offered in place of discarding when every remaining question has been answered.
        case submitAnswers = "Submit Answers"
        /// Leaves, and throws the answers away.
        case discardAnswers = "Discard Answers"
        /// Stays on the page.
        case keepAnswering = "Keep Answering"
    }

    /// What the renderer writes under a question that keeps its page from continuing.
    static let blockingMarkLabel = "Answer this question to continue"

    /// How long the navigator waits for the app to catch up, unless a call says otherwise.
    public static let defaultTimeout: TimeInterval = 10

    /// The app the questionnaire is being answered in.
    public let app: XCUIApplication

    /// Creates a navigator for the questionnaire presented in `app`.
    public init(_ app: XCUIApplication) {
        self.app = app
    }
}


// MARK: Finding the Questionnaire

extension QuestionnaireSheetNavigator {
    /// The navigation stack that owns the complete questionnaire run.
    var questionnaireRoot: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireNavStack").firstMatch
    }

    /// The scrolling content of the section on screen.
    ///
    /// A section is drawn as a `Form`, whose element type differs between OS versions, so this
    /// deliberately matches any element type.
    public var section: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireSection").firstMatch
    }

    /// The element that scrolls the current page.
    ///
    /// SwiftUI can omit a `Form`'s accessibility identifier when the form is the sole page in its
    /// navigation stack. The stack remains a collection view in that case and provides the same
    /// scrolling surface.
    var scrollablePage: XCUIElement {
        section.exists ? section : questionnaireRoot
    }

    /// Whether any page of the questionnaire — a section, or the completion page — is on screen.
    public var isPresented: Bool {
        questionnaireRoot.exists
    }

    /// Waits until the questionnaire is on screen and the sheet has come to rest.
    ///
    /// A sheet an app presents on its own — from a task, or at launch — is still sliding up when it first
    /// appears, and nothing waits for it the way XCTest waits after a tap.
    @discardableResult
    public func waitUntilPresented(timeout: TimeInterval = Self.defaultTimeout) -> Bool {
        waitUntil(timeout: timeout) { isPresented } && questionnaireRoot.waitUntilSettled(timeout: timeout)
    }

    /// Waits until the questionnaire has gone, which is what a handed-off or discarded run looks like.
    @discardableResult
    public func waitUntilDismissed(timeout: TimeInterval = Self.defaultTimeout) -> Bool {
        waitUntil(timeout: timeout) { !isPresented }
    }
}


// MARK: Reading the Page

extension QuestionnaireSheetNavigator {
    /// The navigation bar of the page on screen.
    ///
    /// A questionnaire runs in a navigation stack of its own, and a follow-up question stacks a
    /// second one on top, so the last of those stacks carries the bar the participant can see. The
    /// app's own bars, behind the sheet, are not in the running.
    public var navigationBar: XCUIElement {
        let stacks = app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireNavStack")
        return (stacks.allElementsBoundByIndex.last ?? app).navigationBars.firstMatch
    }

    /// The page's own title, at the head of its content on a run without a progress bar; with one, the
    /// navigation bar names the page, and ``isTitled(_:)`` reads whichever of the two is showing.
    public var pageTitle: XCUIElement {
        app.staticTexts.lastMatch(identifier: "PageTitle")
    }

    /// The section's own text, above the questions, on every page whose section carries one.
    public var sectionIntro: XCUIElement {
        app.staticTexts["SectionIntro"]
    }

    /// The first "Question n of m" on the page, on the questionnaires that asked to be counted.
    ///
    /// Every question carries its own; ask ``Question/progressIndicator`` about a particular one.
    public var progressIndicator: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "QuestionProgress").firstMatch
    }

    /// Everything the page currently says, top to bottom.
    ///
    /// Choice options are buttons rather than text, so they are not in here; ask the question
    /// they belong to about those.
    public var visibleText: [String] {
        pageLines.map(\.label)
    }

    /// Whether `text` appears anywhere on the page, above or below the fold.
    public func showsText(_ text: String) -> Bool {
        scan { scrollablePage.staticTexts.matching(label: text).firstMatch.exists }
    }

    /// Whether the navigation bar carries `text`.
    ///
    /// The bar takes the page's title over only once the page has scrolled past it; a test that
    /// has not scrolled asks ``isTitled(_:)`` instead.
    public func navigationBarShows(_ text: String) -> Bool {
        navigationBar.staticTexts.matching(label: text).firstMatch.exists
    }

    /// Whether the page on screen is named `title`, at the head of its content or in the bar.
    ///
    /// The renderer names a page by a short name (SDC `shortText`) alone: the sole group's if the
    /// page has one, else the section's, else the questionnaire's own title. The questionnaire's
    /// title is shown under the name wherever it is not already the name.
    public func isTitled(_ title: String) -> Bool {
        let pageTitle = pageTitle
        return pageTitle.exists && pageTitle.label == title || navigationBarShows(title)
    }

    /// Waits until the page on screen is named `title`.
    ///
    /// The page is looked up afresh on every check: a follow-up sheet brings a page of its own,
    /// which is not there yet when the wait begins.
    @discardableResult
    public func waitUntilTitled(_ title: String, timeout: TimeInterval = Self.defaultTimeout) -> Bool {
        waitUntil(timeout: timeout) { isTitled(title) }
    }

    /// Scrolls the page down by roughly one screen.
    ///
    /// There is no counterpart: dragging a page down that has nowhere left to go takes the sheet
    /// with it, so scrolling back up belongs to the scan, which knows where to stop.
    public func scrollDown() {
        app.swipeUp()
    }

    /// The old name of ``waitUntilTitled(_:timeout:)``, from when only the bar named a page.
    @available(*, deprecated, renamed: "waitUntilTitled(_:timeout:)")
    @discardableResult
    public func waitUntilNavigationBarShows(_ text: String, timeout: TimeInterval = Self.defaultTimeout) -> Bool {
        waitUntilTitled(text, timeout: timeout)
    }

    /// The action floats over every page, so there is nothing left to scroll to.
    @available(*, deprecated, message: "The primary action is always on screen.")
    @discardableResult
    public func scrollToPrimaryAction() -> Bool {
        primaryAction.exists
    }
}


// MARK: The Primary Action

extension QuestionnaireSheetNavigator {
    /// The one prominent button floating over the foot of the page on screen.
    ///
    /// Every page in the stack keeps its own, and a follow-up question stacks another sheet on
    /// top of them all, so the last match is the one the participant can reach. It stays at the foot
    /// of the screen while the keyboard is up, under it, so the taps below let the keyboard go first;
    /// a number field also only writes its answer once it lets the keyboard go.
    public var primaryAction: XCUIElement {
        app.buttons.lastMatch(identifier: "PrimaryAction")
    }

    /// What the primary action is offering to do, read from what it says.
    public var offeredAction: Action? {
        Action(rawValue: primaryAction.label)
    }

    /// What the page reports about the answers it is holding.
    ///
    /// The button stays enabled either way — it has to be, to be able to explain what is
    /// missing — so readiness rides on the accessibility value rather than on `isEnabled`.
    public var readiness: Readiness? {
        (primaryAction.value as? String).flatMap(Readiness.init(rawValue:))
    }

    /// Whether the page would move on if the primary action were tapped now.
    public var isReadyToAdvance: Bool {
        readiness == .ready
    }

    /// The primary action read in one go, or `nil` while there is none.
    ///
    /// A wait looks before the button is there and while a page is leaving; reading a missing button's
    /// label or value would fail the test rather than keep waiting.
    private var primaryActionAsItStands: (any XCUIElementSnapshot)? {
        try? primaryAction.snapshot()
    }

    /// Waits until the page reports `readiness`.
    @discardableResult
    public func waitUntilReadiness(_ readiness: Readiness, timeout: TimeInterval = Self.defaultTimeout) -> Bool {
        waitUntil(timeout: timeout) { (primaryActionAsItStands?.value as? String) == readiness.rawValue }
    }

    /// Waits until the primary action offers `action`.
    @discardableResult
    public func waitUntilOffering(_ action: Action, timeout: TimeInterval = Self.defaultTimeout) -> Bool {
        waitUntil(timeout: timeout) { primaryActionAsItStands?.label == action.rawValue }
    }
}


// MARK: Tapping

extension QuestionnaireSheetNavigator {
    /// Which page is in front: how many sheets there are and which questions the frontmost page asks, or `nil` while the
    /// page cannot be read.
    ///
    /// What a page says is left out, because it changes on a page that stays: a running stopwatch counts, and the primary
    /// action reads `Submitting…` while the answers are handed over. An alert is no other page either.
    private var pageInFront: [String]? { // swiftlint:disable:this discouraged_optional_collection
        let sheets = app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireNavStack")
        let count = sheets.count
        let page = try? sheets.element(boundBy: max(count - 1, 0)).snapshot()
        guard page != nil || count == 0 else {
            return nil
        }
        return [String(count)] + (page?.taskIdentifiersWithin ?? [])
    }

    /// Taps `element` once and waits for what the tap is meant to do.
    ///
    /// The tap is not repeated: a control that needs a second tap has failed the participant.
    ///
    /// - Parameters:
    ///   - element: What to tap.
    ///   - timeout: How long the tap gets to take effect, in seconds.
    ///   - hasTakenEffect: What shows that the tap has arrived; evaluated again at every check.
    /// - Returns: Whether the tap took effect.
    @_spi(TestingSupport)
    @discardableResult
    public func tap(
        _ element: XCUIElement,
        timeout: TimeInterval = Self.defaultTimeout,
        until hasTakenEffect: () -> Bool
    ) -> Bool {
        element.tap()
        return waitUntil(timeout: timeout, hasTakenEffect)
    }

    /// Taps `element`, which leaves the page, and returns whether another page came to the front.
    private func tapToChangePage(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        waitUntilPageIsAtRest()
        guard let before = pageInFront else {
            return false
        }
        element.tapMiddle()
        return waitUntil(timeout: timeout) { pageInFront.map { $0 != before } == true }
    }

    /// Taps `element`, which hands the answers over, and returns whether the sheet closed or the completion page came up.
    ///
    /// An alert, such as the one for a refused submission, is neither.
    private func tapToHandOver(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        waitUntilPageIsAtRest()
        let sheets = app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireNavStack")
        let sheetsBefore = sheets.count
        let wasAtCompletionPage = isAtCompletionPage
        element.tapMiddle()
        return waitUntil(timeout: timeout) { sheets.count < sheetsBefore || (!wasAtCompletionPage && isAtCompletionPage) }
    }
}


// MARK: Moving Through the Questionnaire

extension QuestionnaireSheetNavigator {
    /// Moves on to the next page, once the page reports itself ready.
    ///
    /// `Continue` has to bring another page to the front. `Submit` and `Done` have to close the page or show the
    /// completion page; an alert, such as the one for a refused submission, fails.
    ///
    /// Without a destination, another page counts as in front once the sheets or the questions on the frontmost page
    /// differ; a page that reveals or scrolls its own questions can also differ. A test that knows the next page names
    /// a question of it.
    ///
    /// - Parameters:
    ///   - destination: The `linkId` of a question that the next page asks and this one does not.
    ///   - timeout: How long the page gets to become ready, and the tap to take effect, in seconds.
    ///   - file: The file that a failure is reported in; the caller's by default.
    ///   - line: The line that a failure is reported at; the caller's by default.
    public func advance(
        toQuestion destination: String? = nil,
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        dismissKeyboard()
        guard waitUntilReadiness(.ready, timeout: timeout) else {
            XCTFail("The page is not ready to advance; it reports '\(readiness?.rawValue ?? "nothing")'.", file: file, line: line)
            return
        }
        // A submission in progress reads `Submitting…` and is disabled; a tap on it shows nothing about the tap.
        guard let action = offeredAction, action != .submitting, primaryAction.isEnabled else {
            XCTFail("The primary action reads '\(primaryAction.label)' and does not take a tap now.", file: file, line: line)
            return
        }
        guard action == .continue else {
            if let destination {
                XCTFail("The page offers '\(action.rawValue)', so it cannot lead to '\(destination)'.", file: file, line: line)
                return
            }
            XCTAssert(
                tapToHandOver(primaryAction, timeout: timeout),
                "Tapping the primary action did not close the page or show the completion page.",
                file: file,
                line: line
            )
            return
        }
        if let destination, question(destination).element.exists {
            XCTFail("This page asks '\(destination)' already, so it cannot show that the next page came.", file: file, line: line)
            return
        }
        XCTAssert(tapToChangePage(primaryAction, timeout: timeout), "Tapping the primary action did not change the page.", file: file, line: line)
        if let destination {
            XCTAssert(
                question(destination).waitUntilAsked(timeout: timeout),
                "Tapping the primary action did not bring the page that asks '\(destination)'.",
                file: file,
                line: line
            )
        }
    }

    /// Hands the answers to the app, having checked that this really is the last page.
    public func submit(
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let action = offeredAction, action == .submit || action == .done else {
            XCTFail("The page offers '\(primaryAction.label)', not Submit or Done.", file: file, line: line)
            return
        }
        advance(timeout: timeout, file: file, line: line)
    }

    /// Taps the primary action whatever state the page is in, and waits for `hasTakenEffect`.
    ///
    /// Tapping an unfinished page is how a test reaches the marks: the renderer answers the tap
    /// by marking every question that blocks the page and bringing the first of them into view.
    /// On an unfinished page this returns once the page has come to rest there.
    ///
    /// - Parameters:
    ///   - timeout: How long the tap gets to take effect, in seconds.
    ///   - hasTakenEffect: What the tap brings about on this page, such as a mark or an alert; evaluated again at every check.
    ///     It has to be false before the tap.
    ///   - file: The file that a failure is reported in; the caller's by default.
    ///   - line: The line that a failure is reported at; the caller's by default.
    public func tapPrimaryAction(
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line,
        until hasTakenEffect: () -> Bool
    ) {
        dismissKeyboard()
        // An effect that holds already, such as a mark from an earlier tap, cannot show that this tap arrived.
        guard !hasTakenEffect() else {
            XCTFail("The effect of tapping the primary action holds before the tap; name one that only the tap brings about.", file: file, line: line)
            return
        }
        let isIncomplete = readiness == .incomplete
        primaryAction.tapMiddle()
        XCTAssert(waitUntil(timeout: timeout, hasTakenEffect), "Tapping the primary action did not have its effect.", file: file, line: line)
        guard isIncomplete else {
            return
        }
        // The renderer lets the marks grow in for 350 ms before it scrolls, and XCTest does not wait for that.
        Thread.sleep(forTimeInterval: 0.4)
        waitUntilPageIsAtRest()
    }

    /// Returns to the previous page.
    ///
    /// The completion page has no way back, and neither has a questionnaire in `sequential`
    /// entry mode; both hide the button, and this says so rather than guessing.
    public func goBack(
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // The app's own bars behind the sheet carry back buttons too, out of reach; only a hittable one will do.
        let backButtons = app.navigationBars.buttons.matching(identifier: "BackButton")
        var backButton: XCUIElement?
        waitUntil(timeout: timeout) {
            backButton = backButtons.allElementsBoundByIndex.last { $0.isHittable }
            return backButton != nil
        }
        guard let backButton else {
            XCTFail("The questionnaire offers no way back from this page.", file: file, line: line)
            return
        }
        XCTAssert(tapToChangePage(backButton, timeout: timeout), "Tapping the back button did not leave the page.", file: file, line: line)
    }
}


// MARK: Finishing

extension QuestionnaireSheetNavigator {
    /// The page a questionnaire ends on, when it was asked for one.
    public var completionPage: XCUIElement {
        app.otherElements["GroveQuestionnaireCompletionPage"]
    }

    /// Whether the completion page is the page on screen.
    public var isAtCompletionPage: Bool {
        completionPage.exists
    }

    /// Waits until the completion page is on screen.
    @discardableResult
    public func waitUntilAtCompletionPage(timeout: TimeInterval = Self.defaultTimeout) -> Bool {
        waitUntil(timeout: timeout) { isAtCompletionPage }
    }

    /// Taps `Done` on the completion page, which is what finally hands the answers over.
    public func finish(
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard waitUntilAtCompletionPage(timeout: timeout) else {
            XCTFail("The questionnaire is not at its completion page.", file: file, line: line)
            return
        }
        XCTAssert(
            tapToHandOver(primaryAction, timeout: timeout),
            "Tapping the completion page's button did not close the questionnaire.",
            file: file,
            line: line
        )
    }
}


// MARK: Leaving Early

extension QuestionnaireSheetNavigator {
    /// The Close button of the page on screen.
    public var closeButton: XCUIElement {
        app.buttons.lastMatch(identifier: "CloseQuestionnaire")
    }

    /// Whether the confirmation the Close button puts in the way of losing answers is on screen.
    ///
    /// Keyed on Discard rather than Keep Answering: presented as a popover the confirmation
    /// drops its cancel button, because tapping outside is what dismisses a popover.
    public var isShowingExitConfirmation: Bool {
        exitOption(.discardAnswers).exists
    }

    /// One of the choices the exit confirmation offers.
    ///
    /// ``ExitChoice/submitAnswers`` is only there when there is nothing left to answer, and
    /// ``ExitChoice/keepAnswering`` only when the confirmation is not a popover — use
    /// ``keepAnswering(timeout:file:line:)`` rather than tapping it directly.
    public func exitOption(_ choice: ExitChoice) -> XCUIElement {
        app.buttons.matching(label: choice.rawValue).firstMatch
    }

    /// Dismisses the exit confirmation, leaving the answers as they are.
    public func keepAnswering(
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let option = exitOption(.keepAnswering)
        // The confirmation's buttons arrive together, so one that is up without this button is a popover.
        guard waitUntil(timeout: timeout, { option.exists || isShowingExitConfirmation }) else {
            XCTFail("The questionnaire is not asking whether to close.", file: file, line: line)
            return
        }
        if option.exists {
            option.tap()
        } else {
            // A popover has no cancel button; tapping away from it is the way back.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        }
        XCTAssert(
            waitUntil(timeout: timeout) { !isShowingExitConfirmation && !option.exists },
            "The exit confirmation stayed.",
            file: file,
            line: line
        )
    }

    /// Closes a questionnaire that has nothing to lose, which leaves without asking anything.
    public func close(timeout: TimeInterval = Self.defaultTimeout, file: StaticString = #filePath, line: UInt = #line) {
        let isAsking = { isShowingExitConfirmation || exitOption(.keepAnswering).exists }
        closeAndWait(timeout: timeout, until: isAsking, file: file, line: line)
        if isAsking() {
            XCTFail("The questionnaire asked before closing; use close(choosing:) to answer it.", file: file, line: line)
        }
    }

    /// Taps Close and answers the confirmation with `choice`.
    ///
    /// The questionnaire has to close after ``ExitChoice/discardAnswers``, close or show its completion page after
    /// ``ExitChoice/submitAnswers``, and stay with the confirmation gone after ``ExitChoice/keepAnswering``.
    public func close(
        choosing choice: ExitChoice,
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let option = exitOption(choice)
        // A confirmation presented as a popover offers no Keep Answering; tapping away from it is the way back.
        let isOffered = { option.exists || (choice == .keepAnswering && isShowingExitConfirmation) }
        guard tap(closeButton, timeout: timeout, until: isOffered) else {
            XCTFail("The exit confirmation does not offer '\(choice.rawValue)'.", file: file, line: line)
            return
        }
        switch choice {
        case .discardAnswers:
            discardAnswers(timeout: timeout, file: file, line: line)
        case .keepAnswering:
            keepAnswering(timeout: timeout, file: file, line: line)
        case .submitAnswers:
            // The confirmation goes before the answers are handed over, which closes the questionnaire or shows its completion page.
            let sheets = app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireNavStack")
            let sheetsBefore = sheets.count
            XCTAssert(
                tap(option, timeout: timeout) { !option.exists && (sheets.count < sheetsBefore || isAtCompletionPage) },
                "Submitting the answers did not close the questionnaire or show its completion page.",
                file: file,
                line: line
            )
        }
    }

    /// Taps Discard in the confirmation, which has to close the questionnaire as well.
    private func discardAnswers(timeout: TimeInterval, file: StaticString, line: UInt) {
        let discard = exitOption(.discardAnswers)
        let sheets = app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireNavStack")
        let sheetsBefore = sheets.count
        XCTAssert(
            tap(discard, timeout: timeout) { !discard.exists && sheets.count < sheetsBefore },
            "Discarding the answers did not close the questionnaire.",
            file: file,
            line: line
        )
    }

    /// Closes the questionnaire, throwing away whatever has been entered.
    ///
    /// The renderer only asks when there is something to lose, so this answers the confirmation
    /// when it appears and simply leaves when it does not — which is what a test that is only
    /// passing through a questionnaire wants.
    ///
    /// - Parameters:
    ///   - timeout: How long to give the confirmation to appear, or the sheet to go.
    ///   - file: The file that a failure is reported in; the caller's by default.
    ///   - line: The line that a failure is reported at; the caller's by default.
    public func closeDiscardingAnswers(
        timeout: TimeInterval = Self.defaultTimeout,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let discard = exitOption(.discardAnswers)
        closeAndWait(timeout: timeout, until: { discard.exists }, file: file, line: line)
        if discard.exists {
            discardAnswers(timeout: timeout, file: file, line: line)
        }
    }

    /// Taps Close, and waits until either the sheet it closes has gone or `isAsking` holds.
    ///
    /// Waiting for a confirmation that never comes would take the whole timeout; a sheet that has
    /// gone is the sign that none will.
    private func closeAndWait(timeout: TimeInterval, until isAsking: () -> Bool, file: StaticString, line: UInt) {
        let sheets = app.descendants(matching: .any).matching(identifier: "GroveQuestionnaireNavStack")
        let sheetsBefore = sheets.count
        XCTAssert(
            tap(closeButton, timeout: timeout) { isAsking() || sheets.count < sheetsBefore },
            "Tapping the Close button did nothing.",
            file: file,
            line: line
        )
    }
}
