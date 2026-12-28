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
import SwiftUI


/// The button of a tile. It shows an alert if its action fails.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TileButton: View {
    @State private var viewState: ViewState = .idle

    let title: LocalizedStringResource
    /// The title of the task. A list can have several buttons with the same title, so VoiceOver reads this too.
    let task: String
    let action: @MainActor () async throws -> Void

    var body: some View {
        AsyncButton(state: $viewState, action: action) {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: 30)
        }
            .buttonStyleGlassProminent()
            .accessibilityLabel(Text("\(Text(title)): \(task)", bundle: .module, comment: "The title of a button, and the task that it belongs to"))
            .viewStateAlert(state: $viewState)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct CompleteButton: View {
    @Environment(FHIRScheduler.self) private var scheduler

    let occurrence: TaskOccurrence

    var body: some View {
        TileButton(title: LocalizedStringResource("Complete", bundle: .module), task: occurrence.title.localized()) {
            try await withReadableErrors {
                _ = try await scheduler.complete(occurrence)
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct UndoButton: View {
    @Environment(FHIRScheduler.self) private var scheduler
    @State private var viewState: ViewState = .idle

    let occurrence: TaskOccurrence

    var body: some View {
        let title = Text("Undo", bundle: .module)
        AsyncButton(state: $viewState) {
            try await withReadableErrors {
                _ = try await scheduler.undoCompletion(of: occurrence)
            }
        } label: {
            title
        }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("\(title): \(occurrence.title.localized())", bundle: .module))
            .viewStateAlert(state: $viewState)
    }
}


/// Replaces the errors of the scheduler with ones that say something to the user.
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
private func withReadableErrors(_ action: () async throws -> Void) async throws {
    do {
        try await action()
    } catch let error as FHIRScheduler.CompletionError {
        throw ReadableError(error: error)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct ReadableError: LocalizedError {
    let error: FHIRScheduler.CompletionError

    var errorDescription: String? {
        switch error {
        case .notAllowedNow:
            String(localized: "You can't do this task at the moment.", bundle: .module)
        case .notConnected, .unknownOccurrence:
            String(localized: "This task isn't available any more.", bundle: .module)
        }
    }
}
