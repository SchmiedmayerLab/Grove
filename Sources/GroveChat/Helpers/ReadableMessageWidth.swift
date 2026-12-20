//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2023 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS) || os(macOS)
private import GroveViews
#endif
import SwiftUI


#if os(iOS) || os(macOS)
private struct ReadableMessageWidth: ViewModifier {
    @Environment(\.readableColumnWidth) private var readableColumnWidth
    let alignment: Alignment

    func body(content: Content) -> some View {
        content.frame(maxWidth: readableColumnWidth, alignment: alignment)
    }
}
#endif


extension View {
    func readableMessageWidth(alignment: Alignment = .center) -> some View {
        #if os(iOS) || os(macOS)
        modifier(ReadableMessageWidth(alignment: alignment))
        #else
        self
        #endif
    }

    func centeredComposerRow() -> some View {
        #if os(iOS) || os(macOS)
        frame(maxWidth: .infinity)
        #else
        self
        #endif
    }
}
