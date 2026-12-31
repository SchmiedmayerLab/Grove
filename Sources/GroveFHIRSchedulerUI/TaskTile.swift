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
            case .done(let canBeUndone):
                DoneTile(occurrence: occurrence, canUndo: canBeUndone && action == nil)
            case .missed:
                ClosedTile(occurrence: occurrence, status: LocalizedStringResource("Missed", bundle: .module))
            case .skipped:
                ClosedTile(occurrence: occurrence, status: LocalizedStringResource("Skipped", bundle: .module))
            case .failed:
                ClosedTile(occurrence: occurrence, status: LocalizedStringResource("Not Done", bundle: .module))
            }
        }
    }

    /// Creates a tile with a button that completes the occurrence.
    ///
    /// The user can take this back as long as they could complete the occurrence again, unless the completion has a result.
    ///
    /// The tile can't skip an occurrence. An app that lets the user do this with `FHIRScheduler.skip(_:reason:)` also has to offer
    /// `FHIRScheduler.undoSkipping(_:)`.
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
    ///   - action: What the button does. The tile shows an alert if it throws an error. The action goes on if the tile disappears.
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
                    .fixedSize(horizontal: false, vertical: true)
            } subheadline: {
                Details(occurrence: occurrence, status: nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } body: {
            if let instructions = occurrence.instructions?.localized(), !instructions.isEmpty {
                Text(instructions)
                    .font(.callout)
            }
        } footer: {
            if let action {
                TileButton(title: action.title, task: occurrence.title.localized(), action: action.perform)
            } else {
                CompleteButton(occurrence: occurrence)
            }
        }
            // VoiceOver reads the tile as one element, so the button alone isn't enough.
            .disabled(!isAllowedNow)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct DoneTile: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let occurrence: TaskOccurrence
    let canUndo: Bool

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        SimpleTile {
            layout {
                TileHeader {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.custom("Task Icon", size: 30, relativeTo: .headline))
                        .accessibilityHidden(true)
                } title: {
                    Text(occurrence.title.localized())
                        .fixedSize(horizontal: false, vertical: true)
                } subheadline: {
                    Details(occurrence: occurrence, status: LocalizedStringResource("Completed", bundle: .module))
                        .fixedSize(horizontal: false, vertical: true)
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canUndo {
                    UndoButton(occurrence: occurrence)
                }
            }
        }
    }
}


/// An occurrence that the tile doesn't offer any more.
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
                    .fixedSize(horizontal: false, vertical: true)
            } subheadline: {
                Details(occurrence: occurrence, status: status)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
            .foregroundStyle(.secondary)
    }
}


/// The status or the category of an occurrence, and its time, which tells apart several occurrences of a task on the same day.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct Details: View {
    @Environment(\.timeZone) private var timeZone
    @Environment(\.calendar) private var calendar

    let occurrence: TaskOccurrence
    /// What is shown instead of the category.
    let status: LocalizedStringResource?

    private var time: Text? {
        guard let time = occurrence.time else {
            return nil
        }
        let start = occurrence.start(in: timeZone)
        let style: Date.FormatStyle.TimeStyle = time.second == 0 ? .shortened : .standard
        let timeFormat = Date.FormatStyle(date: .omitted, time: style, calendar: calendar, timeZone: timeZone)
        guard occurrence.duration != nil else {
            return Text(start, format: timeFormat)
        }
        let end = occurrence.end(in: timeZone)
        if LocalDate(end, in: timeZone) != occurrence.date, end.timeIntervalSince(start) < 86_400 {
            // The format below would add both dates.
            return Text("\(Text(start, format: timeFormat)) – \(Text(end, format: timeFormat))", bundle: .module, comment: "The start and the end of a task")
        }
        return Text(start..<end, format: Date.IntervalFormatStyle(date: .omitted, time: style, calendar: calendar, timeZone: timeZone))
    }

    var body: some View {
        switch (status ?? occurrence.version?.category?.label, time) {
        case let (label?, time?):
            Text("\(Text(label)), \(time)", bundle: .module, comment: "The category or the status of a task, and its time")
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
        case .article: LocalizedStringResource("Article", bundle: .module)
        case .walkingTest: LocalizedStringResource("Walking Test", bundle: .module)
        case .runningTest: LocalizedStringResource("Running Test", bundle: .module)
        default: nil
        }
    }

    fileprivate var symbol: String? {
        switch self {
        case .questionnaire: "heart.text.clipboard.fill"
        case .measurement: "heart.text.square.fill"
        case .medication: "pills.circle.fill"
        case .article: "text.rectangle.page.fill"
        case .walkingTest: "figure.walk.circle.fill"
        case .runningTest: "figure.run.circle.fill"
        default: nil
        }
    }
}
