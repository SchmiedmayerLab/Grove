//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS) || os(macOS) || os(visionOS)
public import SwiftUI
#if os(macOS)
private import AppKit
#else
private import UIKit
#endif


extension EnvironmentValues {
    /// A maximum width for a single column of reading content, measured in 36 body-font ems.
    ///
    /// Apply the width inside the available safe area. The column can include its own content margins.
    /// Access it with `@Environment(\.readableColumnWidth)`.
    public var readableColumnWidth: CGFloat {
        36 * bodyFontPointSize
    }

    package var bodyFontPointSize: CGFloat {
        if #available(iOS 26, macOS 26, visionOS 26, *) {
            return Font.body.resolve(in: fontResolutionContext).pointSize
        }
        #if os(macOS)
        return NSFont.preferredFont(forTextStyle: .body).pointSize
        #else
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize
        #endif
    }
}
#endif
