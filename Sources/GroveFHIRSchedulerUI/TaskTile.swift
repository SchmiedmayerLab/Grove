//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order

public import Foundation
public import GroveFHIRScheduler
import GroveViews
public import SwiftUI


/// Shows an occurrence of a task, and lets the user complete it.
///
/// The tile contains the title and the instructions of the task, its category and its time. The button is only enabled while the
/// `TaskDefinition.CompletionPolicy` of the task allows it. Once the occurrence is done, missed, skipped or closed, the tile says so instead.
///
/// ```swift
/// List(scheduler.occurrences(on: date)) { occurrence in
///     TaskTile(occurrence)
/// }
/// ```
///
/// If the user has to do something in your app first, pass a title for the button and what it does. Complete the occurrence when they have finished:
///
/// ```swift
/// TaskTile(occurrence, buttonTitle: "Answer Questions") {
///     presentedOccurrence = occurrence
/// }
/// ```
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskTile: View {
    /// What the button of an open occurrence does, if it doesn't just complete it.
    fileprivate struct Action {
        let title: LocalizedStringResource
        let perform: @MainActor () async throws -> Void
    }

    @Environment(\.timeZone) private var timeZone

    private let occurrence: TaskOccurrence
    private let action: Action?

    public var body: some View {
        TimeDependent { now in
            Status.nextChange(of: occurrence, after: now, in: timeZone)
        } content: { now in
            switch Status(of: occurrence, at: now, in: timeZone) {
            case .open(let isAllowedNow):
                OpenTile(occurrence: occurrence, action: action, isAllowedNow: isAllowedNow)
            case .done:
                // The app knows what belongs to a completion that it has made itself, so only the app can take it back.
                DoneTile(occurrence: occurrence, canUndo: action == nil && occurrence.completions.allSatisfy(\.results.isEmpty))
            case .missed:
                ClosedTile(occurrence: occurrence, status: LocalizedStringResource("Missed", bundle: .module))
            case .skipped:
                ClosedTile(occurrence: occurrence, status: LocalizedStringResource("Skipped", bundle: .module))
            case .failed:
                ClosedTile(occurrence: occurrence, status: LocalizedStringResource("Not Done", bundle: .module))
            }
        }
    }

    /// Creates a tile with a button that completes the occurrence. The user can take this back.
    ///
    /// - Parameter occurrence: The occurrence.
    public init(_ occurrence: TaskOccurrence) {
        self.occurrence = occurrence
        self.action = nil
    }

    /// Creates a tile with a button of your own.
    ///
    /// The button doesn't complete the occurrence. Call `FHIRScheduler.complete(_:result:)` when the user has done the task.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence.
    ///   - buttonTitle: The title of the button.
    ///   - action: What the button does. The tile shows an alert if it throws an error.
    public init(_ occurrence: TaskOccurrence, buttonTitle: LocalizedStringResource, action: @escaping @MainActor () async throws -> Void) {
        self.occurrence = occurrence
        self.action = Action(title: buttonTitle, perform: action)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct OpenTile: View {
    let occurrence: TaskOccurrence
    let action: TaskTile.Action?
    let isAllowedNow: Bool

    var body: some View {
        SimpleTile {
            TileHeader {
                CategoryIcon(category: occurrence.version?.category)
            } title: {
                Text(occurrence.title.localized())
            } subheadline: {
                Details(occurrence: occurrence)
            }
        } body: {
            if let instructions = occurrence.instructions?.localized(), !instructions.isEmpty {
                Text(instructions)
                    .font(.callout)
            }
        } footer: {
            if let action {
                TileButton(title: action.title, task: occurrence.title.localized(), action: action.perform)
                    .disabled(!isAllowedNow)
            } else {
                CompleteButton(occurrence: occurrence)
                    .disabled(!isAllowedNow)
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct DoneTile: View {
    let occurrence: TaskOccurrence
    let canUndo: Bool

    var body: some View {
        SimpleTile {
            HStack {
                CompletedTileHeader {
                    Text(occurrence.title.localized())
                }
                if canUndo {
                    Spacer()
                    UndoButton(occurrence: occurrence)
                }
            }
        }
    }
}


/// An occurrence that the user can't complete any more.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ClosedTile: View {
    let occurrence: TaskOccurrence
    let status: LocalizedStringResource

    var body: some View {
        SimpleTile {
            TileHeader {
                CategoryIcon(category: occurrence.version?.category)
            } title: {
                Text(occurrence.title.localized())
            } subheadline: {
                Text(status)
            }
        }
            .foregroundStyle(.secondary)
    }
}


/// The category and the time of an occurrence, as far as it has them.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct Details: View {
    @Environment(\.timeZone) private var timeZone
    @Environment(\.calendar) private var calendar

    let occurrence: TaskOccurrence

    private var time: Text? {
        guard occurrence.time != nil else {
            return nil
        }
        let start = occurrence.start(in: timeZone)
        guard occurrence.duration != nil else {
            return Text(start, format: Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: timeZone))
        }
        let format = Date.IntervalFormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: timeZone)
        return Text(start..<occurrence.end(in: timeZone), format: format)
    }

    var body: some View {
        switch (occurrence.version?.category?.label, time) {
        case let (label?, time?):
            Text("\(Text(label)), \(time)", bundle: .module, comment: "The category and the time of a task")
        case let (label?, nil):
            Text(label)
        case let (nil, time):
            time
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct CategoryIcon: View {
    let category: TaskDefinition.Category?

    var body: some View {
        if let symbol = category?.symbol {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .font(.custom("Task Icon", size: 30, relativeTo: .headline))
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .accessibilityHidden(true)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Category {
    /// The name that the user sees, or `nil` for a category of the app.
    fileprivate var label: LocalizedStringResource? {
        switch self {
        case .questionnaire: LocalizedStringResource("Questionnaire", bundle: .module)
        case .measurement: LocalizedStringResource("Measurement", bundle: .module)
        case .medication: LocalizedStringResource("Medication", bundle: .module)
        default: nil
        }
    }

    fileprivate var symbol: String? {
        switch self {
        case .questionnaire: "heart.text.clipboard.fill"
        case .measurement: "heart.text.square.fill"
        case .medication: "pills.circle.fill"
        default: nil
        }
    }
}
