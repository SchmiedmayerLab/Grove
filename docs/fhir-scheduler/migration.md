<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Migration from `GroveScheduler`

This document describes how existing data moves to the new scheduler, and what is different for apps that switch.
For the terms used here, see the [overview](README.md#terms).

The module `GroveSchedulerMigration` implements it. For the tasks of a study, `GroveFHIRStudy` [adds what is needed](studies.md#moving-from-studymanager).

## Both schedulers side by side

The new scheduler is a separate module. An app can contain both, and move over step by step.
The new one is called `GroveFHIRScheduler` ([D14](decisions.md#d14-a-new-module-next-to-the-old-one)).
The two share no stored data, no notification identifiers and no background task identifiers.

iOS only keeps one request for a refresh in the background per app, so the two would get in each other's way. While an app contains both, it only allows the new one in its `Info.plist`: `<bundle id>.tasks.refresh`, and not `<bundle id>.scheduler.refresh`. The old scheduler then only plans its reminders again when the app is opened after the date on which they run out, or when one of its tasks changes. Its log suggests to allow its refresh too, which doesn't apply here.

Each task belongs to only one of them at a time. Otherwise the user sees it twice and gets two reminders.

## What is imported

The old data only exists on the device, so every device that still has it imports it. For a study, this only happens while the user takes part in it.
If a user has two devices, their completions are added together.

| Old data | What happens |
|---|---|
| Completions (`Outcome`) | Each one becomes a `Task` with the status `completed`. If the app says that the user has skipped the event, the status is `cancelled`. |
| Completions that the old scheduler has deleted | They are restored for tasks that follow themselves, see [Tasks that follow others](#tasks-that-follow-others). |
| Start dates of the schedules | They stay, so that "every 2 weeks" keeps its rhythm, unless the app sets another one. See [The start date](#the-start-date). |
| Missed occurrences | They are shown again, back to the last change of the task's schedule ([D30](decisions.md#d30-missed-occurrences-go-back-to-the-last-change-of-a-schedule)). See [The first day](#the-first-day). |
| Old versions of tasks | Not imported ([D11](decisions.md#d11-the-migration-imports-completions-and-start-dates-but-no-old-versions)), and deleted together with their tasks. |
| Values attached to tasks and outcomes | Not imported, and deleted together with their tasks. An app that needs them has to read them before it moves the tasks. An app that marks outcomes as skipped tells the migration which ones, and why (`SchedulerMigration(skipReason:)`). Otherwise, they are imported as done, and this can't be corrected later. |
| Completions of tasks that the app no longer has | Not imported. They stay in the old scheduler, and the app can ask for them. |

What has moved is then [deleted](#deleting-the-old-data) in the old scheduler.

The history before the migration is therefore shown with the current wording and schedule.
A completion that doesn't match the current schedule is kept and shown on its own date (R7).

## Steps

The migration works per task, because an app can move its tasks at different times.
An app registers its task set with the migration instead of the scheduler, every time it starts:

```swift
try await migration.register(tasks, as: "https://example.org/my-app/task-sets/main", revision: 4, renamed: ["blood-pressure": "bp"])
```

A task moves if the old scheduler has one with the same id, or with an old id that the app lists. An old id that is listed belongs to the listed task, also if a new task of the same set uses the same id. A task of another set must not use an old id of a different task.
The set contains the tasks that move now and all tasks that have moved before. Tasks that are left out would be [ended](behavior.md#what-happens-to-each-task).

1. The new scheduler connects to the user's backend and catches up (R11). If the server can't be reached, all following steps wait. Until then, the old scheduler shows the tasks.
2. The tasks that aren't stored yet get the start date and the first day that they had in the old scheduler. Then the set is [registered](behavior.md#registering-tasks).
3. The old completions of the tasks that move are read, and a `Task` is written for each one that isn't there yet. This doesn't wait until the server has confirmed the tasks, so that the user doesn't see them without their completions.
4. The old completions are read again, because the user can complete something while they are stored. If there are new ones, step 3 is repeated.
5. The device records that the tasks have moved. From then on, the old scheduler leaves them out. A task that has no version in the new scheduler doesn't move, because its completions would have nothing to point to.

6. The next time that the app starts, and the server has confirmed everything, the moved tasks are [deleted](#deleting-the-old-data) in the old scheduler.

If the server refuses a new task after step 5, the old scheduler shows it again.

Between steps 2 and 5, both schedulers show the tasks. This only takes a moment, and is accepted.

After step 5, a screen that was already open can still complete something in the old scheduler. The migration notices this and imports it. It also looks for such completions whenever the app starts, until the tasks are deleted.

Whether a completion has been imported can be seen from its id, because it is the same in both schedulers. An undone completion isn't imported again, because its `Task` still exists.

If the migration is interrupted, it starts again from the beginning the next time.
Completions are written in parts of up to 100, because servers limit how much can be stored at once. An interrupted import ends with the same result, because the next one assigns the others in the same order.

If one completion of a part is on the server already, the server refuses the whole part (B9). This happens if two devices have the same old store, for example because one was set up from a backup of the other. The import then runs again and leaves out what is there by now.

If the old store can't be read, the app gets an error, and the scheduler tries again later. Nothing is registered as long as one of the tasks isn't stored yet. An app can decide to register its tasks without the old data instead.

### Moving tasks step by step

A task that moves in a later release of the app is imported then.
This changes the task set, so the release needs a higher revision than the one before. Otherwise, an older release on another device would treat the new task as removed and end it.

The tasks of a study can't move step by step. All of them move together, except those that [the rules leave out](studies.md#which-schedules-become-tasks).

### Stopping the old scheduler

`GroveScheduler` remembers which tasks have moved, in a file next to its database. It creates no events and no reminders for them any more ([D32](decisions.md#d32-the-old-scheduler-hides-moved-tasks-itself)).
Its lists and its reminders are updated as soon as a task moves.

A release that goes back to the old scheduler has to tell it to show the moved tasks again, with `showMovedTasksAgain()`, and to register them there again. What was deleted since the move and what the user has done in the new scheduler don't come back.

`StudyManager`, which registers the tasks of a study today, can therefore register moved tasks again without any effect.
It deletes tasks that a study doesn't contain any more, together with their completions. If a release removes a task from a study, its old completions are lost, whether or not the app migrates.

### The start date

If the app doesn't set a start date for a task, it is the date of the first event in the old scheduler.
This isn't always the old start date: a task that is due every 2 weeks on Mondays can start on a Wednesday. Weeks started on Sunday in some regions, so the new scheduler could otherwise choose the other week.

Some apps let their tasks start on the current day whenever they are launched, which creates a new old version every day. The rhythm of the last version counts. The start date is the earliest first event of any version from which the schedule is also due on the first event of the last version, so that the task has a past. For a schedule that is due on the day of its start date in a month, that day has to be the same, because 28 and 29 February are only the same day in some years. The end of the schedule has to stay the same too. If the last version starts in the future, its first event is the start date.

If two devices have different start dates, the first one that is stored applies.

This is only for tasks without a start date that the app knows. A study calculates the [start dates](behavior.md#the-start-date) of its tasks from the enrollment, also when they move to the new scheduler.
In regions where weeks start on Sunday, such a task can move to the other week if it is due every 2 weeks on a Sunday. This follows from [D21](decisions.md#d21-weeks-start-on-monday).

### The first day

A task applies from the day after the last date on which the old and the new schedule differ in the number of occurrences, up to yesterday. If they never differ, it is the date of the first event in the old scheduler.
Only the number per date is compared, not the times: a task that has moved from 6:00 to 9:00 is still due on the same dates.
Months that the old scheduler skipped, because they have no 31st, are a difference as well.
"Yesterday" is the last date that is over both on the device and in the time zone of the task.

If the schedule has no due date from then on, the task applies from its last due date. It needs an occurrence, or it isn't stored, and its completions can't be imported. This one can show up as missed although it wasn't due in the old scheduler.

A task that is due once applies from its start date, so it stays visible until the user does it. Whether they still can depends on the completion policy: `sameDay` only allows the day itself, but always allowed other days [in the old scheduler](#what-is-different).

For a task that follows others, see [below](#tasks-that-follow-others).

The first day is only used if the task isn't stored yet. If a new device of the user registers the tasks before the one with the old data, missed occurrences from before that day aren't shown. Completions are.
The tasks of a study then [count from the day on which the user has joined](studies.md#registering), so all missed occurrences since then are shown, also those from before a change of the schedule.

### Tasks that follow others

The old scheduler can't express that a task follows others. `StudyManager` creates a new version of the follow-up instead whenever the user has done the other task, and this version is due once.
If the user does the other task before its time, `StudyManager` creates the next version before that time too. This deletes the completion, because the old scheduler doesn't allow a completion after the end of a version.
My Heart Counts has an ECG that is due at noon every 5 days, so every ECG that a participant did in the morning of its day has lost its completion.

What the user has done is therefore read from the old versions:

1. Versions one after another with the same start belong to one **event**. They only differ in something else, such as the text.
2. The user did the trigger when the first of these versions was created (`effectiveFrom`).

If the task follows itself, the user has done an event as soon as the task got another one. The old scheduler only deletes the completion if this happened before the time of the event.
So a completion is restored if there is none, and if the next event was created before the time of this one. If the next event was created later, there would still be a completion. The user did something else then that the task follows.

If several tasks have got another event at the same time, this tells what the user did. "At the same time" means within a minute, because `StudyManager` creates the events a moment after the completion:

- If one of them has a completion, the user did that one.
- If the ECG and a walk have both got another event, and the walk doesn't follow the ECG, the user did the walk. An ECG wouldn't have changed it.
- If they follow each other, the user did the one that was due first.

The completion of another trigger can be gone too. The old scheduler deletes the completions of all events that are still to come whenever a task changes, for example its text. If the user did a walk at 9:00 that was due at noon, and the walk changed at 10:00, nothing tells any more whether the walk or an early ECG led to the next ECG. So nothing is restored for an ECG if the user can have done another trigger at that moment without a trace. The ECG is open again then. This is the case if the trigger changed later, while its event was still to come:

- If the trigger is due once, this is the time from the version with this event until the change.
- If it repeats, it is only the day of the change, in the time zone of its rule. It is no time at all if it takes the whole day, because its event has started already.
- If it follows itself, it usually gets another event as soon as the user has done it, which tells it. The next event is only the same as the last one on one day: the number of days before the event. So only this day counts.

These rules were tested with random users whose every action is known.

A restored completion is marked with `restored`, because the old scheduler doesn't say whether the user did or skipped the event. It is imported as done ([D37](decisions.md#d37-a-completion-that-the-old-scheduler-has-deleted-is-imported-as-done)).
Nothing is restored for an event for which something was imported before, also if the user has undone it since. The imported `Task` names the old version for this.

**Accepted:**

- Completions of other tasks aren't restored, because it wouldn't be certain. If the user did the first ECG before its day, and its text has changed before that day, its completion is gone. The ECG is then open again in both schedulers, and the next one comes when the user has done it again.
- A task that follows itself is assumed to have done so in all old versions that are due once. If a study first had a fixed date for it and moved this date, the old date looks as if it was done.
- If the user does two things within the same minute, the wrong one can be restored, because both count as the same moment.
- Completions that are still there are always imported. One that was deleted isn't restored if the import has already stored something for its old version. A version that began at a date that FHIR can't express, such as `Date.distantPast`, is only known by the id of its task. So if something was imported for such a version, on another device or before the app went back to the old scheduler, a deleted completion of another event in it isn't restored.
- An old version of a task with an empty id isn't known at all. If an app goes back to the old scheduler and migrates again, an undone completion of such a task can come back.
- If an app registers a task that has moved in the old scheduler again, with a version that applies from a time before the move, and changes it on the same day, fewer completions are restored for the tasks that follow it.

**The first day** is the local date on which the first of these versions was created. No trigger before that day led to a follow-up. It isn't moved to the last time that the user has joined, because the task would then not know the last trigger from before.

**The occurrence** of a completion is found through its trigger, and not with the old date. The study can have changed the number of days since, and `StudyManager` keeps the date of an event that is still to come:

1. The trigger is the completion of this device because of which the event was created. This is at most a minute before the first version with the event. If there are several, it is the nearest one.
2. The trigger was imported for an occurrence. The completion gets the [follow-up of this occurrence](occurrences.md#which-day-a-follow-up-is-due), also if another device has completed it as well, or if the task has another schedule by now.

If the trigger leads nowhere, for example because the task had another schedule by then, the completion keeps its old date and time.

If the trigger isn't known, for example because the old scheduler has deleted its completion, it depends on the version that applies on the old date in the new scheduler, or on the latest version if there is none:

- If the task follows others in this version, the day of an event that was due once is calculated: it is the day on which the event was created plus the smallest number of days. If this version doesn't apply on that day, or if the old task was a repeating one, the completion keeps its old date and time.
- Otherwise, it is converted [like all others](#converting-a-completion), but never gets the date and time of a completion whose trigger is known.

The completions of all these tasks are assigned in the order in which the user made them, because each one can lead to the next. If the import is interrupted, the next one gives the same result.
If the number of days has changed, two old events can lead to the same day. They count for one occurrence then, which has both completions.

If the user did two ECGs on the same day, the old scheduler has never shown another one, because the next event would have been the same. In the new scheduler, they go on.

**Accepted:** if a user has done the same events on two devices, but on different days, each device had its own series in the old scheduler. No completion is lost, but for which day the later ones count depends on which device imports first. There can be two open events then, see [Which day a follow-up is due](occurrences.md#which-day-a-follow-up-is-due).

**Accepted:** if a device without the old data registers the tasks first, they only apply from that day on. A follow-up that was due before then, and all that would come after it, are lost on both devices. This doesn't happen to the tasks of a study, because they count from the day on which the user has joined, unless the user has had a break since. They then only count from the end of the break.

These rules were tested with random participants whose data was stored in the old scheduler in the same way.

### Converting a completion

- **Task:** the app says which new task each old task became, because only the app knows this. `GroveFHIRStudy` does it for the tasks of a study.
- **Date and time:** the old scheduler stored the start of an event as a point in time. It is converted to a local date and time in the time zone of the old version's recurrence rule, which contains the one it was created in. A one-time task has no such rule, so the device's current time zone is used. The same applies to all other old dates.
- **Whole-day events:** the old scheduler moves the start of the task back to the last midnight where the user is, lets the rule count from there, and then moves every event back to midnight too. While the user is in another time zone than the one of the rule, an event therefore starts at another point in time than at home. Where the user was isn't stored. The date is found in two steps:
  1. This depends on whether the rule contains the days of the week, of the month or of the year:
     - If not, such as for "every day" or "every 2 weeks", it is the date that the user saw. This also applies if the task is due once, or if the time zone of the rule changes with the device. Midnight is enough to find this date: 13 hours later, it is the same date in Greenwich for everyone who is at most 10 hours behind it or 13 hours ahead of it. For the time zones beyond that, the time zone of the rule and the current one are tried first.
     - If so, such as for "Monday and Tuesday", it is the date that the rule gives in its own time zone. If the user is still in the time zone in which they completed the event, it can be calculated again. Otherwise, the clocks are assumed to change there when they change at home.
  2. If the old schedule isn't due on this date, it is the next date on which it is due, up to two days later. If there is none, but it is due on the day before, it is that day. Otherwise, the date from step 1 stays.

  The start date, the first day, and the dates on which the old schedule is due are calculated from the stored start in the time zone of the rule, and not from the events that the old scheduler shows.

  **Accepted:** if the rule contains the days, but not both the hour and the minute, a completion from another time zone can count for another due date that is up to three days away. For example, a completion of "Monday and Tuesday" can count for the wrong one of the two. This is only possible after a clock change in only one of the two time zones, and only if the user has left the other one since.

  **Accepted:** the old scheduler itself can show a task on other days while the user is in another time zone. These completions count for the date from the two steps, even if the user would expect another one:
  - It shows a task up to two days too early if the user is further west than at home, also on the day before the task starts.
  - It counts "every 2 weeks" from the week before if the start has moved into it.
  - It can show "every 2 days" on two days in a row after a clock change. Both can count for the same date.
  - If the calendar of the rule is from another time zone than the one in which the task was created, the user can have seen it one or two days earlier or later than the rule says from the beginning. With two days, which takes time zones that are more than 24 hours apart, its completions can stay without an occurrence.
- **Occurrence:** each occurrence takes at most one completion from each device ([D31](decisions.md#d31-an-old-completion-counts-for-the-same-day)). They are assigned in two steps:
  1. Every completion whose date and time are the same as those of an occurrence gets this occurrence.
  2. The others, in the order of their old start, get the occurrence that is still free and whose date and time are nearest, or the earlier one if two are equally near. Only occurrences on the same date can be chosen. For a task that is due once, it can also be its occurrence on another date, if that date is over or at most one day away. This only applies to an occurrence whose version is due once, not if the task repeats by now. One day is allowed because the old time zone is unknown. If it is still to come, the user should do the task again ([D18](decisions.md#d18-when-a-study-moves-a-task-it-moves-for-everyone)).

  A whole-day occurrence counts as starting at 0:00. A completion that has already been imported keeps its occurrence. If a later one has the same date and time as this occurrence, the occurrence has two completions, which is allowed (R5). An undone completion takes no occurrence.
- **No matching occurrence:** the completion keeps its converted date, and its time unless it was a whole-day event.
- **`focus`:** the version that applies on the date of the occurrence. If there is none, it is the [latest version](behavior.md#what-happens-to-each-task) of the task, or the last written one if there is no latest version.
- **`executionPeriod.end`:** the old completion date, with the UTC offset of the same time zone at that moment.
- **`authoredOn` and `lastModified`:** the time of the import.
- **`grove-scheduler-migrated-from`:** the id and the `effectiveFrom` of the old version, and the original start. A date that FHIR can't express is left out.

These rules were tested with random histories in the old scheduler's own database. An import of real data from an app hasn't been tried yet.

### Deleting the old data

The migration moves the data once and then deletes it ([D39](decisions.md#d39-the-old-scheduler-deletes-what-has-moved)). A moved task is deleted with all of its versions and completions as soon as nothing can get lost any more:

1. **The app was started again since the task has moved.** Until then, a screen of the old scheduler can still show the task. An app can still ask the old scheduler for moved tasks themselves, but must not keep them.
2. **The server has confirmed everything** that this device has stored in the new scheduler. While something is still waiting, nothing is deleted. A backend on the device needs no confirmation.
3. **All completions are in the new scheduler,** also those that are [restored](#tasks-that-follow-others). If the server has refused one, nothing is deleted, and the next start tries again. If one can't be imported at all, for example because the user did it before they [started over](studies.md#moving-from-studymanager), only its task stays, but isn't shown.

**What the device records.** For each moved task, it stores its new id, the task set, and the number of the enrollment. It also stores which completions are [restored](#tasks-that-follow-others), and when the user did them. This is only decided once, when the task moves. Later, the study can have changed what the task follows, and the completions that explain the old versions can be gone, because the old scheduler deletes the completions before the versions. What the user still does on an old screen is added to it, because `StudyManager` can delete that completion before it is imported.
The device also remembers when the user did each deleted task for the last time, or can have done it. If a task that follows one of them only moves in a later release, nothing is restored for it that happened until then.

Everything else stays in the old scheduler: tasks that haven't moved, because an app can still use them there, and completions that weren't imported. A moved task also stays if the task set doesn't have it any more before it could be deleted, for example because a study has removed it. What the user did there last is still imported. The app can ask for these completions, and deletes the rest when it doesn't need the old scheduler any more. The migration has a function for both.

If a study task is registered in the old scheduler again after that, for example by `StudyManager`, it stays hidden and is deleted again the next time.

**One user per device.** The old store doesn't record whose data it contains, and the migration doesn't either. Everything belongs to the user who is signed in when the app starts the migration.
If different people can sign in on a device, the app has to delete the old data when someone signs out. This also removes from the device's record what the user has done. Otherwise, everything that hasn't been deleted yet goes to the next user, also what has moved already.

If the record of moved tasks can't be read because the device is locked, nothing moves until it can. If it is damaged, the tasks move once more, which changes nothing. No completion is restored any more then, because nobody knows what was already deleted.

These rules are tested with random histories, in which the app is closed at different moments and the server can't always be reached.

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
| Queries with SwiftData predicates, and tags | not planned, [D53](decisions.md#d53-apps-filter-occurrences-with-their-own-code) |
| Values attached to an outcome, also after completing it | possible later, [D51](decisions.md#d51-a-completion-refers-to-its-result) |
| Creating or changing a single task at any time | open question [Q8](decisions.md#open-questions) |
| Grouping reminders together or under a custom name | not planned, [D28](decisions.md#d28-reminders-are-grouped-by-task) |
| Repeating notifications, which never run out | possible later, see [How many reminders](behavior.md#how-many-reminders) |
| Completing something although the policy doesn't allow it | not planned |

Reminder identifiers must not start with `<bundle id>.scheduler.notification`, because the old scheduler removes all pending notifications with that prefix.

## Before My Heart Counts can switch

My Heart Counts is an app for a heart study, and the reason for this redesign. It uses `GroveScheduler` through `GroveStudy`, which turns a study's definition into tasks.

A branch of the app has tried all of this with the Firebase emulator, in December 2026. The rules below are what it needed.
Two histories of 45 days, made by the released app with a changed clock, moved without a difference, except that each got back one ECG whose completion the old scheduler had deleted.
Tasks stayed done after the app was installed again, and two devices showed the same.
It hasn't been tried with the data of real participants, with a real Firebase project, or with a background refresh on an iPhone.

**ECGs and walk tests.** Every completed ECG leads to another ECG 5 days later, and every completed 6-minute walk test to another one 14 days later. The new scheduler does this, but the app has to change two things:

- **One ECG must not count twice.** If the user records an ECG without opening its task, the app completes the task as soon as the ECG arrives. Then it completes the first open ECG of the next two weeks, unless the version of that task is newer than the ECG. In the new scheduler, a version applies for a long time, so the next ECG would be marked as done right away. The app has to choose the open occurrence before the user starts, and complete only that one afterwards if it is still open.
- **An additional ECG** or walk test that the user starts in the app completes the open task that is already due, or otherwise the next one of the next two weeks. The app does this today, and its tests expect it. The next one is then counted from that day. An ECG that the user records outside of the app only completes tasks that are due today or earlier.

**Users without old data.** Someone who has deleted the app before, or has a new phone, has no old data, and the server doesn't have their tasks yet. Their tasks count from the enrollment, so everything since then shows up as missed, although they may have done it. The next ECG comes when they do the first one, which is open since then.
If they have had a break, the tasks only count from its end. The first ECG was due before that, so it isn't stored, and without it there is never another one.
If the server has no tasks of the current enrollment and the device has no old data, the app should therefore [start over](studies.md#leaving-and-joining-again). After a break, it has to. This applies to all devices of the user, so old data on another phone isn't imported any more.

**When a user takes part.** The app has to store [the periods](studies.md#when-a-user-takes-part) in which a user takes part, once per user and as plain dates.
Today, the server stores the point in time at which the account was created, and records when the user leaves and joins again.
For existing users, the first `start` is the local date of `StudyEnrollment.enrollmentDate` on the device that stores the list, because `StudyManager` has counted from this day. With another day, the rhythm of all repeating tasks would change.
Two devices can store the list at the same time, so only the first one may count.

Versions of the app that don't know the list still let the user leave the study and join it again, and the app can be closed between the two steps. The server records both in its own history.
So the app compares the list with this history whenever it starts, and adds what is missing. Next to the list, it stores the date of the last entry that is already a part of it. The days alone aren't enough, because a user can leave and join again on the same day.

**Joining again.** Today, all one-time tasks start again when a user joins again or installs the app again, and the repeating ones keep their rhythm. The new scheduler offers either to [start over or to continue](studies.md#leaving-and-joining-again). Starting over is closer to what happens today.

**Tasks of an earlier version of the study.** Today, `StudyManager` deletes them. In the new scheduler, open ones stay visible, so the app has to [hide them](studies.md#names-and-numbers).

**Everything that reads completions.** Achievements, for example, count completed tasks and read articles in the old scheduler. They have to include the completions of the new one.
They recognize a completion by its time. The new scheduler stores milliseconds, which can be rounded differently from the more precise time in the old one. The time of a restored completion can also be a moment later. So the app has to accept small differences, and to wait until it knows what was already counted.

**An empty list.** After the update, the tasks only move when the server has answered for the first time. Until then, the new scheduler has none, which doesn't mean that everything is done. The app has to say so, and must not offer anything that would complete a task.

**Reminders.** Those of the old scheduler are time-sensitive, so they get through a Focus. The app has to set this for the [new ones](behavior.md#reminders) too.
When the app starts and someone is signed in, it must not call `disconnect()` before it connects, because this removes all reminders, also those that the user hasn't seen yet.
If a tester goes back to the released app, they have to sign out first. Nothing else removes the new reminders.

**The local data of Firestore.** After a sign-out, the app deletes it the next time it starts. If someone has signed in again before that, this also deletes what they did without a connection. The questionnaires of the released app have the same problem.

**Skipped tasks.** The app completes an ECG with a note if the participant can't record one, and doesn't count it as done. It has to [skip](behavior.md#skipping-an-occurrence) the ECG instead, and tell the migration which old outcomes have this note. When the next ECG arrives, it must only complete occurrences that are open, and not all that aren't done.

**A task without a time.** One task is due 2 days after the activation without a time of day. In `GroveScheduler`, it gets the time of the activation. In the new scheduler, it takes the whole day.
