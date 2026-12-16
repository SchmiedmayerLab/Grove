//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


#if os(iOS)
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
#endif


/// Leads to the text view behind the composer's `TextField`, which has to be marked with ``SwiftUI/View/composerField(_:)``.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
final class ComposerField {
    #if os(iOS)
    /// An empty view right behind the field, with the field's size.
    fileprivate weak var anchor: UIView?

    /// The text view behind the field, while the participant is writing in it.
    ///
    /// Never the text view of another field: it has to be in the same window, and in the same place as this field.
    fileprivate var textView: UITextView? {
        guard let anchor, let textView = anchor.window?.firstResponder as? UITextView else {
            return nil
        }
        let center = CGPoint(x: textView.bounds.midX, y: textView.bounds.midY)
        return anchor.bounds.contains(anchor.convert(center, from: textView)) ? textView : nil
    }
    #endif
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Binding<String> {
    /// Replaces the text of the composer's field, which the participant may still be typing in.
    ///
    /// On iOS, SwiftUI updates a focused field too late, or not at all, when only its bound text changes: what was sent
    /// stays in the field, or comes back with the next keystroke. So the text in the field is replaced along with it.
    @MainActor
    func replaceText(with newText: String, in field: ComposerField) {
        wrappedValue = newText
        #if os(iOS)
        // Not `textView.text = newText`: UIKit would add keystrokes still waiting while SwiftUI isn't listening.
        if let textView = field.textView, let range = textView.textRange(from: textView.beginningOfDocument, to: textView.endOfDocument) {
            textView.replace(range, withText: newText)
        }
        #endif
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension View {
    /// Marks the `TextField` that `field` stands for.
    func composerField(_ field: ComposerField) -> some View {
        #if os(iOS)
        background {
            ComposerFieldAnchor(field: field)
                .allowsHitTesting(false)
        }
        #else
        self
        #endif
    }
}


#if os(iOS)
extension UIView {
    fileprivate var firstResponder: UIView? {
        isFirstResponder ? self : subviews.lazy.compactMap(\.firstResponder).first
    }
}
#endif
