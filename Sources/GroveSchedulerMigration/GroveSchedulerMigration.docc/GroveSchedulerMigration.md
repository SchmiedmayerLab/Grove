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
try await scheduler.connect(to: backend)
try await migration.register(
    [TaskDefinition(id: "bp", title: .init(localized: "Measure your blood pressure"), schedule: .daily(at: "09:00"), reminder: .atStart)],
    as: "https://example.org/my-app/task-sets/main",
    revision: 1,
    renamed: ["blood-pressure": "bp"]
)
```

A task moves if the old scheduler has one with the same id, or with an id that is listed in `renamed`. As soon as it has moved, `@EventQuery`, `Scheduler.queryEvents(for:predicate:)` and the reminders of the old scheduler leave it out. You don't have to change them.

For the tasks of a study, the module `GroveFHIRStudy` calls this function with the right ids.

You can let your tasks move one after another, in different releases of the app. Increase the revision whenever another one moves, and always register all tasks that have moved so far.

### What to change in your code

- **Titles and instructions:** `title: "Measure your blood pressure"` isn't looked up in your string catalog any more. Use `title: .init(localized: "Measure your blood pressure")`.
- **Revision:** increase it whenever you change, add or remove a task. Otherwise, a changed task usually stays as it was, which is only reported in `FHIRScheduler.issues`. A task that you have added can disappear again without a message, because a device with an older release of your app ends it. If you only correct a text in your string catalog, you don't have to.
- **Completion policy:** `.sameDay` is stricter in the new scheduler, and it is the default. It only allows the day on which a task is due, but the old scheduler always allowed other days too. Use `.anytime` or `.afterStart` for tasks that the user can still do later, also for missed ones.

### What the user sees

- **Completed tasks** stay completed. If the time of a task has changed, a completion counts for the nearest time on the same day.
- **Missed tasks** go back to the last time that the schedule of the task has changed. The new scheduler only knows the current schedule, so it can't say what was missed before.
- **Tasks that are due once** stay visible until the user does them.

The old titles and instructions, and values that your app has attached to tasks or outcomes, don't move.

- Important: These values are deleted together with the old tasks, see <doc:#The-old-data>. If your app needs them, for example a measurement that it has stored with an outcome, read them before you call `register` for the first time. Values of a task can go into the `userInfo` of its new definition.

### Skipped tasks

The old scheduler only knows that a task was done. If your app lets the user skip a task, and stores this with the outcome, tell the migration how to recognize it:

```swift
import ModelsR4

SchedulerMigration { outcome in
    outcome.skipReason.map { CodeableConcept(text: $0.asFHIRStringPrimitive()) }
}
```

- Important: Without this, every outcome is imported as done, and this can't be corrected later.

### Tasks that follow others

If the new schedule of a task starts `.after(_:days:)` another one, the migration reads from the old versions of the task what the user has done. This works for the tasks of `StudyManager`, which creates a new version whenever the user has done the other task. If a task follows itself, it also finds completions that the old scheduler has deleted, because the user did the task before its time.

### The old data

The next time that your app starts, the migration deletes the tasks that have moved in the old scheduler, together with their outcomes. It only does this if the server has confirmed everything, and if all outcomes of a task are in the new scheduler. You don't have to do anything for this, but keep calling `register` as long as there can be users whose data hasn't moved.

Tasks that you haven't moved yet stay in the old scheduler. So do outcomes that couldn't be imported, for example because your app doesn't have their task any more. ``SchedulerMigration/unimportedOutcomes()`` returns them. When you don't need the old scheduler any more, delete the rest with ``SchedulerMigration/deleteEarlierData()``.

The old scheduler doesn't know whose data it contains. Everything moves to the user who is signed in when you call `register`. If different people can sign in on a device, delete the old data when someone signs out, before you disconnect the scheduler. Otherwise, the next user gets everything that hasn't been deleted yet:

```swift
let isEverythingStored = try migration.unimportedOutcomes().isEmpty && scheduler.pendingChanges.isEmpty
if isEverythingStored || userWantsToSignOutAnyway {
    try migration.deleteEarlierData()
}
scheduler.disconnect()
```

### Go back to the old scheduler

The old scheduler leaves out tasks that have moved, in all later releases of your app. If you have to go back to it, call `Scheduler.showMovedTasksAgain()` when the app starts, and register your tasks there again. What the migration has deleted and what the user has done in the new scheduler don't come back.

## Topics

### Moving tasks

- ``SchedulerMigration``
