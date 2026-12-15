//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


#if os(iOS) || os(visionOS)
private typealias PlatformView = UIView
private typealias PlatformTextView = UITextView
#elseif os(macOS)
private typealias PlatformView = NSView
private typealias PlatformTextView = NSTextView
#endif


#if os(iOS) || os(visionOS)
/// An empty view behind the composer's field, from which the text view the field is made of can be found.
@available(iOS 18, *)
private struct ComposerFieldAnchor: UIViewRepresentable {
    let field: ComposerField

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        field.anchor = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#elseif os(macOS)
/// An empty view behind the composer's field, from which the window's field editor can be found.
@available(macOS 15, *)
private struct ComposerFieldAnchor: NSViewRepresentable {
    let field: ComposerField

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        field.anchor = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif


/// Changes the text of the composer's `TextField` while the participant may still be typing, for a composer that marks
/// the field with ``SwiftUI/View/composerField(_:)``.
///
/// Changing only the text the field is bound to leaves the field itself to SwiftUI's next update, which is too late:
/// - What is typed before that update is added to the old text, which then replaces the new one.
/// - SwiftUI skips the field if the bound text is back to what it was at the last update, as it is when the first words
///   of a message are sent right away. The field keeps showing them.
/// - UIKit hands a text view the keystrokes still waiting for it while its text is being set. SwiftUI ignores edits
///   while it updates the field, so those keystrokes show up in the field but never reach the bound text.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
final class ComposerField {
    #if os(iOS) || os(visionOS) || os(macOS)
    fileprivate weak var anchor: PlatformView?

    /// The text view behind the field, while the participant is writing in it.
    private var textView: PlatformTextView? {
        guard let anchor, let textView = anchor.window?.firstResponder as? PlatformTextView else {
            return nil
        }
        // Another field of the same window may be the one being written in.
        return anchor.bounds.intersects(anchor.convert(textView.bounds, from: textView)) ? textView : nil
    }
    #endif

    /// Replaces the text of the field and the text it is bound to. What is typed from then on goes after it.
    func setText(_ newText: String, boundTo text: Binding<String>) {
        text.wrappedValue = newText
        #if os(iOS) || os(visionOS)
        // Replaced as an edit, which SwiftUI reports like typing and which leaves the caret at the end.
        if let textView, let range = textView.textRange(from: textView.beginningOfDocument, to: textView.endOfDocument) {
            textView.replace(range, withText: newText)
        }
        #elseif os(macOS)
        // Replaced as an edit: assigning `string` leaves undo with ranges that no longer exist.
        if let textView {
            textView.insertText(newText, replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
        }
        #endif
    }
}


#if os(iOS) || os(visionOS)
extension UIView {
    fileprivate var firstResponder: UIView? {
        isFirstResponder ? self : subviews.lazy.compactMap(\.firstResponder).first
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension View {
    /// Marks the `TextField` whose text `field` changes.
    func composerField(_ field: ComposerField) -> some View {
        #if os(iOS) || os(visionOS) || os(macOS)
        background {
            ComposerFieldAnchor(field: field)
                .allowsHitTesting(false)
        }
        #else
        self
        #endif
    }
}
