//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS)
@testable import GroveChat
import SwiftUI
import Testing
import UIKit


/// Types into a hosted field the way UIKit does, and changes its text before SwiftUI has had a chance to update it: the
/// gap in which a message sent mid-typing used to stay in the field, and one taken back for editing used to get lost.
@Suite("Composer Field")
@MainActor
struct ComposerFieldTests {
    @Observable
    @MainActor
    final class Draft {
        var text = ""
        var other = ""
    }

    private struct Host: View {
        @Bindable var draft: Draft
        let field: ComposerField

        var body: some View {
            VStack {
                TextField("Message", text: $draft.text, axis: .vertical)
                    .composerField(field)
                TextField("Other", text: $draft.other, axis: .vertical)
            }
        }
    }

    private let draft = Draft()
    private let field = ComposerField()
    private let window: UIWindow
    private let messageView: UITextView
    private let otherView: UITextView

    private var text: Binding<String> {
        Bindable(draft).text
    }

    #if compiler(>=6.4)
    @diagnose(DeprecatedDeclaration, as: ignored, reason: "A unit test has no window scene to create a window from.")
    #endif
    init() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let controller = UIHostingController(rootView: Host(draft: draft, field: field))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        let textViews = controller.view.subviews(of: UITextView.self)
        messageView = try #require(textViews.first)
        otherView = try #require(textViews.last)
        try #require(textViews.count == 2)
        try #require(messageView.becomeFirstResponder())
        try await settle()
    }

    @Test("A message sent before SwiftUI noticed the typing leaves the field")
    func clearsWhatWasJustTyped() async throws {
        messageView.insertText("Hello")
        #expect(draft.text == "Hello")
        text.replaceText(with: "", in: field)
        try await settle()

        #expect(draft.text.isEmpty)
        #expect(messageView.text.isEmpty)
        #expect(messageView.isFirstResponder, "The keyboard stays up for the next message")
    }

    @Test("A word confirmed by an input method leaves the field when sent")
    func clearsWhatWasComposed() async throws {
        messageView.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        try await settle()
        messageView.unmarkText()
        try await settle()
        #expect(draft.text == "にほん")
        text.replaceText(with: "", in: field)
        try await settle()

        #expect(draft.text.isEmpty)
        #expect(messageView.text.isEmpty)
    }

    @Test("What is typed right after sending starts the next message")
    func keepsWhatIsTypedAfterwards() async throws {
        messageView.insertText("Hello")
        try await settle()
        text.replaceText(with: "", in: field)
        messageView.insertText("And")
        try await settle()

        #expect(draft.text == "And")
        #expect(messageView.text == "And")

        messageView.insertText(" more")
        try await settle()
        #expect(draft.text == "And more")
        #expect(messageView.text == "And more")
    }

    @Test("A message taken back for editing goes in front of what was just typed")
    func showsWhatIsTakenBack() async throws {
        messageView.insertText("Draft")
        text.replaceText(with: "Queued\nDraft", in: field)
        try await settle()

        #expect(draft.text == "Queued\nDraft")
        #expect(messageView.text == "Queued\nDraft")
    }

    @Test("What is typed right after taking a message back goes after it")
    func keepsWhatIsTakenBack() async throws {
        messageView.insertText("Draft")
        try await settle()
        text.replaceText(with: "Queued\nDraft", in: field)
        messageView.insertText(" and more")
        try await settle()

        #expect(draft.text == "Queued\nDraft and more")
        #expect(messageView.text == "Queued\nDraft and more")
    }

    @Test("A field that is written in by the time the message goes keeps its text")
    func leavesOtherFieldsAlone() async throws {
        messageView.insertText("Hello")
        try await settle()
        // SwiftUI still takes the message's field for the focused one.
        try #require(otherView.becomeFirstResponder())
        otherView.insertText("Note")
        text.replaceText(with: "", in: field)
        try await settle()

        #expect(draft.text.isEmpty)
        #expect(messageView.text.isEmpty)
        #expect(draft.other == "Note")
        #expect(otherView.text == "Note")
    }

    @Test("A text view lying over the field keeps its text")
    func leavesWhatCoversTheFieldAlone() async throws {
        messageView.insertText("Hello")
        try await settle()
        let cover = UITextView(frame: messageView.convert(messageView.bounds, to: window))
        window.addSubview(cover)
        try #require(cover.becomeFirstResponder())
        cover.insertText("Note")
        text.replaceText(with: "", in: field)
        try await settle()

        #expect(draft.text.isEmpty)
        #expect(messageView.text.isEmpty)
        #expect(cover.text == "Note")
    }

    /// Gives SwiftUI the time to bring the fields up to date.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }
}


extension UIView {
    fileprivate func subviews<V: UIView>(of type: V.Type) -> [V] {
        subviews.flatMap { subview in
            (subview as? V).map { [$0] } ?? subview.subviews(of: type)
        }
    }
}
#endif
