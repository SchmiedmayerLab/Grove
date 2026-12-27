//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveQuestionnaire
@testable import GroveQuestionnaireUI
import Testing


/// Covers the order and the arity of a selection's two halves.
///
/// How long the page waits is a property of a running animation, so it belongs to the UI tests; what is
/// checked here is that the answer is never the thing being waited for.
@Suite
@MainActor
struct SelectionFeedbackTests {
    @Test
    func theAnswerLandsAsTheParticipantTaps() async throws {
        var events: [String] = []

        let scheduledAdvance = SelectionFeedback.record(
            reduceMotion: false,
            { events.append("recorded") },
            thenAdvance: { events.append("advanced") }
        )

        #expect(events == ["recorded"], "The answer must land as the participant taps.")
        let advance = try #require(scheduledAdvance)
        await advance.value
        #expect(events == ["recorded", "advanced"], "The page must move on exactly once.")
    }

    /// Nothing animates here, so a completion handler would never run; the page has to move on all the same.
    ///
    @Test
    func thePageMovesOnWithoutAnAnimationToComplete() async throws {
        var advanced = false

        let scheduledAdvance = SelectionFeedback.record(reduceMotion: false, {}, thenAdvance: { advanced = true })
        let advance = try #require(scheduledAdvance)
        await advance.value

        #expect(advanced)
    }

    @Test
    func reducedMotionMovesOnWithoutWaitingForAConfirmation() {
        var recorded = false
        var advanced = false

        SelectionFeedback.record(reduceMotion: true, { recorded = true }, thenAdvance: { advanced = true })

        #expect(recorded)
        #expect(advanced, "There is no confirmation to wait for, so nothing should hold the page back.")
    }

    @Test(arguments: [false, true])
    func anAnswerThatDoesNotAdvanceIsSimplyRecorded(reduceMotion: Bool) {
        var recorded = false

        SelectionFeedback.record(reduceMotion: reduceMotion, { recorded = true }, thenAdvance: nil)

        #expect(recorded)
    }
}
