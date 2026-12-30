<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Comparison with `GroveScheduler`

This document compares the new scheduler with `GroveScheduler`, the one that it will replace: what both can do, what is gone, what behaves differently, and what is new.
How existing data moves is described in [Migration](migration.md). For the terms used here, see the [overview](README.md#terms).

The new scheduler was never meant to have all features of the old one, or the same programming interface ([L6](decision-log.md)).
It covers all 18 schedules of My Heart Counts, and a trial in that app [worked](migration.md#before-my-heart-counts-can-switch).

This is the state of December 2026. When a feature is added, move it to the section where it belongs.

## When an app switches

These differences are easy to miss, because the code still compiles, or because nothing fails right away:

1. **Titles aren't looked up in the string catalog by themselves.** `title: "Walk"` was localized in the old scheduler. In the new one, it is a text without translations. An app writes `title: .init(localized: "Walk")` instead, see [Texts from a string catalog](behavior.md#texts-from-a-string-catalog).
2. **The app increases the revision** when it changes, adds or removes a task. The old scheduler noticed changes by itself. If the revision stays the same, a changed task usually keeps its old content, which is only reported in `FHIRScheduler.issues`. An added or removed task still takes effect, but a device with an older release of the app can end the added one again, for all devices. See [Registering tasks](behavior.md#registering-tasks). Texts from a string catalog are the exception.
3. **The policy `sameDay` restricts something now.** It is the default in both schedulers. In the old one, it only checks that today is today, so every occurrence can be completed on every day. In the new one, an occurrence can only be completed on its date. An app that wants to allow more uses `anytime` or `afterStart`.
4. **A change applies to the whole current day.** If a task moves from 8:00 to 14:00 at noon, the open occurrence at 8:00 is gone. If the user has already done it, they see it as done, and the one at 14:00 as open.
5. **`setTasks` replaces all tasks of a set.** `createOrUpdateTask` only adds or changes one, and a task stays until the app deletes it. In the new scheduler, a task that isn't in the list ends.
6. **An app must not call `disconnect()` before it connects**, for example when it starts. This removes all reminders, also those that the user hasn't seen yet.

## Tasks that can't be expressed any more

| Kind of task | Closest alternative | State |
|---|---|---|
| Every N hours, if N doesn't divide a day and isn't a number of whole days, such as every 5 hours. The same applies to minutes. | Several tasks, for example two for every 36 hours: every 3 days at 0:00, and every 3 days at 12:00, starting one day later. Every 5 hours needs five. Every 6 hours is a daily task with four times, and every 48 hours is a task every 2 days. | [planned](occurrences.md#planned-schedules) |
| On a certain weekday of a month, such as the third Wednesday or the last Friday | None | [planned](occurrences.md#planned-schedules) |
| On several days of a month, such as the 1st and the 15th | One task for each day | no plans yet |
| Only in certain months or weeks of the year, such as every week from June to August | A task with a start date and an end, for one year at a time | no plans yet |
| Other rules of `Calendar.RecurrenceRule`, such as the first weekend day of a month or the 100th day of a year | None | no plans yet |
| In a fixed time zone, such as a call at 15:00 in Berlin | None. Tasks always follow the local time of the device. | possible later, [D7](decisions.md#d7-occurrences-follow-local-time) |
| In another calendar than the Gregorian one | None. All devices have to get the same dates ([D46](decisions.md#d46-every-platform-calculates-dates-itself)). | not planned |
| With a change that is planned for a later day (`effectiveFrom`) | Register the change on that day. A new task can have a start date in the future. | not planned, [D16](decisions.md#d16-changes-apply-right-away) |
| With a start at a point in time, such as from noon today | A start on a date. The whole first day counts, also times that are already over. | not planned |
| With an end at a point in time, or after a number of occurrences that isn't a multiple of the times per day | An end on a date | not planned, [D22](decisions.md#d22-ends-after-n-times-is-stored-as-an-end-date) |

These still work, although they look different:

- **Every year on a certain date:** the start date has to be on that day, for example `.yearly(starting: .on("2027-12-24"))`. The old scheduler had separate parameters for the month and the day.
- **On the last day of every month:** `.monthly(onDay: 31)`.
- **A single task that is added at any time,** for example by the user: it gets a task set of its own. Another device shows it without knowing the set. To change or end it, that device needs the name of the set and a higher revision, and there is no simple way to read them yet. This was tried with two devices, see [Q8](decisions.md#open-questions).

## What both can do

| Topic | Details |
|---|---|
| Schedules | once, daily, weekly, monthly and yearly, with an interval. Several weekdays, which needed a custom rule in the old scheduler, and several times a day. An `.hourly` schedule becomes a daily one with several times. |
| Duration | the whole day, until the end of the day, or a fixed time |
| End | never, by date, or after a number of occurrences |
| Completion policies | the same five. `duringEvent` is called `during`. |
| Categories | questionnaire, measurement, medication, and an app's own ones. Articles, walking tests and running tests are built in now. Before, `GroveStudy` added them. |
| Attached values | any `Codable` value, as a property that a macro creates: `@UserInfoEntry` instead of `@Property` |
| History | Past days keep the title and the schedule that they had. Registering a task that hasn't changed writes nothing. |
| Reminders | when an occurrence starts or at another time, at 9:00 for whole days, 30 at a time, quietly until the user has decided, with a refresh in the background. An app can change them or leave them out. |
| Views | a list of the tasks of a day, and a tile for a task |
| Storage | on the device or in memory |
| Studies | The tasks of a study come from its definition. The new scheduler only does this part. `StudyManager` still collects the health data, see [Studies](studies.md). |
| Systems | iOS 18, macOS 15 and watchOS 11 |

## What is different

### Tasks and completions

| Topic | `GroveScheduler` | New scheduler |
|---|---|---|
| Storage | SwiftData on the device | FHIR resources in an exchangeable backend |
| `Task` | a Swift class for the definition | `ServiceRequest` in FHIR, a small Swift type in apps |
| `Outcome` | one per event, can't be undone | a FHIR `Task`, several are possible, can be undone |
| Identity of an occurrence | exact start `Date` | local date and time |
| Registering | one task at a time. Changes are noticed. | a whole [task set](behavior.md#registering-tasks) with a revision |
| Registering and completing | immediately | `async`. Both can fail, and registering can have to wait for the server. |
| Changed task | applies from that moment on, so earlier occurrences of the day stay as they were | applies to the whole current day |
| A task changes after the user has done a later occurrence | The change fails, or the completions are deleted. | The completions stay. |
| Removed task | deleted together with its outcomes | ended. What the user did stays. |
| Users | one database for everybody who uses the device | separate data for every user, with `connect(to:)` and `disconnect()` |
| Id of a task | any text | only ASCII characters without spaces. Otherwise, the whole set is refused. The migration can rename old ids. |
| Attached value that can't be encoded | left out without a message | refused when the task is registered |

### Dates and times

| Topic | `GroveScheduler` | New scheduler |
|---|---|---|
| Schedules | anything `Calendar.RecurrenceRule` can express | the [supported schedules](occurrences.md#supported-schedules) |
| Travelling | A repeating task with a time stays in the time zone in which it was stored. 9:00 in Berlin is 3:00 in New York, until the app registers the task again. A task that takes the whole day can be shown a day or two too early further west. | always the local time of the device |
| Days before a task was registered | shown too, if the task starts earlier and the app also asks for a day from the registration on | not shown ([D24](decisions.md#d24-a-new-task-has-no-occurrences-in-the-past)). A task that is due once on a date that is already over isn't stored, and nothing is reported. An app can pass an earlier `firstDay`. |
| Day 29, 30 or 31 in a shorter month | the month is skipped | last day of the month |
| Every year on 29 February | 1 March in other years | 28 February in other years |
| Start of the week | depends on the user's region | Monday |
| Completion policy `sameDay` | doesn't restrict anything, because it only checks that today is today | only on the day of the occurrence |
| Completion policy `sameDayAfterStart` | from the start on, without an end, for the same reason | from the start until the end of that date |

### Texts

| Topic | `GroveScheduler` | New scheduler |
|---|---|---|
| Stored as | `String.LocalizationValue`, the key in the app's string catalog | the text with all its translations. Texts from the app's string catalog are stored too, and still updated from there. |
| Changed text in the catalog | The old key has to stay in the catalog, because older versions of the task need it. | Old versions keep their text, so keys can be removed. |
| Tasks created from data | can hardly be translated | bring their own translations |
| Markdown and grammar agreement in titles | possible | not possible |

### Reminders

| Topic | `GroveScheduler` | New scheduler |
|---|---|---|
| Reminder of a task with a time | breaks through a Focus if the app is allowed to | a normal notification. The app can change it with `TaskRemindersConstraint`. |
| Task that is due in more than four weeks | only gets a reminder if the reminders are planned again in the last four weeks | planned up to a year ahead, if there are few reminders |
| Reminder that was already delivered | stays | disappears when the task is done. If that happened on another device, it disappears when this one learns about it, which can take [many hours](behavior.md#refreshing-in-the-background). |
| Whole-day task that is done before 9:00 | is still reminded of | no reminder |
| Changed title or reminder time | A reminder that is already planned can keep the old one. | Planned reminders follow every change. |
| Refresh in the background | plans more reminders | also asks the server what has happened on other devices. It has [another identifier](migration.md#both-schedulers-side-by-side) in the app's `Info.plist`. |
| Signing out | Reminders stay until the app deletes the tasks. | `disconnect()` removes all reminders. |
| Leaving out reminders | for a whole task | for each occurrence |
| Tapping a reminder | gives the id of the task | gives the exact occurrence |

### Studies

| Topic | `StudyManager` | New scheduler |
|---|---|---|
| When the user takes part | stored by `StudyManager` | [stored by the app](studies.md#when-a-user-takes-part) |
| Leaving a study, or a study that loses a component | deletes the tasks with everything the user did | ends the tasks. What the user did stays. |
| A study changes the day of a one-time task that depends on the enrollment or another event | participants whose task already has a day keep it | the task moves for everyone, see [The start date](behavior.md#the-start-date) |
| The user does something again before the task that follows it is due | The task moves to the later day. | The task comes twice, unless both lead to the same day, see [D36](decisions.md#d36-every-trigger-leads-to-a-follow-up). |
| A task after the enrollment or another event, without a time in the study | due at the time of day at which the event happened | takes the whole day |
| What the user has to do for a task | stored with the task, as `studyScheduledTaskAction` | looked up in the current version of the study, with `component(for:in:)`. It is `nil` if the study doesn't have the component any more, and the app then hides the open task. |
| `activation` | the day on which the study was set up on a device, so these tasks come again after the app was installed again | the same as the enrollment |

## What is gone

| Feature of `GroveScheduler` | State |
|---|---|
| Queries with SwiftData predicates, `@EventQuery` and tags | not planned, [D53](decisions.md#d53-apps-filter-occurrences-with-their-own-code). A SwiftUI view that calls `occurrences(on:)` or `occurrences(in:)` updates by itself, and an app filters the result. |
| Listing all tasks and all of their versions | no plans yet. An occurrence has its version. |
| Calculating the dates of a schedule without storing a task, for example for a preview | no plans yet |
| The dates from which on an occurrence can or can't be completed any more | no plans yet. `TaskTile` updates itself. |
| Values attached to an outcome, also after completing it | possible later, [D51](decisions.md#d51-a-completion-refers-to-its-result). A completion can refer to results. |
| Deleting a task together with its completions | not planned, because no change may delete what the user did ([R7](README.md#rules-that-must-not-be-broken)). `OnDeviceSchedulerBackend.deleteAllData()` deletes everything of a user on the device. |
| Completing something although the policy doesn't allow it | not planned |
| Choosing how attached values are encoded | not planned, [D42](decisions.md#d42-an-app-can-attach-values-to-a-task). Texts, numbers, `true` and `false` are stored as FHIR values, and everything else as JSON. |
| Choosing for each task how its reminders are grouped | not planned, [D28](decisions.md#d28-reminders-are-grouped-by-task). An app can still set the `threadIdentifier` itself, in `TaskRemindersConstraint`. |
| Choosing how far ahead reminders are planned, and the public identifiers of the notifications | no plans yet. The scheduler looks four weeks ahead, or a year if there are few reminders. |
| Repeating notifications, which never run out | possible later, see [How many reminders](behavior.md#how-many-reminders) |
| Storing a schedule or a policy as `Codable` | no plans yet |

The views were kept simple on purpose, so that the rest can be decided when an app needs it. They don't have these yet:

- a sheet with more information about a task,
- an app's own header, footer or alignment of a tile, and the button and the header as separate views,
- an app's own names and icons for categories. A category of the app has neither,
- a button that stays when the task is done, so that the user can do it again,
- a list over several days, a heading such as "Tomorrow", and the day in a tile,
- sample data for previews. A preview uses `OnDeviceSchedulerBackend(persistence: .inMemory)`.

## What is new

| Topic | Details |
|---|---|
| **Several devices** | With `GroveFirebaseFHIRScheduler`, all devices of a user show the same, also after the app was installed again. Changes made offline are sent later. |
| **FHIR** | Everything stored is FHIR R4, so servers and other platforms can read and write it. An app can read the resources too. |
| **Undoing** | A completion can be taken back. |
| **Skipping** | The user or a study can skip an occurrence, with a reason, and take that back. A server can also close one as failed. |
| **Results** | A completion refers to its results, such as questionnaire answers. |
| **Tasks that follow others** | "3 days after the walking test" works without a study too. Skipping the walking test counts as well, and undoing it takes the open follow-up back, unless something else leads to it too. |
| **Task sets** | Tasks that an app leaves out of a set end by themselves the next time it registers that set. A whole set can be ended and resumed. Starting over is only possible with a study. |
| **Start of a schedule** | A task can start on the day on which it is registered, on a certain date, or on one that only counts for the first version. |
| **State for the user interface** | An app can tell whether there is nothing to do or the tasks couldn't be loaded, which changes haven't been sent yet, and what went wrong. |
| **Views** | `TaskTile` completes a task without any code and lets the user undo that. It shows errors and says whether something was missed, skipped or not done. A list without a date moves on to the next day. |
| **Taking part in a study** | A user can leave, resume or start over, and the end can be known in advance. |
| **Moving old data** | `GroveSchedulerMigration` moves tasks, completions and start dates. |
| **Linux** | The core and the storage also build on Linux, without reminders and string catalogs. |

An app can choose between Grove's backends, but it can't write its own ([L64](decision-log.md)).

## When the old scheduler can go

`GroveScheduler` can't be removed yet, even if no app uses it any more:

- `GroveStudy` still registers its tasks there.
- `GroveStudyDefinition` uses its types for completion policies and notifications.
- `GroveSchedulerMigration` reads its database, so it is needed as long as there are users whose data hasn't moved.
