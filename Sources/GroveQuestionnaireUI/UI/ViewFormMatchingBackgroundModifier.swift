//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

private import GroveViews
import SwiftUI


enum QuestionnaireColumn {
    static let horizontalInset: CGFloat = 16
}


#if os(iOS)
private struct QuestionnaireColumnWidth: ViewModifier {
    @Environment(\.readableColumnWidth) private var readableColumnWidth
    let horizontalInset: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: readableColumnWidth - 2 * horizontalInset)
            .frame(maxWidth: .infinity)
    }
}
#endif


extension View {
    /// Centers a page or an action whose side margins are supplied by its container.
    func questionnairePageWidth(horizontalInset: CGFloat = 0) -> some View {
        #if os(iOS)
        modifier(QuestionnaireColumnWidth(horizontalInset: horizontalInset))
        #else
        self
        #endif
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    func questionnaireActions(@ViewBuilder _ actions: () -> some View) -> some View {
        #if os(iOS)
        let inset = QuestionnaireColumn.horizontalInset
        return floatingActions(horizontalInset: inset) {
            actions().questionnairePageWidth(horizontalInset: inset)
        }
        #else
        floatingActions(actions)
        #endif
    }

    /// Sets the view's background to a color that matches the system's background color used for `Form`s with a `grouped` style.
    func makeBackgroundMatchFormBackground() -> some View {
        #if canImport(UIKit)
        self.background(Color(uiColor: .systemGroupedBackground))
        #else
        self
        #endif
    }

    #if os(iOS)
    @available(iOS 18, *)
    func questionnaireFormBackground() -> some View {
        makeBackgroundMatchFormBackground()
            .overlay(alignment: .bottom) {
                // Keep scrolled cards out of the keyboard's transparent corners.
                GeometryReader { keyboard in
                    if keyboard.size.height > 0 {
                        Color(uiColor: .systemGroupedBackground)
                            .containerRelativeFrame(.vertical)
                    }
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .frame(height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
    #endif
}
