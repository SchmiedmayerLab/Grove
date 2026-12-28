//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import SwiftUI


/// Updates the reminders when the app becomes active, because the user can have changed the permission or the language.
@available(iOS 18, macOS 15, watchOS 11, *)
struct UpdateRemindersWhenActive: ViewModifier {
    @Environment(TaskReminders.self) private var reminders: TaskReminders?
    @Environment(\.scenePhase) private var scenePhase

    nonisolated init() {}

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase, initial: true) {
                if scenePhase == .active {
                    reminders?.updateSoon()
                }
            }
    }
}
#endif
