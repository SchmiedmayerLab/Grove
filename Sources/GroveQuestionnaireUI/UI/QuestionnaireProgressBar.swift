//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


/// Keeps the sheet's progress bar in step with the page in front of the participant.
///
/// The bar belongs to the sheet rather than to a page: pages are pushed and popped beneath it, and it
/// stays where it is while its length eases to the next value.
@available(iOS 18, macOS 15, watchOS 11, *)
@Observable
@MainActor
final class QuestionnaireProgressState {
    /// How much of the run is done, from 0 to 1; `nil` where there is no bar to show, before the first
    /// page reports and once the run is over.
    var fraction: Double?
    /// Where the pages' content begins, from the top of the sheet: the lower edge of the navigation bar.
    var contentTop: CGFloat = 0
}


/// Tells the sheet's bar how far this page is, and where the page's content begins.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PageProgressReporting: ViewModifier {
    /// The page's fraction of the run, or `nil` on a page that does not report: a follow-up sheet, or a run without a bar.
    let fraction: Double?

    @Environment(QuestionnaireProgressState.self) private var progressState: QuestionnaireProgressState?
    @Environment(\.questionnaireRailFraction) private var railFraction
    /// Whether the page is the one in front of the participant; a page behind it must not report for it.
    @State private var isShowing = false

    func body(content: Content) -> some View {
        progressPage(content)
            // The page's safe area starts under the navigation bar, where the line belongs: an inset rather than a
            // frame, so it neither slides with a push nor rises with the sheet. A page on its way in reports none yet.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.safeAreaInsets.top
            } action: { contentTop in
                if fraction != nil, contentTop > 0 {
                    progressState?.contentTop = contentTop
                }
            }
            .onChange(of: fraction) { _, fraction in
                if isShowing, let fraction {
                    progressState?.fraction = fraction
                }
            }
            .onAppear {
                isShowing = true
                if let fraction {
                    progressState?.fraction = fraction
                }
            }
            .onDisappear {
                isShowing = false
            }
    }

    @ViewBuilder private func progressPage(_ content: Content) -> some View {
        #if os(iOS) && canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *) {
            let showsRailProgress = railFraction != nil && fraction != nil
            content
                .scrollEdgeEffectStyle(showsRailProgress ? .soft : .automatic, for: .top)
                .toolbarMinimizationBehavior(showsRailProgress ? .never : .automatic, for: .navigationBar)
        } else {
            content
        }
        #else
        content
        #endif
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct QuestionnaireProgressPresentation: ViewModifier {
    let fraction: Double?
    let contentTop: CGFloat

    @Environment(\.questionnaireHasVerticalToolbar) private var hasVerticalToolbar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var usesRail: Bool {
        hasVerticalToolbar && !dynamicTypeSize.isAccessibilitySize
    }

    func body(content: Content) -> some View {
        content
            .environment(\.questionnaireRailFraction, usesRail ? fraction : nil)
            .overlay(alignment: .top) {
                ZStack {
                    if !usesRail, let fraction, contentTop > 0 {
                        line(fraction: fraction)
                            .padding(.top, contentTop)
                            .transition(.opacity)
                    }
                }
                .animation(.default, value: fraction == nil)
                .ignoresSafeArea(edges: .top)
            }
    }

    @ViewBuilder private func line(fraction: Double) -> some View {
        let bar = QuestionnaireProgressBar(fraction: fraction)
        if hasVerticalToolbar {
            bar.background(.quaternary)
                .clipShape(.capsule)
                .padding(.horizontal, QuestionnaireColumn.horizontalInset)
                .questionnairePageWidth()
        } else {
            bar.ignoresSafeArea(.container, edges: .horizontal)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct QuestionnairePageToolbar: ToolbarContent {
    let showsProgress: Bool
    let exit: QuestionnaireExitButton

    @Environment(\.questionnaireRailFraction) private var fraction

    private var exitPlacement: ToolbarItemPlacement {
        #if os(iOS) && canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *), showsProgress, fraction != nil {
            return .cancellationAction
        }
        #endif
        return QuestionnaireExitButton.placement
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: exitPlacement) { exit }
        #if os(iOS) && canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *), showsProgress, let fraction {
            ToolbarItem(placement: .topBarPinnedTrailing) {
                QuestionnaireProgressBar(fraction: fraction, isRing: true)
            }
            .axisBehavior(.verticalPreferred)
            .sharedBackgroundVisibility(.hidden)
            .visibilityPriority(.high)
        }
        #endif
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct QuestionnaireProgressBar: View {
    static let height: CGFloat = 1

    let fraction: Double
    var isRing = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isRing {
                ring
            } else {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(.tint)
                        .frame(width: proxy.size.width * fraction)
                }
                .frame(height: Self.height)
            }
        }
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Progress", bundle: .module))
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
        .accessibilityIdentifier("QuestionnaireProgressBar")
    }

    private var ring: some View {
        ZStack {
            Circle().strokeBorder(.quaternary, lineWidth: 2)
            Circle().inset(by: 1)
                .trim(from: 0, to: fraction)
                .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(fraction, format: .percent.precision(.fractionLength(0)))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 5)
                .contentTransition(reduceMotion ? .identity : .numericText(value: (fraction * 100).rounded()))
        }
        // Match the visible circle around the native Close control on a vertical toolbar.
        .frame(width: 48, height: 48)
    }
}


extension EnvironmentValues {
    @Entry fileprivate var questionnaireRailFraction: Double?

    fileprivate var questionnaireHasVerticalToolbar: Bool {
        #if os(iOS) && canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *) {
            return toolbarVerticalEdge != nil
        }
        #endif
        return false
    }
}
