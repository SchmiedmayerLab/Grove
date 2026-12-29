//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order

public import GroveFHIRScheduler
public import SwiftUI


/// Shows the tasks of one day.
///
/// ```swift
/// NavigationStack {
///     TaskList()
///         .navigationTitle("Today")
/// }
/// ```
///
/// The list uses the `FHIRScheduler` of your app. It updates when a task or a completion changes, also if that happened on another device. Without a date, it
/// also moves on when a new day begins. A list with a date stays on that date.
///
/// By default, the user completes every task with a button. To do something else for some of the tasks, such as asking questions, create their tiles yourself:
///
/// ```swift
/// TaskList { occurrence in
///     if occurrence.version?.category == .questionnaire {
///         TaskTile(occurrence, buttonTitle: "Answer Questions") {
///             presentedOccurrence = occurrence
///         }
///     } else {
///         TaskTile(occurrence)
///     }
/// }
/// ```
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskList<Tile: View>: View {
    @Environment(\.timeZone) private var timeZone

    private let date: LocalDate?
    private let tile: (TaskOccurrence) -> Tile

    public var body: some View {
        if let date {
            TasksOfDay(date: date, tile: tile)
        } else {
            TimeDependent { now in
                timeZone.start(of: LocalDate(now, in: timeZone).adding(days: 1))
            } content: { now in
                TasksOfDay(date: LocalDate(now, in: timeZone), tile: tile)
            }
        }
    }

    /// Creates a list with tiles of your own.
    ///
    /// - Parameters:
    ///   - date: The day, or `nil` for the current one.
    ///   - tile: Creates the view for an occurrence, usually a ``TaskTile``. This isn't a filter: return a view for every occurrence.
    public init(on date: LocalDate? = nil, @ViewBuilder tile: @escaping (TaskOccurrence) -> Tile) {
        self.date = date
        self.tile = tile
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskList where Tile == TaskTile {
    /// Creates a list in which the user completes every task with a button.
    ///
    /// - Parameter date: The day, or `nil` for the current one.
    public init(on date: LocalDate? = nil) {
        self.init(on: date) { TaskTile($0) }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct TasksOfDay<Tile: View>: View {
    @Environment(FHIRScheduler.self) private var scheduler

    let date: LocalDate
    let tile: (TaskOccurrence) -> Tile

    var body: some View {
        let occurrences = scheduler.occurrences(on: date)
        List {
            ForEach(occurrences) { occurrence in
                Section {
                    tile(occurrence)
                }
            }
        }
            #if !os(macOS)
            .listSectionSpacing(.compact)
            #endif
            .overlay {
                if occurrences.isEmpty {
                    NoTasks(state: scheduler.loadingState)
                }
            }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct NoTasks: View {
    let state: FHIRScheduler.LoadingState

    private var description: Text? {
        switch state {
        case .loading, .signedOut: nil
        case .failed: Text("Your tasks can't be loaded at the moment.", bundle: .module)
        case .notLoaded: Text("Your tasks haven't been loaded yet. This can take a moment, and your device has to be online.", bundle: .module)
        // If the device has tasks, but none on this day, it doesn't matter whether it is online.
        case .notUpdated, .loaded: Text("There is nothing to do on this day.", bundle: .module)
        }
    }

    var body: some View {
        if state == .loading {
            ProgressView()
        } else {
            ContentUnavailableView {
                Label {
                    Text("No Tasks", bundle: .module)
                } icon: {
                    Image(systemName: "checklist")
                        .accessibilityHidden(true)
                }
            } description: {
                description
            }
        }
    }
}


#if DEBUG
@available(iOS 18, macOS 15, watchOS 11, *)
#Preview {
    @Previewable @State var scheduler = FHIRScheduler(identifierSystem: "https://example.org/preview/tasks", backend: OnDeviceSchedulerBackend(persistence: .inMemory))

    NavigationStack {
        TaskList()
            .navigationTitle("Today")
    }
        .environment(scheduler)
        .task {
            let tasks = [
                TaskDefinition(
                    id: "bp",
                    title: "Measure your blood pressure",
                    instructions: "Sit down and relax for five minutes first.",
                    category: .measurement,
                    schedule: .daily(at: "09:00", lasting: .seconds(1800))
                ),
                TaskDefinition(id: "walk", title: "Go for a walk", schedule: .daily())
            ]
            _ = try? await scheduler.register(tasks, as: "https://example.org/preview/task-sets/main", revision: 1)
        }
}
#endif
