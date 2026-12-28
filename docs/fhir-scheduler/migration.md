<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Migration from `GroveScheduler`

This document describes how existing data moves to the new scheduler, and what is different for apps that switch.
For the terms used here, see the [overview](README.md#terms).

The module `GroveSchedulerMigration` implements it. Only the part for the tasks of a study is missing, see [Before My Heart Counts can switch](#before-my-heart-counts-can-switch).

## Both schedulers side by side

The new scheduler is a separate module. An app can contain both, and move over step by step.
The new one is called `GroveFHIRScheduler` ([D14](decisions.md#d14-a-new-module-next-to-the-old-one)).
The two share no stored data, no notification identifiers and no background task identifiers.

iOS only keeps one request for a refresh in the background per app, so the two would get in each other's way. While an app contains both, it only allows the new one in its `Info.plist`: `<bundle id>.tasks.refresh`, and not `<bundle id>.scheduler.refresh`. The old scheduler then plans its reminders again whenever the app is opened.

Each task belongs to only one of them at a time. Otherwise the user sees it twice and gets two reminders.

## What is imported

The old data only exists on the device, so every device that still has it imports it.
If a user has two devices, their completions are added together.

| Old data | What happens |
|---|---|
| Completions (`Outcome`) | Each one becomes a `Task` with the status `completed`. |
| Start dates of the schedules | They stay, so that "every 2 weeks" keeps its rhythm. See [The start date](#the-start-date). |
| Missed occurrences | They are shown again, back to the last change of the task's schedule ([D30](decisions.md#d30-missed-occurrences-go-back-to-the-last-change-of-a-schedule)). See [The first day](#the-first-day). |
| Old versions of tasks | Not imported ([D11](decisions.md#d11-the-migration-imports-completions-and-start-dates-but-no-old-versions)). The device keeps them, see [below](#the-old-store-stays-on-the-device). |
| Values attached to tasks and outcomes | Not imported. |
| Completions of tasks that the app no longer has | Not imported. The app can ask for them. |

The history before the migration is therefore shown with the current wording and schedule.
A completion that doesn't match the current schedule is kept and shown on its own date (R7).

## Steps

The migration works per task, because an app can move its tasks at different times.
An app registers its task set with the migration instead of the scheduler, every time it starts:

```swift
try await migration.register(tasks, as: "https://example.org/my-app/task-sets/main", revision: 4, renamed: ["blood-pressure": "bp"])
```

A task moves if the old scheduler has one with the same id, or with an old id that the app lists. An old id that is listed belongs to the listed task, also if a new task uses the same id.
The set contains the tasks that move now and all tasks that have moved before. Tasks that are left out would be [ended](behavior.md#what-happens-to-each-task).

1. The new scheduler connects to the user's backend and catches up (R11). If the server can't be reached, all following steps wait. Until then, the old scheduler shows the tasks.
2. The tasks that aren't stored yet get the start date and the first day that they had in the old scheduler. Then the set is [registered](behavior.md#registering-tasks).
3. The old completions of the tasks that move are read, and a `Task` is written for each one that isn't there yet. This doesn't wait until the server has confirmed the tasks, so that the user doesn't see them without their completions.
4. The old completions are read again, because the user can complete something while they are stored. If there are new ones, step 3 is repeated.
5. The device records that the tasks have moved. From then on, the old scheduler leaves them out. A task that has no version in the new scheduler doesn't move, because its completions would have nothing to point to.

Between steps 2 and 5, both schedulers show the tasks. This only takes a moment, and is accepted.

After step 5, a screen that was already open can still complete something in the old scheduler. The migration notices this and imports it. It also looks for such completions whenever the app starts.

Whether a completion has been imported can be seen from its id, because it is the same in both schedulers. An undone completion isn't imported again, because its `Task` still exists.

If the migration is interrupted, it starts again from the beginning the next time.
This is safe, because writing a completion twice has no effect (B4).
Completions are written in parts of up to 100, because servers limit how much can be stored at once. Those that fit an occurrence exactly are written first, so an interrupted import ends with the same result.

If the old store can't be read, nothing is registered, and the app gets an error. The app then decides whether it registers its tasks without the old data.

### Moving tasks step by step

A task that moves in a later release of the app is imported then.
This changes the task set, so the release needs a higher revision than the one before. Otherwise, an older release on another device would treat the new task as removed and end it.

A study that only uses the revision of its study definition doesn't fulfill this: two releases of the app can use the same study definition and move different tasks.
How the revision of a study is built is part of [Q7](decisions.md#open-questions).

### Stopping the old scheduler

`GroveScheduler` remembers which tasks have moved, in a file next to its database. It creates no events and no reminders for them any more ([D32](decisions.md#d32-the-old-scheduler-hides-moved-tasks-itself)).
Its lists and its reminders are updated as soon as a task moves.
The tasks and their completions stay in the database, and an app can still ask for the tasks themselves.

`StudyManager`, which registers the tasks of a study today, can therefore register moved tasks again without any effect.
It deletes tasks that a study doesn't contain any more, together with their completions. If a release removes a task from a study, its old completions are lost, whether or not the app migrates.

### The start date

If the app doesn't set a start date for a task, it is the date of the first event in the old scheduler.
This isn't always the old start date: a task that is due every 2 weeks on Mondays can start on a Wednesday. Weeks started on Sunday in some regions, so the new scheduler could otherwise choose the other week.

Some apps let their tasks start on the current day whenever they are launched, which creates a new old version every day. The rhythm of the last version counts. The start date is the earliest first event of any version that leads to the same rhythm, so that the task has a past.

If two devices have different start dates, the first one that is stored applies.

This is only for tasks without a start date that the app knows. A study calculates the [start dates](behavior.md#the-start-date) of its tasks from the enrollment, also when they move to the new scheduler.

### The first day

A task applies from the day after the last date on which the old and the new schedule differ in the number of occurrences, up to yesterday. If they never differ, it is the date of the first event in the old scheduler.
Only the number per date is compared, not the times: a task that has moved from 6:00 to 9:00 is still due on the same dates.
Months that the old scheduler skipped, because they have no 31st, are a difference as well.

A task that is due once applies from its start date, so it stays open until the user does it.

The first day is only used if the task isn't stored yet. If a new device of the user registers the tasks before the one with the old data, missed occurrences from before that day aren't shown. Completions are.

### Converting a completion

- **Task:** the app says which new task each old task became, because only the app knows this. `GroveStudy` will do it for study tasks.
- **Date and time:** the old scheduler stored the start of an event as a point in time. It is converted to a local date and time in the time zone of the old version's recurrence rule, which contains the one it was created in. A one-time task has no such rule, so the device's current time zone is used. The same applies to all other old dates.
- **Whole-day events:** the old scheduler started them at midnight on the device, which may have been in another time zone than the rule. Their date is the one whose midnight in the rule's time zone is closest.
- **Occurrence:** each occurrence takes at most one completion from each device ([D31](decisions.md#d31-an-old-completion-counts-for-the-same-day)). They are assigned in two steps:
  1. Every completion whose date and time are the same as those of an occurrence gets this occurrence.
  2. The others, in the order of their old start, get the occurrence that is still free and whose date and time are nearest, or the earlier one if two are equally near. Only occurrences on the same date can be chosen. For a task that is due once, it can also be its occurrence on another date, if that date is over or at most one day away. One day is allowed because the old time zone is unknown. If it is still to come, the user should do the task again ([D18](decisions.md#d18-when-a-study-moves-a-task-it-moves-for-everyone)).

  A whole-day occurrence counts as starting at 0:00. A completion that has already been imported keeps its occurrence. If a later one has the same date and time as this occurrence, the occurrence has two completions, which is allowed (R5). An undone completion takes no occurrence.
- **No matching occurrence:** the completion keeps its converted date, and its time unless it was a whole-day event.
- **`focus`:** the version that applies on the date of the occurrence. If there is none, it is the [latest version](behavior.md#what-happens-to-each-task) of the task, or the last written one if there is no latest version.
- **`executionPeriod.end`:** the old completion date, with the UTC offset of the same time zone at that moment.
- **`authoredOn` and `lastModified`:** the time of the import.
- **`grove-scheduler-migrated-from`:** the id and the `effectiveFrom` of the old version, and the original start.

These rules were tested with random histories in the old scheduler's own database. An import of real data from an app hasn't been tried yet.

### Whose data it is

The old store doesn't record which user it belongs to.
It is only imported for the first user who is signed in when the app registers its tasks with the migration (**assumption A26**). The device remembers this user.

If another user signs in later, nothing is imported for them, unless the old store contains no completions any more. Whatever it records from then on belongs to the new user. This is the case after the data was [deleted](#the-old-store-stays-on-the-device), or if the last user had left their study, because `StudyManager` deletes its tasks and completions then.

Tasks that have moved stay hidden in the old scheduler for all users of the device.

### The old store stays on the device

A later release may import the old versions of tasks too. To make this possible:

- the old store is kept after the import,
- every migrated completion notes which old version it came from, and
- the app deletes the old data when the user signs out, because it doesn't say whose data it is. The migration has a function for this. It also says which completions haven't been imported, so that the app can warn the user first.

Such an import would also have to move the completions that were already migrated from the current version to the right old one. How to do this without breaking R4 is open.

## What is different

| Topic | `GroveScheduler` | New scheduler |
|---|---|---|
| Storage | SwiftData on the device | FHIR resources in an exchangeable backend |
| `Task` | a Swift class for the definition | `ServiceRequest` in FHIR, a small Swift type in apps |
| `Outcome` | one per event, can't be undone | a FHIR `Task`, several are possible, can be undone |
| Identity of an occurrence | exact start `Date` | local date and time |
| Changed task | applies from that moment on, so earlier occurrences of the day stay as they were | applies to the whole current day |
| Texts | `String.LocalizationValue` | stored translations, or the app's string catalog |
| Schedules | anything `Calendar.RecurrenceRule` can express | the [supported schedules](occurrences.md#supported-schedules) |
| Every N hours | any N | several times a day, if N divides 24 |
| Day 29, 30 or 31 in a shorter month | the month is skipped | last day of the month |
| Every year on 29 February | 1 March in other years | 28 February in other years |
| Reminder of a task with a time | breaks through a Focus if the app is allowed to | a normal notification. The app can change it with `TaskRemindersConstraint`. |
| Start of the week | depends on the user's region | Monday |
| Completion policy `sameDay` | doesn't restrict anything, because it only checks that today is today | only on the day of the occurrence |
| Completion policy `sameDayAfterStart` | from the start on, without an end, for the same reason | from the start until the end of that date |
| A study changes the day of a one-time task that depends on the enrollment or another event | participants whose task already has a day keep it | the task moves for everyone, see [The start date](behavior.md#the-start-date) |

These features of `GroveScheduler` don't have an equivalent yet:

| Feature | State |
|---|---|
| Queries with SwiftData predicates, and tags | open question [Q13](decisions.md#open-questions) |
| Values attached to a task or an outcome, also after completing it | open question [Q5](decisions.md#open-questions) |
| Creating or changing a single task at any time | open question [Q8](decisions.md#open-questions) |
| Grouping reminders together or under a custom name | not planned, [D28](decisions.md#d28-reminders-are-grouped-by-task) |
| Repeating notifications, which never run out | possible later, see [How many reminders](behavior.md#how-many-reminders) |
| Completing something although the policy doesn't allow it | not planned |

Reminder identifiers must not start with `<bundle id>.scheduler.notification`, because the old scheduler removes all pending notifications with that prefix.

## Before My Heart Counts can switch

My Heart Counts is an app for a heart study, and the reason for this redesign. It uses `GroveScheduler` through `GroveStudy`, which turns a study's definition into tasks.

**Tasks that follow a completion.** Every completed ECG leads to another ECG 5 days later, and every completed 6-minute walk test to another one 14 days later.
These need [relative schedules](occurrences.md#relative-schedules-planned), which aren't part of the first iteration.
Until then, both tasks have to stay in the old scheduler, together with the first ECG and the first walk test, because the old scheduler only reacts to its own completions. The other tasks can move.

**Tasks that start with the activation.** Other tasks are due a number of days after the study was activated on a device.
For several devices to agree, the activation has to happen once per user instead of once per installation, or become a [recorded event](occurrences.md#recorded-events).

**A task without a time.** One task is due 2 days after the activation without a time of day. In `GroveScheduler`, it gets the time of the activation. In the new scheduler, it takes the whole day.
