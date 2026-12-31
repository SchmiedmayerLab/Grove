//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order

@testable import GroveFHIRScheduler
import GroveFHIRSchedulerUI
import SwiftUI


/// Shows the list of the current day in a time zone in which the next day begins in a moment.
struct NewDayView: View {
    @State private var timeZone: TimeZone?

    var body: some View {
        if let timeZone {
            TwoDaysView(timeZone: timeZone)
                .environment(\.timeZone, timeZone)
        } else {
            Button("Show List") {
                let secondsUntilMidnight = 20
                let offset = 86_400 - secondsUntilMidnight - Int(Date.now.timeIntervalSince1970) % 86_400
                timeZone = TimeZone(secondsFromGMT: offset > 43_200 ? offset - 86_400 : offset)
            }
        }
    }
}


/// Shows the list of the current day on a device that travels to another time zone.
struct NewTimeZoneView: View {
    var body: some View {
        TwoDaysView(timeZone: .current)
            .toolbar {
                Button("Travel") {
                    // The new time zone of the process. If the device gets one, the system sends the notification.
                    setenv("TZ", "Pacific/Kiritimati", 1)
                    NSTimeZone.resetSystemTimeZone()
                    NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
                }
            }
    }
}


/// Shows the list of the current day, which has another task than the next day.
private struct TwoDaysView: View {
    let timeZone: TimeZone

    @State private var scheduler = FHIRScheduler(identifierSystem: "https://example.org/test-app/examples")

    var body: some View {
        TaskList()
            .environment(scheduler)
            .task {
                let today = LocalDate(.now, in: timeZone)
                let tasks = [("First Day", today), ("Second Day", today.adding(days: 1))].map { title, day in
                    TaskDefinition(id: "\(day)", title: TaskDefinition.Text(title), schedule: .once(on: day), completionPolicy: .anytime, firstDay: today)
                }
                try? await scheduler.connect(to: OnDeviceSchedulerBackend(persistence: .inMemory))
                _ = try? await scheduler.setTasks(tasks, of: .main, revision: 1)
            }
    }
}
