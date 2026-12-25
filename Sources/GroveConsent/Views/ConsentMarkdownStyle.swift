//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(SwiftUI)
import SwiftUI
#if Textual
import Textual
#endif


#if Textual
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ConsentHeadingStyle: StructuredText.HeadingStyle {
    /// Relative to the body font, which scales with Dynamic Type.
    private static let fontScales: [CGFloat] = [22 / 17, 20 / 17, 19 / 17, 18 / 17, 1, 1]
    private static let accessibilityLevels: [AccessibilityHeadingLevel] = [.h1, .h2, .h3, .h4, .h5, .h6]

    func makeBody(configuration: Configuration) -> some View {
        let level = min(configuration.headingLevel, 6)
        configuration.label
            .textual.fontScale(Self.fontScales[level - 1])
            .textual.blockSpacing(.fontScaled(top: 1, bottom: 0.5))
            .fontWeight(level == 6 ? .semibold : .bold)
            .italic(level == 6)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHeading(Self.accessibilityLevels[level - 1])
    }
}
#endif


/// A document hierarchy beneath the enclosing screen title, without shrinking deep headings below body text.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ConsentMarkdownStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if Textual
        content.textual.headingStyle(ConsentHeadingStyle())
        #else
        content
        #endif
    }
}
#endif
