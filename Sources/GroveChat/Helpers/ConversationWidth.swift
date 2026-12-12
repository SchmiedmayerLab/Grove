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
@available(iOS 18, macOS 15, *)
private struct ConversationWidth: ViewModifier {
    @Environment(\.readableColumnWidth) private var readableColumnWidth
    @Environment(\.chatColumns) private var columns

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: columns == nil ? 1.5 * readableColumnWidth : nil)
            .frame(maxWidth: .infinity)
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension View {
    func conversationWidth() -> some View {
        #if os(iOS) || os(macOS)
        modifier(ConversationWidth())
        #else
        self
        #endif
    }
}
