//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import SwiftUI
#if Textual
import Textual
#endif


/// The appearance of the headings in a ``MarkdownView``, relative to the body font, which scales with Dynamic Type.
package struct MarkdownHeadings: Sendable {
    /// The sizes of the heading levels 1 to 6.
    let scales: [CGFloat]
    /// The weight of the heading levels 1 to 5. Level 6 is always semibold and italic.
    let weight: Font.Weight
    let topSpacing: CGFloat
    let bottomSpacing: CGFloat

    package init(
        scales: [CGFloat] = [2, 1.5, 1.17, 1, 1, 1],
        weight: Font.Weight = .semibold,
        topSpacing: CGFloat = 1.5,
        bottomSpacing: CGFloat = 1
    ) {
        precondition(scales.count == 6, "Markdown has six heading levels")
        self.scales = scales
        self.weight = weight
        self.topSpacing = topSpacing
        self.bottomSpacing = bottomSpacing
    }
}


#if Textual
@available(iOS 18, macOS 15, watchOS 11, *)
struct MarkdownHeadingStyle: StructuredText.HeadingStyle {
    private static let accessibilityLevels: [AccessibilityHeadingLevel] = [.h1, .h2, .h3, .h4, .h5, .h6]

    let headings: MarkdownHeadings

    func makeBody(configuration: Configuration) -> some View {
        let level = min(configuration.headingLevel, 6)
        configuration.label
            .textual.fontScale(headings.scales[level - 1])
            .textual.blockSpacing(.fontScaled(top: headings.topSpacing, bottom: headings.bottomSpacing))
            .fontWeight(level == 6 ? .semibold : headings.weight)
            .italic(level == 6)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHeading(Self.accessibilityLevels[level - 1])
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension EnvironmentValues {
    /// The appearance of the headings in a ``MarkdownView``.
    @Entry package var markdownHeadings = MarkdownHeadings()
}
