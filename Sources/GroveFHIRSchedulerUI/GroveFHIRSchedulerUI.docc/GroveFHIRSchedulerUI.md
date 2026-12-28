# ``GroveFHIRSchedulerUI``

<!--
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#
-->

Show the tasks of a `FHIRScheduler`, and let the user complete them.

## Overview

``TaskList`` shows the tasks of one day, and ``TaskTile`` shows one of them:

```swift
import GroveFHIRSchedulerUI
import SwiftUI

struct TodayView: View {
    var body: some View {
        NavigationStack {
            TaskList()
                .navigationTitle("Today")
        }
    }
}
```

The list needs the `FHIRScheduler` in the configuration of your app, which Grove passes on to all views.

### Do something before a task is done

By default, the user completes a task with a button, and can take that back while the task can still be completed. For a task that your app has to do something for, create a tile with a button of your own, and complete the occurrence when the user has finished:

```swift
import GroveFHIRScheduler

struct TodayView: View {
    @Environment(FHIRScheduler.self) private var scheduler
    @State private var presentedOccurrence: TaskOccurrence?

    var body: some View {
        TaskList { occurrence in
            if occurrence.version?.category == .questionnaire {
                TaskTile(occurrence, buttonTitle: "Answer Questions") {
                    presentedOccurrence = occurrence
                }
            } else {
                TaskTile(occurrence)
            }
        }
            .sheet(item: $presentedOccurrence) { occurrence in
                QuestionsView { answers in
                    try await scheduler.complete(occurrence, result: answers)
                    presentedOccurrence = nil
                }
            }
    }
}
```

`QuestionsView` stands for a view of your app that passes on a FHIR reference to the answers. Import only this type with `import class ModelsR4.Reference`, because FHIR also has types called `Task` and `Observation`.

### Build your own views

A view that needs more than this can use the scheduler directly. `FHIRScheduler.occurrences(in:)` returns all occurrences of several days, and a view that calls it updates by itself when a task or a completion changes. If it shows the current day, pass the new date when your app gets `NSCalendarDayChanged` or `NSSystemTimeZoneDidChange`. ``TaskTile`` works in every list.

## Topics

- ``TaskList``
- ``TaskTile``
