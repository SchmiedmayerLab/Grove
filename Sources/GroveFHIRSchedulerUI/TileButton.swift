//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order

import Foundation
import GroveFHIRScheduler
import GroveViews
import OSLog
import SwiftUI


private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "GroveFHIRSchedulerUI")


/// The button of a tile. It shows an alert if its action fails.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TileButton: View {
    // periphery:ignore - only its binding is used
    @State private var viewState: ViewState = .idle

    let title: LocalizedStringResource
    /// The title of the task, so that UI tests can tell the buttons of a list apart.
    let task: String
    let action: @MainActor () async throws -> Void

    var body: some View {
        AsyncButton(state: $viewState) {
            try await perform(action)
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: 30)
        }
            .buttonStyleGlassProminent()
            .accessibilityIdentifier("\(title.key): \(task)")
            .viewStateAlert(state: $viewState)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct CompleteButton: View {
    @Environment(FHIRScheduler.self) private var scheduler

    let occurrence: TaskOccurrence

    var body: some View {
        TileButton(title: LocalizedStringResource("Complete", bundle: .module), task: occurrence.title.localized()) {
            try await store {
                _ = try await scheduler.complete(occurrence)
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct UndoButton: View {
    @Environment(FHIRScheduler.self) private var scheduler
    @Environment(\.timeZone) private var timeZone
    // periphery:ignore - only its binding is used
    @State private var viewState: ViewState = .idle

    let occurrence: TaskOccurrence

    var body: some View {
        AsyncButton(state: $viewState) {
            try await perform {
                try await store {
                    // Another completion can have arrived since the tile was shown, and it can have a result.
                    try await scheduler.undoCompletion(of: occurrence) { current in
                        TaskTile.Status(of: current, at: .now, in: timeZone) == .done(canBeUndone: true)
                    }
                }
            }
        } label: {
            Text("Undo", bundle: .module)
                #if !os(macOS)
                .frame(minWidth: 44, minHeight: 44)
                #endif
                .contentShape(.rect)
        }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("Undo: \(occurrence.title.localized())")
            .viewStateAlert(state: $viewState)
    }
}


/// Runs the action of a button, and replaces the errors of the scheduler with ones that say something to the user.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
private func perform(_ action: @escaping @MainActor () async throws -> Void) async throws {
    do {
        // `AsyncButton` cancels its action when the button disappears, for example when the user opens another tab.
        try await Task {
            try await action()
        }.value
    } catch let error as FHIRScheduler.CompletionError {
        throw ReadableError(error)
    }
}


/// Stores something that the user has done. If the backend fails, its error only says something to a developer.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
func store(_ action: @MainActor () async throws -> Void) async throws {
    do {
        try await action()
    } catch let error as FHIRScheduler.CompletionError {
        throw error
    } catch {
        logger.error("What the user has done couldn't be stored: \(error)")
        throw ReadableError.notStored
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
enum ReadableError: LocalizedError {
    case notAllowedNow
    case notAvailable
    case notStored

    var errorDescription: String? {
        switch self {
        case .notAllowedNow: String(localized: "You can't do this task at the moment.", bundle: .module)
        case .notAvailable: String(localized: "This task isn't available any more.", bundle: .module)
        case .notStored: String(localized: "This couldn't be saved. Try again.", bundle: .module)
        }
    }

    init(_ error: FHIRScheduler.CompletionError) {
        self = switch error {
        case .notAllowedNow: .notAllowedNow
        case .notConnected, .unknownOccurrence: .notAvailable
        }
    }
}
