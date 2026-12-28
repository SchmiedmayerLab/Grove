//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Grove
import SwiftUI


@main
struct UITestsApp: App {
    @UIApplicationDelegateAdaptor(TestAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("Scheduler", systemImage: "wrench") {
                    TasksView()
                }
                Tab("Today", systemImage: "checklist") {
                    TodayView()
                }
            }
                .grove(appDelegate)
        }
    }
}
