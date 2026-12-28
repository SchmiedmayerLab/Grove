//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


/// Creates its content again whenever the time changes something about it.
///
/// This isn't a `TimelineView`. With one around ``TaskList`` and another one in every ``TaskTile``, SwiftUI updated the app without end on iOS 27.3.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TimeDependent<Content: View>: View {
    @State private var lastChange = Date.distantPast

    /// Returns when the content changes for the next time after a point in time, or `nil` if it doesn't.
    let nextChange: (Date) -> Date?
    @ViewBuilder let content: (_ now: Date) -> Content

    var body: some View {
        let now = max(lastChange, .now)
        let nextChange = nextChange(now)
        content(now)
            .task(id: nextChange) {
                guard let nextChange else {
                    return
                }
                // The user can set the clock while this waits, so it looks again every minute.
                while Date.now < nextChange {
                    do {
                        try await Task.sleep(for: .seconds(min(nextChange.timeIntervalSinceNow, 60)))
                    } catch {
                        return
                    }
                }
                lastChange = nextChange
            }
    }
}
