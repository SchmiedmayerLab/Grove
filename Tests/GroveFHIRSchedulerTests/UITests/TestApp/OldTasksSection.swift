//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveFHIRScheduler
import GroveScheduler
import GroveSchedulerMigration
import SwiftUI


/// The tasks of the old scheduler, which can move to the new one.
struct OldTasksSection: View {
    @Environment(Scheduler.self) private var scheduler
    @Environment(SchedulerMigration.self) private var migration
    @EventQuery(in: .today..<Date.tomorrow) private var events

    var body: some View {
        Section("Old Scheduler") {
            ForEach(events) { event in
                Button("Old \(event.task.id): \(event.isCompleted ? "Done" : "Open")") {
                    _ = try? event.complete(ignoreCompletionPolicy: true)
                }
            }
            Button("Create Old Tasks") {
                for id in ["medication", "stretching"] {
                    _ = try? scheduler.createOrUpdateTask(
                        id: id,
                        title: "Old Task",
                        instructions: "",
                        schedule: .daily(hour: 0, minute: 0, startingAt: .today),
                        scheduleNotifications: true
                    )
                }
            }
            Button("Move Medication") {
                Swift::Task {
                    try await migration.register(
                        [TaskDefinition(id: "medicine", title: "Medicine", schedule: .daily())],
                        as: .init("https://example.org/test-app/task-sets/moved"),
                        revision: 1,
                        renamed: ["medication": "medicine"]
                    )
                }
            }
        }
    }
}
