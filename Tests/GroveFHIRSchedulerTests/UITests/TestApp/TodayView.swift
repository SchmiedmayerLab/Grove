//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveFHIRScheduler
import GroveFHIRSchedulerUI
import SwiftUI


/// Shows the views of `GroveFHIRSchedulerUI`.
struct TodayView: View {
    @Environment(FHIRScheduler.self) private var scheduler
    @State private var presented: TaskOccurrence?
    @State private var date: LocalDate?

    var body: some View {
        NavigationStack {
            TaskList(on: date) { occurrence in
                if occurrence.version?.category == .questionnaire {
                    TaskTile(occurrence, buttonTitle: "Answer Questions") {
                        presented = occurrence
                    }
                } else {
                    TaskTile(occurrence)
                }
            }
                .navigationTitle(date == nil ? "Today" : "Tomorrow")
                .toolbar {
                    Button("Show Tomorrow") {
                        date = LocalDate(.now).adding(days: 1)
                    }
                    Button("Add Tasks") {
                        Task {
                            try await addTasks()
                        }
                    }
                }
        }
            .sheet(item: $presented) { occurrence in
                Button("Finish Questions") {
                    Task {
                        try await scheduler.complete(occurrence)
                        presented = nil
                    }
                }
            }
    }

    private func addTasks() async throws {
        let soon = LocalTime(.now.addingTimeInterval(20))
        let tasks = [
            TaskDefinition(
                id: "temperature",
                title: TaskDefinition.Text(localized: LocalizedStringResource("Temperature", table: "Tasks")),
                instructions: TaskDefinition.Text(localized: LocalizedStringResource("Measure your temperature.", table: "Tasks")),
                category: .measurement,
                schedule: .daily()
            ),
            TaskDefinition(
                id: "questions",
                title: "Questions",
                category: .questionnaire,
                schedule: .daily(at: "09:00", lasting: .seconds(1800)),
                completionPolicy: .anytime
            ),
            TaskDefinition(id: "soon", title: "Soon", schedule: .daily(at: soon), completionPolicy: .sameDayAfterStart)
        ]
        try await scheduler.setTasks(tasks, of: .init("https://example.org/test-app/task-sets/today"), revision: 1)
    }
}
