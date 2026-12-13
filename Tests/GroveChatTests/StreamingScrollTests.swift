//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveChat
import Testing


@Suite("Following streamed chat content")
@MainActor
struct StreamingScrollTests {
    @Test("An image placeholder and its replacement count as streaming")
    func followsGeneratedImage() {
        let user = ChatEntity(role: .user, text: "Draw a picture")
        let placeholder = ChatEntity(role: .assistant(.response), content: .image(.generating))
        let image = ChatEntity(
            role: .assistant(.response),
            content: .image(.url(URL(fileURLWithPath: "/picture.png"))),
            id: placeholder.id
        )

        #expect(placeholder.complete)
        #expect(MessagesView.answerIsStreaming(from: [user], to: [user, placeholder]))
        #expect(MessagesView.answerIsStreaming(from: [user, placeholder], to: [user, image]))
        #expect(!MessagesView.answerIsStreaming(from: [user], to: [user, image]), "An image that arrives whole keeps the reader's position")
    }

    @Test("Finished text edits do not restart following, but the final streamed text does")
    func preservesTextBehavior() {
        let partial = ChatEntity(role: .assistant(.response), text: "First", complete: false)
        let final = ChatEntity(role: .assistant(.response), text: "First answer", id: partial.id)
        let edited = ChatEntity(role: .assistant(.response), text: "First answer with a citation", id: partial.id)

        #expect(MessagesView.answerIsStreaming(from: [], to: [partial]))
        #expect(MessagesView.answerIsStreaming(from: [partial], to: [final]))
        #expect(!MessagesView.answerIsStreaming(from: [final], to: [edited]))
    }

    @Test("Only an answer that is still growing has its redraws paced")
    func pacesOnlyAGrowingAnswer() {
        let user = ChatEntity(role: .user, text: "Hello")
        let partial = ChatEntity(role: .assistant(.response), text: "Hel", complete: false)
        let longer = ChatEntity(role: .assistant(.response), text: "Hello th", complete: false, id: partial.id)
        let final = ChatEntity(role: .assistant(.response), text: "Hello there", id: partial.id)
        let followUp = ChatEntity(role: .user, text: "And then?")

        #expect(MessagesView.onlyGrowsStreamingAnswer(from: [user, partial], to: [user, longer]))
        #expect(!MessagesView.onlyGrowsStreamingAnswer(from: [user], to: [user, partial]), "A new message is drawn at once")
        #expect(!MessagesView.onlyGrowsStreamingAnswer(from: [user, longer], to: [user, final]), "So is the finished answer")
        #expect(!MessagesView.onlyGrowsStreamingAnswer(from: [user, final], to: [user, final, followUp]))
        #expect(!MessagesView.onlyGrowsStreamingAnswer(from: [], to: []))
    }

    @Test("A paced redraw shows the newest text that arrived before it came due")
    func pacedRedrawShowsTheNewestText() async throws {
        let user = ChatEntity(role: .user, text: "Hello")
        let first = ChatEntity(role: .assistant(.response), text: "A", complete: false)
        let second = ChatEntity(role: .assistant(.response), text: "AB", complete: false, id: first.id)
        let third = ChatEntity(role: .assistant(.response), text: "ABC", complete: false, id: first.id)
        let pacer = StreamedAnswerPacer()

        pacer.receive([user, first], after: [user])
        #expect(pacer.chat == [user, first], "A new message is drawn at once")
        pacer.receive([user, second], after: [user, first])
        pacer.receive([user, third], after: [user, second])

        let deadline = ContinuousClock.now + .seconds(5)
        while pacer.chat != [user, third], ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(pacer.chat == [user, third], "The last text of a burst is not left out")
    }
}
