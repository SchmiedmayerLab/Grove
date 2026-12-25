//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveFoundation
import GroveViews
import SwiftUI


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskView {
    struct Instructions: View {
        let text: String
        
        var body: some View {
            if !text.isEmpty {
                MarkdownView(document: MarkdownDocument(metadata: [:], blocks: [.markdown(id: nil, rawContents: text)]))
                    // The view keeps the document it was created with, so different instructions need a new view.
                    .id(text)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
