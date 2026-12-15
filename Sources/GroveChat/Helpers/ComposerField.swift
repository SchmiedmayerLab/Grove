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


/// Empties the composer's `TextField` the moment its message goes, for a composer that marks the field with
/// ``SwiftUI/View/composerField(_:)``.
///
/// Emptying the text the field is bound to leaves the field itself to SwiftUI's next update, which fails a participant
/// who is still typing in two ways:
/// - SwiftUI skips the field if the text was empty at the last update too, so what was typed since then stays visible.
/// - UIKit hands a text view the keystrokes still waiting for it as soon as its text is replaced. SwiftUI ignores edits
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

    /// Empties the field and the text it is bound to. Keystrokes that arrive meanwhile start the next message.
    func clear(_ text: Binding<String>) {
        // The bound text goes first: emptying the text view can already bring in the start of the next message.
        text.wrappedValue = ""
        #if os(iOS) || os(visionOS)
        guard let textView else {
            return
        }
        textView.text = ""
        // UIKit leaves the caret in front of the keystrokes it handed over.
        textView.selectedRange = NSRange(location: textView.text.utf16.count, length: 0)
        #elseif os(macOS)
        // Replaced as an edit: assigning `string` leaves undo with ranges that no longer exist.
        if let textView {
            textView.insertText("", replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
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
    /// Marks the `TextField` that `field` empties once its message goes.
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
