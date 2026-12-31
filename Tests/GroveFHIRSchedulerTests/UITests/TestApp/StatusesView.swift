//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveFHIRScheduler
import GroveFHIRSchedulerUI
import ModelsR4
import SwiftUI


/// Shows a day in the past, so that there is a tile in every status. The scheduler still believes that it is noon on that day.
struct StatusesView: View {
    private struct Failure: LocalizedError {
        let errorDescription: String? = "The questions can't be shown."
    }

    private static let day: LocalDate = "2026-03-02"

    @State private var backend = OnDeviceSchedulerBackend(persistence: .inMemory)
    @State private var scheduler = FHIRScheduler(
        identifierSystem: "https://example.org/test-app/examples",
        environment: FHIRScheduler.Environment(now: { TimeZone.current.date(of: day, at: "12:00") })
    )
    @State private var isExercising = false
    @State private var isFinished = false

    var body: some View {
        if isExercising {
            Text(isFinished ? "Finished" : "Exercising")
        } else {
            TaskList(on: Self.day) { occurrence in
                switch occurrence.id.task.value {
                case "questions":
                    TaskTile(occurrence, buttonTitle: "Answer Questions") {
                        throw Failure()
                    }
                case "exercise":
                    TaskTile(occurrence, buttonTitle: "Start") {
                        // This removes the tile while its action is still running.
                        isExercising = true
                        try await Swift::Task.sleep(for: .seconds(1))
                        isFinished = true
                    }
                default:
                    TaskTile(occurrence)
                }
            }
                .environment(scheduler)
                .task {
                    try? await addTasks()
                }
        }
    }

    private func addTasks() async throws {
        let day = Self.day
        let tasks = [
            TaskDefinition(id: "questions", title: "Questions", category: .questionnaire, schedule: .once(on: day), completionPolicy: .anytime),
            TaskDefinition(id: "reading", title: "Reading", category: .article, schedule: .once(on: day, at: "08:00")),
            TaskDefinition(id: "pulse", title: "Pulse", category: .measurement, schedule: .once(on: day, at: "09:00"), completionPolicy: .anytime),
            TaskDefinition(id: "walk", title: "Walk", category: .walkingTest, schedule: .once(on: day, at: "11:45", lasting: .seconds(1800))),
            TaskDefinition(id: "exercise", title: "Exercise", schedule: .once(on: day, at: "17:30"), completionPolicy: .afterStart),
            TaskDefinition(id: "pills", title: "Pills", category: .medication, schedule: .once(on: day, at: "18:00")),
            TaskDefinition(
                id: "sleep",
                title: "Sleep",
                instructions: "Wear your watch at night.",
                category: .measurement,
                schedule: .once(on: day, at: "22:00", lasting: .seconds(9 * 3600)),
                completionPolicy: .afterStart
            )
        ]
        try await scheduler.connect(to: backend)
        try await scheduler.setTasks(tasks, of: .main, revision: 1)
        for occurrence in scheduler.occurrences(on: day) {
            switch occurrence.id.task.value {
            case "reading":
                // The scheduler can read this status, but only a server writes it.
                var failure = try TaskOccurrence.Completion(of: occurrence, by: occurrence.subject, at: .now, in: .current, result: nil).resource
                failure.status = FHIRPrimitive(TaskStatus.failed)
                try await backend.save([.complete(failure)])
            case "pulse":
                try await scheduler.complete(occurrence)
            case "pills":
                try await scheduler.skip(occurrence)
            default:
                break
            }
        }
    }
}
