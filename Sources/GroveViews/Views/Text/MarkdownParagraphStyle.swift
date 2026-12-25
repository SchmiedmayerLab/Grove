//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if Textual
import SwiftUI
import Textual


/// The appearance of the paragraphs in a ``MarkdownView``, with tighter lines than the default of Textual.
@available(iOS 18, macOS 15, watchOS 11, *)
struct MarkdownParagraphStyle: StructuredText.ParagraphStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textual.lineSpacing(.fontScaled(0.15))
            .textual.blockSpacing(.fontScaled(top: 0.8))
    }
}
#endif
