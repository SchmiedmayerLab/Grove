//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import XCTest
import XCTestExtensions
import XCTGroveQuestionnaire


/// What the renderer does with an answer that is present but wrong.
///
/// All of it happens on the first page of the DSL's `Question Kinds` reference instrument, which
/// is where the modifiers that put rules on an answer are spelled out.
final class ValidationTests: TestAppUITests, @unchecked Sendable {
    private static let notAWebAddress = "Enter a web address, like https://example.org"

    /// The message names what the question is asking for, not the rule that rejected the answer.
    @MainActor
    func testFreeTextIsRejectedUntilItLooksLikeALink() throws {
        startQuestionKinds()

        questionnaire.question("website").enterText("example dot org")
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("website").showsText(Self.notAWebAddress) })

        // FHIR regexes are anchored, so a path and a query have to be accepted along with the host
        questionnaire.question("website").clearText()
        questionnaire.question("website").enterText("https://github.com/test")
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.question("website").showsText(Self.notAWebAddress) })
    }


    /// An empty field reads as its placeholder, so an answer that reads like it is typed and deleted with checks between.
    @MainActor
    func testAnAnswerLikeThePlaceholderIsTypedAndDeleted() {
        startQuestionKinds()

        // The message under the question shows, apart from the field, that the text arrived.
        questionnaire.question("website").enterText("Your answer")
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("website").showsText(Self.notAWebAddress) })
        questionnaire.question("website").clearText()
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.question("website").showsText(Self.notAWebAddress) })

        // Text typed behind such an answer follows it, and deleting the whole passes through the placeholder.
        questionnaire.question("website").enterText("Your answer")
        questionnaire.question("website").enterText("!")
        XCTAssertEqual(questionnaire.question("website").fieldValue, "Your answer!")
        questionnaire.question("website").clearText()
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.question("website").showsText(Self.notAWebAddress) })

        // Text that completes the placeholder behind an answer already there. The answer is a word spelled right: a tap on a
        // word that the spell checker marks selects the word, and what is typed then replaces it.
        questionnaire.question("website").enterText("Your")
        questionnaire.question("website").enterText(" answer")
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("website").showsText(Self.notAWebAddress) })
        questionnaire.question("website").clearText()
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.question("website").showsText(Self.notAWebAddress) })
    }


    @MainActor
    func testFreeTextIsRejectedUntilItIsLongEnough() throws {
        startQuestionKinds()

        questionnaire.question("about").enterText("ab")
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("about").showsText("Length must be between 3 and 280") })

        questionnaire.question("about").enterText("cde")
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.question("about").showsText("Length must be between 3 and 280") })

        questionnaire.question("about").clearText()
    }


    /// Optional means the participant may leave it blank, not that anything goes in it.
    @MainActor
    func testAnInvalidAnswerBlocksThePageEvenWhenTheQuestionIsOptional() throws {
        startQuestionKinds()

        // everything the page requires, so that the optional question is the only thing left to object
        questionnaire.question("flavour").select("Strawberry")
        questionnaire.question("continent").chooseFromMenu("Europe")
        questionnaire.question("agrees").answer(true)
        questionnaire.question("about").enterText("Nothing much to tell.")
        XCTAssert(questionnaire.waitUntilReadiness(.ready))

        questionnaire.question("website").enterText("example dot org")
        XCTAssert(questionnaire.waitUntilReadiness(.incomplete))
        // the answer is what is wrong, so the page says so under the question rather than asking for one
        XCTAssert(waitUntil(timeout: 10) { questionnaire.question("website").showsText(Self.notAWebAddress) })
        XCTAssertFalse(questionnaire.question("website").isMarkedAsBlocking)

        questionnaire.question("website").clearText()
        // blank is an answer this question accepts, so the page stops objecting
        XCTAssert(questionnaire.waitUntilReadiness(.ready))
        XCTAssert(waitUntil(timeout: 10) { !questionnaire.question("website").showsText(Self.notAWebAddress) })
    }


    @MainActor
    private func startQuestionKinds() {
        launchAppAndStartExample("Question Kinds", in: .swiftDSL)
        XCTAssert(questionnaire.question("flavour").waitUntilAsked())
    }
}
