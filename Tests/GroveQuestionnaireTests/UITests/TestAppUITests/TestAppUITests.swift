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


/// Getting around the catalog app. Everything inside a questionnaire belongs to ``questionnaire``.
///
/// Waits go through `waitUntil(timeout:_:)`: XCTest's own waits first look about a second in, even at
/// something already on screen, and a test here waits at nearly every step.
class TestAppUITests: XCTestCase, @unchecked Sendable {
    /// One of the three authoring routes listed on the catalog's front page.
    enum Route: String {
        case swiftDSL = "Swift DSL"
        case modelValues = "Model Values"
        case fhir = "FHIR JSON"
    }

    /// One of the renderer's own option pages, listed below the routes.
    enum RendererOption: String {
        case existingResponses = "Existing Responses"
        case completionFlow = "Completion Flow"
    }

    /// A display setting to launch under, for the pages whose layout or colours depend on one.
    ///
    /// Dark mode is a device setting rather than a launch argument: passing
    /// `-UIUserInterfaceStyle` leaves a SwiftUI app in whatever the device is already set to,
    /// which quietly photographs the light appearance twice. It outlives the process, so
    /// ``tearDown()`` puts it back.
    enum LaunchCondition {
        case darkMode
        case largestAccessibilityText
        /// Nothing animates, as on a host that has turned animations off.
        case animationsDisabled

        var launchArguments: [String] {
            switch self {
            case .darkMode:
                []
            case .animationsDisabled:
                ["--disableAnimations"]
            case .largestAccessibilityText:
                ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            }
        }

        @MainActor
        func applyToDevice() {
            switch self {
            case .darkMode:
                XCUIDevice.shared.appearance = .dark
            case .largestAccessibilityText, .animationsDisabled:
                break
            }
        }
    }

    /// How long a launch gets to come up, questionnaire included: a cold simulator can take its time.
    private static let launchTimeout: TimeInterval = 30

    @MainActor private(set) var app: XCUIApplication!

    /// The questionnaire the app currently has on screen.
    @MainActor private(set) var questionnaire: QuestionnaireSheetNavigator!

    /// The front page's count of everything answered so far.
    @MainActor var completedCount: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "CompletedCount").firstMatch
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        MainActor.assumeIsolated {
            app = XCUIApplication()
            questionnaire = QuestionnaireSheetNavigator(app)
            continueAfterFailure = false
        }
    }

    /// A test that fails before it can undo a device setting would hand it to every test after it,
    /// so the appearance goes back here, where no failure can skip it.
    override func tearDown() {
        MainActor.assumeIsolated {
            XCUIDevice.shared.appearance = .light
        }
        super.tearDown()
    }

    /// Launches onto the front page.
    @MainActor
    func launchApp(_ conditions: LaunchCondition...) {
        XCTAssert(launch(under: conditions, waitingFor: app.buttons["Route:\(Route.swiftDSL.rawValue)"]))
    }

    /// Launches the app, at `shortcut` when it names a place to start.
    ///
    /// `--start <page> [<example>]` has the app open the front-page entry titled `<page>` and start its
    /// example titled `<example>`: where tapping through would arrive, with nothing tapped. A test that is
    /// about a questionnaire spends its time on the questionnaire; ``BasicTests`` taps through by hand — a
    /// FHIR row and its resource, a catalog row, a renderer page — which keeps the taps working.
    @MainActor
    private func launch(
        under conditions: [LaunchCondition] = [],
        at shortcut: [String] = [],
        waitingFor element: XCUIElement? = nil
    ) -> Bool {
        if !shortcut.isEmpty {
            app.launchArguments += ["--start"] + shortcut
        }
        app.launchArguments += conditions.flatMap(\.launchArguments)
        conditions.forEach { $0.applyToDevice() }
        app.launch()
        return waitUntil(timeout: Self.launchTimeout) {
            app.state == .runningForeground && (element?.isHittable ?? true)
        }
    }

    /// Opens one of the authoring routes from the front page.
    @MainActor
    func open(_ route: Route) {
        XCTAssert(tap(app.buttons["Route:\(route.rawValue)"]) { app.navigationBars[route.rawValue].exists })
    }

    /// Opens one of the renderer's own option pages from the front page.
    @MainActor
    func open(_ option: RendererOption) {
        XCTAssert(tap(app.buttons["Renderer:\(option.rawValue)"]) { app.navigationBars[option.rawValue].exists })
    }

    /// Opens a catalog row, which presents its questionnaire straight away.
    ///
    /// - parameter pageTitle: The title the first page carries, when it differs from the row's.
    @MainActor
    func startExample(_ title: String, titled pageTitle: String? = nil) {
        tap(app.buttons["Example:\(title)"]) { questionnaire.isPresented }
        waitForQuestionnaire(titled: pageTitle ?? title)
    }

    /// Opens a FHIR row, which leads to the resource before it leads to the renderer.
    @MainActor
    func openFHIRExample(_ title: String) {
        XCTAssert(tap(app.buttons["Example:\(title)"]) { app.buttons["StartQuestionnaire"].exists })
    }

    /// Opens a FHIR row and starts the questionnaire from the resource's detail page.
    @MainActor
    func startFHIRExample(_ title: String, titled pageTitle: String? = nil) {
        openFHIRExample(title)
        tap(app.buttons["StartQuestionnaire"]) { questionnaire.isPresented }
        waitForQuestionnaire(titled: pageTitle ?? title)
    }

    /// Launches straight into an example of one of the authoring routes.
    ///
    /// - parameter pageTitle: The title the first page carries, when it differs from the row's.
    @MainActor
    func launchAppAndStartExample(_ title: String, in route: Route, titled pageTitle: String? = nil) {
        XCTAssert(launch(at: [route.rawValue, title]))
        waitForQuestionnaire(titled: pageTitle ?? title, timeout: Self.launchTimeout)
    }

    /// Launches straight into an example of one of the renderer's option pages.
    @MainActor
    func launchAppAndStartExample(_ title: String, in option: RendererOption, titled pageTitle: String? = nil) {
        XCTAssert(launch(at: [option.rawValue, title]))
        waitForQuestionnaire(titled: pageTitle ?? title, timeout: Self.launchTimeout)
    }

    /// Launches straight into a FHIR example, by way of the resource's detail page.
    @MainActor
    func launchAppAndStartFHIRExample(_ title: String, titled pageTitle: String? = nil, under conditions: [LaunchCondition] = []) {
        XCTAssert(launch(under: conditions, at: [Route.fhir.rawValue, title]))
        waitForQuestionnaire(titled: pageTitle ?? title, timeout: Self.launchTimeout)
    }

    /// Scrolls the enclosing list until the element can be tapped, then taps it and waits for its effect.
    ///
    /// The attempt count is generous because an accessibility text size can stretch a page to
    /// several times its usual length, and eight swipes stopped short of the foot of one.
    @MainActor
    @discardableResult
    func tap(_ element: XCUIElement, scrollAttempts: Int = 20, until hasTakenEffect: () -> Bool) -> Bool {
        for _ in 0..<scrollAttempts {
            // An answer or a swipe scrolls the page a moment later, and XCTest does not wait for that; asking
            // whether a control is hittable while it is still moving fails the test.
            if element.exists {
                element.waitUntilSettled(timeout: 2)
            }
            guard !element.isHittable else {
                return questionnaire.tap(element, until: hasTakenEffect)
            }
            app.swipeUp()
        }
        XCTAssert(waitUntil(timeout: 10) { element.isHittable })
        element.waitUntilSettled(timeout: 2)
        return questionnaire.tap(element, until: hasTakenEffect)
    }

    /// Waits until the page on screen is the only one with a section text, and that text is the expected one.
    ///
    /// A page pushed over another leaves both texts in the tree for a moment, and reading the label of an identifier
    /// two elements share fails the test.
    @MainActor
    func waitForSectionIntro(_ isExpected: (String) -> Bool) -> Bool {
        let intros = app.staticTexts.matching(identifier: "SectionIntro")
        return waitUntil(timeout: 10) { intros.count == 1 && (try? intros.firstMatch.snapshot()).map { isExpected($0.label) } == true }
    }

    /// Walks back up to the front page, where the responses collected so far are listed.
    @MainActor
    func returnToRootPage() {
        let rootBar = app.navigationBars["Grove Questionnaire"]
        for _ in 0..<3 {
            let backButton = app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch
            guard !rootBar.exists, waitUntil(timeout: 5, { backButton.isHittable }) else {
                break
            }
            guard let bar = try? app.navigationBars.firstMatch.snapshot().identifier, questionnaire.tap(backButton, until: {
                (try? app.navigationBars.firstMatch.snapshot()).map { $0.identifier != bar } == true
            }) else {
                break
            }
        }
        XCTAssert(waitUntil(timeout: 10) { rootBar.exists })
    }

    /// Waits for the software keyboard, which these tests need.
    ///
    /// The simulator parks it below the screen while a hardware keyboard is connected; the test is skipped then. A keyboard
    /// that does not come at all fails the test.
    @MainActor
    @discardableResult
    func waitForSoftwareKeyboard(file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
        let keyboard = app.keyboards.firstMatch
        let isThere = waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout) { keyboard.exists }
        XCTAssert(isThere, "No keyboard came up for the focused field.", file: file, line: line)
        guard isThere else {
            return false
        }
        let screen = app.windows.firstMatch.frame
        guard waitUntil(timeout: QuestionnaireSheetNavigator.defaultTimeout, { screen.intersects(keyboard.frame) }) else {
            throw XCTSkip("A hardware keyboard is connected; the software keyboard stays below the screen.")
        }
        return true
    }

    /// Walks back to the front page and checks that `title` filed exactly one response there.
    @MainActor
    func assertResponseWasCollected(from title: String, count: Int = 1) {
        returnToRootPage()
        XCTAssert(waitUntil(timeout: 10) { app.staticTexts["Completed, \(count)"].exists })
        XCTAssert(waitUntil(timeout: 10) { app.buttons["Response:\(title)"].exists })
    }

    @MainActor
    private func waitForQuestionnaire(titled title: String, timeout: TimeInterval = QuestionnaireSheetNavigator.defaultTimeout) {
        XCTAssert(questionnaire.waitUntilPresented(timeout: timeout))
        XCTAssert(questionnaire.waitUntilTitled(title))
        // XCTest reads a page the app has laid out but not shown yet, where a wide form still has the margins of a narrow
        // one. Once the page is drawn, its frames are the ones a participant sees. Its filled action tells it from the
        // blank screen of a launching app and from the catalog behind it.
        let action = questionnaire.primaryAction
        XCTAssert(
            waitUntil(timeout: timeout) { action.exists && action.screenshot().isColorful },
            "The questionnaire '\(title)' was not drawn."
        )
    }
}


extension XCUIScreenshot {
    /// Whether the picture is a color on average, rather than white, gray or black.
    fileprivate var isColorful: Bool {
        guard let picture = image.cgImage, let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return false
        }
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = context.data else {
            return false
        }
        let channels = UnsafeRawBufferPointer(start: pixel, count: 3)
        return (channels.max() ?? 0) - (channels.min() ?? 0) > 64
    }
}


extension XCUIElement {
    /// Whether typing goes into this element; XCTest knows, but offers it only to predicates.
    var hasKeyboardFocus: Bool {
        (value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }

    /// Whether the element is there and holds `value`; asking a missing element for its value fails the test.
    func holds(_ value: String) -> Bool {
        (try? snapshot())?.value as? String == value
    }
}
