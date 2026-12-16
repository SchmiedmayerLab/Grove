//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


@available(iOS 18, macOS 15, watchOS 11, *)
extension Binding<String> {
    /// Replaces the text of a `TextField`, which the participant may still be typing in.
    ///
    /// On iOS, SwiftUI updates a focused field too late, or not at all, when only its bound text changes: what was sent
    /// stays in the field, or comes back with the next keystroke. So the text in the field is replaced along with it.
    @MainActor
    func replaceText(with newText: String, isFocused: Bool) {
        wrappedValue = newText
        #if os(iOS)
        if isFocused {
            // Without a target, the action goes to the text view being written in.
            UIApplication.shared.sendAction(#selector(UITextView.replaceText(with:)), to: nil, from: newText, for: nil)
        }
        #endif
    }
}


#if os(iOS)
extension UITextView {
    @objc
    fileprivate func replaceText(with newText: Any?) {
        guard let newText = newText as? String, let range = textRange(from: beginningOfDocument, to: endOfDocument) else {
            return
        }
        // Not `text = newText`: UIKit would add keystrokes still waiting while SwiftUI isn't listening.
        replace(range, withText: newText)
    }
}
#endif
