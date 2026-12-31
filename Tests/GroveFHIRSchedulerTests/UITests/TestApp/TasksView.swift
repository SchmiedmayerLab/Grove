//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Grove
import GroveFHIRScheduler
import SwiftUI
import UserNotifications


struct TasksView: View {
    /// After how many seconds "Remind Soon" reminds the user.
    private static let delay = UserDefaults.standard.double(forKey: "reminderDelay")

    @Environment(FHIRScheduler.self) private var scheduler
    @Environment(OpenedReminder.self) private var openedReminder
    @State private var numberOfReminders = 0
    @State private var problem: String?

    /// A revision that is higher than all earlier ones.
    private var revision: Int {
        Int(Date.now.timeIntervalSince1970)
    }

    var body: some View {
        List {
            Section("Today") {
                ForEach(scheduler.occurrences(in: LocalDate(.now)...LocalDate(.now).adding(days: 1)).filter { $0.date == LocalDate(.now) || $0.id.task.value == "walk" }) { occurrence in
                    let title = occurrence.title.localized()
                    Button("\(title): \(occurrence.state == .done ? "Done" : "Open")") {
                        perform {
                            if occurrence.state == .done {
                                try await scheduler.undoCompletion(of: occurrence)
                            } else {
                                try await scheduler.complete(occurrence)
                            }
                        }
                    }
                }
            }
            actions
            OldTasksSection()
            Section("State") {
                Text("Reminders: \(numberOfReminders)")
                Text("Opened: \(openedReminder.occurrence?.task.value ?? "none")")
                if let problem {
                    Text(problem)
                }
            }
        }
            .task {
                while !Task.isCancelled {
                    numberOfReminders = await UNUserNotificationCenter.current().pendingNotificationRequests().count
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
    }

    private var actions: some View {
        Section("Actions") {
            Button("Register Tasks") {
                perform(registerTasks)
            }
            Button("Remind Soon") {
                perform(registerReminder)
            }
            Button("Allow Notifications") {
                perform {
                    _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                }
            }
            Button("Remove Reminders") {
                UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
            }
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                problem = "Problem: \(error)"
            }
        }
    }

    private func registerTasks() async throws {
        let tasks = [
            TaskDefinition(id: "blood-pressure", title: "Blood Pressure", category: .measurement, schedule: .daily()),
            TaskDefinition(id: "weight", title: "Weight", category: .measurement, schedule: .daily())
        ]
        try await scheduler.setTasks(tasks, of: .main, revision: revision)
    }

    private func registerReminder() async throws {
        // Shortly before midnight, this is already tomorrow.
        let date = Date.now.addingTimeInterval(Self.delay)
        let task = TaskDefinition(
            id: "walk",
            title: "Walk",
            instructions: "Go for a walk.",
            schedule: .once(on: LocalDate(date)),
            completionPolicy: .anytime,
            reminder: .at(LocalTime(date))
        )
        try await scheduler.setTasks([task], of: .init("https://example.org/test-app/task-sets/reminder"), revision: revision)
    }
}


extension LocalTime {
    init(_ date: Date) {
        let components = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        self = LocalTime(hour: components.hour ?? 0, minute: components.minute ?? 0, second: components.second ?? 0) ?? "00:00"
    }
}
