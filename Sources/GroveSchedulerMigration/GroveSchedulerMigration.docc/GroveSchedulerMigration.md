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
    [TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .daily(at: "09:00"), reminder: .atStart)],
    as: "https://example.org/my-app/task-sets/main",
    revision: 1,
    renamed: ["blood-pressure": "bp"]
)
```

A task moves if the old scheduler has one with the same id, or with an id that is listed in `renamed`. As soon as it has moved, `@EventQuery`, `Scheduler.queryEvents(for:predicate:)` and the reminders of the old scheduler leave it out. You don't have to change them.

For the tasks of a study, the module `GroveFHIRStudy` calls this function with the right ids.

You can let your tasks move one after another, in different releases of the app. Increase the revision whenever another one moves, and always register all tasks that have moved so far.

### What the user sees

- **Completed tasks** stay completed. If the time of a task has changed, a completion counts for the nearest time on the same day.
- **Missed tasks** go back to the last time that the schedule of the task has changed. The new scheduler only knows the current schedule, so it can't say what was missed before.
- **Tasks that are due once** stay visible until the user does them.

The completion policy `.sameDay` is stricter in the new scheduler. It only allows the day on which a task is due, but the old scheduler always allowed other days too. Use `.anytime` or `.afterStart` for tasks that the user can still do later, also for missed ones.

The old titles and instructions, and values that your app has attached to tasks or outcomes, don't move.

- Important: Every outcome becomes a completion. If your app marks outcomes that mean something else, such as "skipped", don't move these tasks yet.

### When the user signs out

The old scheduler doesn't know whose data it contains, so the migration records who signs in. What the old scheduler contains when the first user signs in belongs to them. When someone else signs in, only what they do from then on is theirs.

Delete the old data when a user signs out, because it stays on the device otherwise. Do this before you disconnect the scheduler:

```swift
let isEverythingStored = try migration.unimportedOutcomes().isEmpty && scheduler.pendingChanges.isEmpty
if isEverythingStored || userWantsToSignOutAnyway {
    try migration.deleteEarlierData()
}
scheduler.disconnect()
```

Both functions only look at what the user who is signed in has done, so another user on the same device doesn't lose anything. ``SchedulerMigration/unimportedOutcomes()`` also contains the outcomes of tasks that your app doesn't have any more. If you keep the data, the user gets the rest of it when they sign in again on this device.

### Go back to the old scheduler

The old scheduler leaves out tasks that have moved, in all later releases of your app. If you have to go back to it, call `Scheduler.showMovedTasksAgain()` when the app starts. What the user has done in the new scheduler in the meantime doesn't move back.

## Topics

### Moving tasks

- ``SchedulerMigration``
