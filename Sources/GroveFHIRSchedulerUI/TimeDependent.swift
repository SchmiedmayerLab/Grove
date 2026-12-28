//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Combine
import SwiftUI


/// Creates its content again whenever the time changes something about it, and when the clock or the time zone of the device changes.
///
/// This isn't a `TimelineView`. With one around ``TaskList`` and another one in every ``TaskTile``, SwiftUI updated the app without end on iOS 27.3.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TimeDependent<Content: View>: View {
    @State private var numberOfUpdates = 0

    /// Returns when the content changes for the next time after a point in time, or `nil` if it doesn't.
    let nextChange: (Date) -> Date?
    @ViewBuilder let content: (_ now: Date) -> Content

    // SwiftUI doesn't notice a new time zone by itself, because `EnvironmentValues.timeZone` stays the same: the one that the device has.
    private var changesOfTheDevice: some Publisher<Notification, Never> {
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemClockDidChange))
            .receive(on: RunLoop.main)
    }

    var body: some View {
        // Without reading this, a change of it wouldn't update the view.
        _ = numberOfUpdates
        let now = Date.now
        let nextChange = nextChange(now)
        return content(now)
            .task(id: nextChange) {
                guard let nextChange else {
                    return
                }
                while Date.now < nextChange {
                    do {
                        try await Task.sleep(for: .seconds(min(nextChange.timeIntervalSinceNow, 60)))
                    } catch {
                        return
                    }
                }
                numberOfUpdates += 1
            }
            .onReceive(changesOfTheDevice) { _ in
                numberOfUpdates += 1
            }
    }
}
