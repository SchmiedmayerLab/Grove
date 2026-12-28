# ``GroveSchedulerMigration``

<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

Moves the tasks of an app from `GroveScheduler` to `GroveFHIRScheduler`.

## Overview

`GroveScheduler` stores tasks only on the device. [`GroveFHIRScheduler`](../../GroveFHIRScheduler/GroveFHIRScheduler.docc/GroveFHIRScheduler.md) stores them as FHIR resources, which all devices of a user can share. This module lets existing users keep their history when an app switches.

### Set it up

Add both schedulers and the migration to the configuration of your app:

```swift
Scheduler()
FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks")
SchedulerMigration()
```

iOS only keeps one request for a refresh in the background per app. So only allow the one of the new scheduler in your app's `Info.plist`: `<bundle id>.tasks.refresh`, and not `<bundle id>.scheduler.refresh`.

### Move the tasks

Connect the new scheduler when the user is signed in. Then register your tasks with the migration instead of the scheduler, every time the app starts:

```swift
scheduler.connect(to: backend)
try await migration.register(
    [TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .daily(at: "09:00"), reminder: .atStart)],
    as: "https://example.org/my-app/task-sets/main",
    revision: 1,
    renamed: ["blood-pressure": "bp"]
)
```

A task moves if the old scheduler has one with the same id, or with an id that is listed in `renamed`. As soon as it has moved, `@EventQuery`, `Scheduler.queryEvents(for:predicate:)` and the reminders of the old scheduler leave it out. You don't have to change them.

You can let your tasks move one after another, in different releases of the app. Increase the revision whenever another one moves, and always register all tasks that have moved so far.

### What the user sees

- **Completed tasks** stay completed. If the time of a task has changed, a completion counts for the nearest time on the same day.
- **Missed tasks** go back to the last time that the schedule of the task has changed. The new scheduler only knows the current schedule, so it can't say what was missed before.
- **Tasks that are due once** stay open until the user does them.

The old titles and instructions, and values that your app has attached to tasks or outcomes, don't move.

### When the user signs out

The old scheduler doesn't know whose data it contains. The data moves to the first user who is signed in, and never to another one. Delete it when this user signs out:

```swift
if try migration.unimportedOutcomes().isEmpty, scheduler.pendingChanges.isEmpty {
    try migration.deleteEarlierData()
}
```

## Topics

### Moving tasks

- ``SchedulerMigration``
