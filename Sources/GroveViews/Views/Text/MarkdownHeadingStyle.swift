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


#if Textual
@available(iOS 18, macOS 15, watchOS 11, *)
struct MarkdownHeadingStyle: StructuredText.HeadingStyle {
    private static let accessibilityLevels: [AccessibilityHeadingLevel] = [.h1, .h2, .h3, .h4, .h5, .h6]

    let scales: [CGFloat]

    func makeBody(configuration: Configuration) -> some View {
        let level = min(configuration.headingLevel, 6)
        configuration.label
            .textual.fontScale(scales[level - 1])
            .textual.blockSpacing(.fontScaled(top: 1, bottom: 0.5))
            .fontWeight(level == 6 ? .semibold : .bold)
            .italic(level == 6)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHeading(Self.accessibilityLevels[level - 1])
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension EnvironmentValues {
    /// The sizes of the heading levels 1 to 6 in a ``MarkdownView``, relative to the body font, which scales with Dynamic Type.
    @Entry package var markdownHeadingScales: [CGFloat] = [2, 1.5, 1.17, 1, 1, 1]
}
