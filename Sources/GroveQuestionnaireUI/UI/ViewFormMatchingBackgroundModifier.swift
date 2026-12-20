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

/// Centers the cards of a form by its content margins. The form keeps the full width, so the margins beside the cards
/// scroll and dismiss the keyboard too, and the scroll indicator stays at the window's edge.
@available(iOS 18, *)
private struct QuestionnaireFormWidth: ViewModifier {
    @Environment(\.readableColumnWidth) private var readableColumnWidth
    @State private var width: CGFloat = 0

    /// Half the inset is padding around the form, to preserve both card corners, and at least the other half is margin.
    private let halfInset = QuestionnaireColumn.horizontalInset / 2

    private var margin: CGFloat {
        max(halfInset, (width - readableColumnWidth) / 2 + QuestionnaireColumn.horizontalInset)
    }

    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.horizontal, halfInset)
    }
}
#endif


extension View {
    /// Centers the cards of a questionnaire page in a readable column, aligned with the page's action.
    @available(iOS 18, macOS 15, watchOS 11, *)
    func questionnaireFormWidth() -> some View {
        #if os(iOS)
        modifier(QuestionnaireFormWidth())
        #else
        self
        #endif
    }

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

    /// ``questionnaireActions(_:)`` for a page of fields, where the keyboard comes up over the actions.
    @available(iOS 18, macOS 15, watchOS 11, *)
    func questionnaireActionsUnderKeyboard(@ViewBuilder _ actions: () -> some View) -> some View {
        #if os(iOS)
        let inset = QuestionnaireColumn.horizontalInset
        return floatingActionsUnderKeyboard(horizontalInset: inset) {
            actions().questionnairePageWidth(horizontalInset: inset)
        }
        #else
        floatingActionsUnderKeyboard(actions)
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
