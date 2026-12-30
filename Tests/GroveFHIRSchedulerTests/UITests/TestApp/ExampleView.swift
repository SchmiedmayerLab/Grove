//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


/// Shows a view of `GroveFHIRSchedulerUI` in a situation that a test can't wait for.
struct ExampleView: View {
    /// The example that a test wants to see, instead of the usual app.
    static let name = UserDefaults.standard.string(forKey: "example")

    let name: String

    var body: some View {
        NavigationStack {
            switch name {
            case "Statuses": StatusesView()
            case "Loading States": LoadingStatesView()
            case "New Day": NewDayView()
            case "New Time Zone": NewTimeZoneView()
            default: Text("There is no example '\(name)'.")
            }
        }
    }
}
