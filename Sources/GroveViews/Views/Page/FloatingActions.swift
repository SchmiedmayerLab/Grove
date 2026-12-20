//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import SwiftUI


/// The actions, inset from the edges, over the blur that fades the page out behind them.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct FloatingActionsBar<Actions: View>: View {
    let horizontalInset: CGFloat?
    /// Whether the page has little height to spare, so the bar takes less of it.
    let isShort: Bool
    let actions: Actions

    var body: some View {
        actions
            .padding(.horizontal, horizontalInset)
            .padding(.top, isShort ? 12 : 20)
            .padding(.bottom, 8)
            .background {
                // The blur reaches above the actions, so what scrolls under them has faded out before it
                // touches a button, and the fade is long enough to be seen.
                ProgressiveBlur(locations: [0, isShort ? 0.25 : 0.4])
                    .padding(.top, isShort ? -8 : -28)
                    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
                    .allowsHitTesting(false)
            }
    }
}


/// The actions laid over the page rather than into its safe area, which the keyboard is part of; the page keeps an
/// inset of their height so it still scrolls to an end above them.
///
/// While the keyboard is up the inset sits on top of it, so the field being typed into stops that far above the keyboard
/// and the start of what follows it shows underneath. The actions fade out meanwhile: the keyboard is glass, and a button
/// showing through it reads as a smudge.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct FloatingActionsUnderKeyboard<Actions: View>: ViewModifier {
    let horizontalInset: CGFloat?
    let actions: Actions
    @State private var isShort = false
    @State private var height: CGFloat = 0
    /// The foot of the page's room for the actions, which the keyboard pushes up, and the foot of the actions, which it
    /// does not; apart, the keyboard is over the actions.
    @State private var roomBottom: CGFloat = 0
    @State private var actionsBottom: CGFloat = 0

    private var isCovered: Bool {
        roomBottom < actionsBottom - 1
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .global).maxY
                    } action: { bottom in
                        roomBottom = bottom
                    }
            }
            .overlay(alignment: .bottom) {
                FloatingActionsBar(horizontalInset: horizontalInset, isShort: isShort, actions: actions)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .global)
                    } action: { frame in
                        height = frame.height
                        actionsBottom = frame.maxY
                    }
                    .opacity(isCovered ? 0 : 1)
                    .allowsHitTesting(!isCovered)
                    .animation(.easeInOut(duration: 0.2), value: isCovered)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            .onShortPageChange { isShort = $0 }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct FloatingActions<Actions: View>: ViewModifier {
    let horizontalInset: CGFloat?
    let actions: Actions
    @State private var isShort = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                FloatingActionsBar(horizontalInset: horizontalInset, isShort: isShort, actions: actions)
            }
            .onShortPageChange { isShort = $0 }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension View {
    /// Floats `actions` over the bottom of a scrolling page.
    ///
    /// The actions sit in the bottom safe area inset, so the page scrolls to an end above them, and what runs
    /// underneath fades into a blur before it reaches a button. Use it for the primary and secondary actions of a step.
    /// The keyboard is part of the safe area, so the actions rise above it while it is up.
    public func floatingActions(@ViewBuilder _ actions: () -> some View) -> some View {
        floatingActions(horizontalInset: nil, actions)
    }

    package func floatingActions(horizontalInset: CGFloat?, @ViewBuilder _ actions: () -> some View) -> some View {
        modifier(FloatingActions(horizontalInset: horizontalInset, actions: actions()))
    }

    /// Floats `actions` over the bottom of a scrolling page, as ``floatingActions(_:)`` does, but leaves them at the foot
    /// of the screen when the keyboard comes up, under it.
    ///
    /// For a page of several fields: actions riding on the keyboard read as the end of the page, and people skip
    /// whatever the page still holds below the field they are typing into.
    package func floatingActionsUnderKeyboard(
        horizontalInset: CGFloat? = nil,
        @ViewBuilder _ actions: () -> some View
    ) -> some View {
        modifier(FloatingActionsUnderKeyboard(horizontalInset: horizontalInset, actions: actions()))
    }

    /// Reports whether the page has little height left between its safe areas, which the keyboard is part of.
    fileprivate func onShortPageChange(_ action: @escaping (Bool) -> Void) -> some View {
        onGeometryChange(for: Bool.self) { geometry in
            geometry.size.height - geometry.safeAreaInsets.top - geometry.safeAreaInsets.bottom < 400
        } action: { isShort in
            action(isShort)
        }
    }

    /// Fades scrolling content out as it runs into the bottom safe area, with nothing floating over it.
    ///
    /// Use it for a page that is read to the end, such as a consent form, whose action sits in the content itself.
    /// The band is a real inset, so scrolling to the end, or to a control, stops above it.
    public func fadesIntoBottomEdge() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: 24)
                .background {
                    ProgressiveBlur(locations: [0, 0.4])
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
        }
    }
}
