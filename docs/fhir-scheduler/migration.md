<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Migration from `GroveScheduler`

This document describes how existing data moves to the new scheduler, and what is different for apps that switch.
For the terms used here, see the [overview](README.md#terms).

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
| Start dates of the schedules | The app passes them in when it registers its tasks in the new scheduler, so that "every 2 weeks" keeps its rhythm. See [Start dates](#start-dates). |
| The first day of each task | The app passes it in as the first day of the active period, so that the history starts at the right time. |
| Old versions of tasks | Not imported. The device keeps them, see below. |
| Values attached to tasks and outcomes | Not imported. |
| Completions of tasks that the app no longer has | Not imported, and reported to the app. |

The history before the migration is therefore shown with the current wording and schedule.
If a schedule changed in the past, the new scheduler can't tell what was missed under the old one.
A completion that doesn't match the current schedule is kept and shown on its own date (R7).

## Steps

The migration works per task, because an app can move its tasks at different times.
Until a task has been imported, the app keeps showing it from the old scheduler.

1. The new scheduler connects to the user's backend and catches up (R11).
2. The app registers its task set, which contains the tasks that move now and all tasks that have moved before. Tasks that are left out would be [ended](behavior.md#what-happens-to-each-task). The tasks that move get their start dates and first days.
3. The migration reads the old completions of the tasks that move, and writes a `Task` for each of them.
4. When these are stored, the device records that these tasks have moved. From then on, the app only shows them from the new scheduler, and the old one stops reminding about them.
5. Every time the app starts, and once right after step 4, the migration looks for old completions of moved tasks that haven't been imported, and imports them. The user can complete something while the import is running, or in a screen that was already open during the switch.

Whether a completion has been imported can be seen from its id, because it is the same in both schedulers. An undone completion isn't imported again, because its `Task` still exists.

If the migration is interrupted, it starts again from the beginning the next time.
This is safe, because writing a completion twice has no effect (B4).

### Moving tasks step by step

A task that moves in a later release of the app is imported then.
This changes the task set, so the release needs a higher revision than the one before. Otherwise, an older release on another device would treat the new task as removed and end it.

A study that only uses the revision of its study definition doesn't fulfill this: two releases of the app can use the same study definition and move different tasks.
How the revision of a study is built is part of [Q7](decisions.md#open-questions).

### Stopping the old scheduler

The old scheduler has to be stopped for the tasks that have moved, not only silenced once.
It rebuilds its reminders at various times, for example when a task changes or in the background. It has to leave out the moved tasks every time, which `SchedulerNotificationsConstraint` allows.
Reminders that are already scheduled only disappear with a rebuild, so the migration has to start one with `manuallyScheduleNotificationRefresh()`.

`StudyManager`, which registers the tasks of a study today, can also register moved tasks again, or delete them together with their completions. It has to leave them out as well.

### Start dates

The old scheduler stores a start date as a point in time. It is converted to a local date in the time zone of the task's recurrence rule, which contains the one it was created in. The same applies to the first day of each task.

For a task that is due every 2 or more weeks on a given weekday, the app passes the date of the first old occurrence instead of the start date.
Weeks started on Sunday in some regions, so the new scheduler could otherwise choose the other week.

If two devices have different start dates, the first one that is stored applies.

This is only for tasks without a start date that the app knows. A study calculates the [start dates](behavior.md#the-start-date) of its tasks from the enrollment, also when they move to the new scheduler.

### Converting a completion

- **Task:** the app says which new task each old task became, because only the app knows this. `GroveStudy` does it for study tasks.
- **Date and time:** the old scheduler stored the start of an event as a point in time. It is converted to a local date and time in the time zone of the old version's recurrence rule. A one-time task has no such rule, so the device's current time zone is used.
- **Whole-day events:** the old scheduler started them at midnight on the device, which may have been in another time zone than the rule. Their date is the one whose midnight in the rule's time zone is closest.
- **Occurrence:** each occurrence takes at most one completion from each device. They are assigned in two steps:
  1. Every completion whose date and time are the same as those of an occurrence gets this occurrence.
  2. The others, in the order of their old start, get the occurrence on the same date that is still free and whose time is nearest, or the earlier one if two are equally near. For one-time tasks, it can also be the nearest one within a day, because their old time zone is unknown. If a study moves such a task by a day in the same release, an old completion then counts for the new day. This is accepted, because the participant has done the task.

  A whole-day occurrence counts as starting at 0:00. A completion that has already been imported keeps its occurrence. If a later one has the same date and time as this occurrence, the occurrence has two completions, which is allowed (R5).
- **No matching occurrence:** the completion keeps its converted date, and its time unless it was a whole-day event.
- **`focus`:** the version that applies on the date of the occurrence. If there is none, it is the [latest version](behavior.md#what-happens-to-each-task) of the task, or the last written one if there is no latest version. A task without any version can't be imported yet, and is tried again later.
- **`executionPeriod.end`:** the old completion date, with the UTC offset of the same time zone at that moment.
- **`authoredOn` and `lastModified`:** the time of the import.
- **`grove-scheduler-migrated-from`:** the id and the `effectiveFrom` of the old version, and the original start.

**Assumption (A10):** these rules for finding the occurrence. A trial import with real data has to show whether they work.

### Whose data it is

The old store doesn't record which user it belongs to.
It is only imported for the user who is signed in when the app first starts with the new scheduler.

### The old store stays on the device

A later release may import the old versions of tasks too. To make this possible:

- the old store is kept after the import,
- every migrated completion notes which old version it came from, and
- the old store is deleted when the user signs out, because it doesn't say whose data it is. If something hasn't been imported or sent yet, the app has to warn the user first.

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

Months that the old scheduler skipped show up as missed for existing users.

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
