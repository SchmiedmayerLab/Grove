<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Studies

A study is defined once, in a study bundle, and its participants use it on iOS and Android.
Every platform has to turn the same study into exactly the same tasks. Otherwise, a user with two devices sees every task twice, or each device ends the tasks of the other one.
This document contains the rules for this. On iOS, the module `GroveFHIRStudy` implements them.
For the terms used here, see the [overview](README.md#terms).

The details in this document that aren't marked with another decision are part of [D50](decisions.md#d50-a-study-becomes-the-same-tasks-on-every-platform).

## When a user takes part

The tasks of a study depend on when the user takes part in it. This is a list of periods, the first one first:

```json
{
  "periods": [
    { "enrollment": 1, "start": "2027-01-05", "end": "2027-02-01" },
    { "enrollment": 1, "start": "2027-03-01", "end": "2027-04-01" },
    { "enrollment": 2, "start": "2027-05-01" }
  ]
}
```

| Field | Meaning |
|---|---|
| `enrollment` | The number of the enrollment, counted from 1 without gaps. Each enrollment has tasks of its own. |
| `start` | The day on which the user joined or joined again. |
| `end` | The day on which the user left. The study's tasks don't apply on this day any more. Without it, the user is still taking part. |

Every period except the last one has an `end`. No `end` is before its `start`, and no `start` is before the `end` of the period before.
A device can break these rules without a mistake, because it can still be the day before in its time zone, or its clock is wrong. If its own date is too early, it takes the later date instead. A device refuses a list that breaks them.

All dates are local dates without a time zone. A point in time would be a different day in another time zone, and the tasks would move back and forth between two devices.
If joining takes several days, `start` is the day on which the user has finished, and not the one on which their account was created. Otherwise, tasks of the days before are missed.

**The app stores this list once per user** ([D35](decisions.md#d35-the-app-stores-when-a-user-takes-part-in-a-study)), for example with the other data of their account. It has to make sure of two things, because two devices can change it at the same time:

1. A period is never overwritten once it exists. The end of the last period can only move to an earlier day, so the earliest one counts. Once another period follows, it never changes. A server can do this with a transaction.
2. The app only registers tasks with a list that the server has confirmed.

**An end in the future** is possible, for example if everyone takes part for 90 days. The period has only ended when this day has come.
Until then, the tasks are registered. Repeating ones and those that follow others end on the day before, and those that are due once on this day or later are left out.
It should be there when the period is added. If it is set or moved after the tasks were registered, these tasks only get it with the next revision of the study, or when the day has come. The scheduler doesn't report this as a forgotten revision, because it isn't a mistake of the app.

### Leaving and joining again

The app decides what happens when a user joins again, and also when they install the app again or use another device ([D19](decisions.md#d19-the-app-decides-what-happens-when-a-participant-joins-a-study-again)):

| What the app wants | What it does with the list |
|---|---|
| The user leaves | It sets the `end` of the last period. |
| The user joins again and starts over | It adds a period with the next `enrollment`. |
| The user joins again and continues | It adds a period with the same `enrollment`. |
| After a new installation, everything continues | Nothing. |
| After a new installation, the user starts over | It ends the last period, and adds one with the next `enrollment`. This applies to all of the user's devices. |

### Registering

All enrollments of a user share one task set, and the **run** is the position of the period in the list, counted from 1.
An app does this whenever it starts, right after the user has joined, and whenever the study or the list has changed:

1. It tries to load the current version of the study.
2. For every period that has ended, the first one first, it [ends the run](behavior.md#ending-and-resuming-a-task-set). A period has ended if its end is today or earlier, or if another one follows. In the second case, the end can still be tomorrow on this device.
3. If the last period hasn't ended, it registers the tasks with the number of periods as the run.

The tasks don't apply before the `start` of the last period, also if it is still the day before on this device.

Every device does step 2 for all periods, not only the one on which the user has left. Another device can have added a task before it knew that the period was over.
Because the enrollments share a task set, step 3 also ends what is left of an earlier enrollment if step 2 was never done.

If a file of the study is missing or can't be read, the device registers nothing. It would otherwise end the task on all devices, although they can read the file.
The same applies if a platform can't tell what a task looks like. Grove does this on Linux if a study has a walking or running test, because their titles are only available on Apple platforms.

Reading the study takes time. If the user signs out while a device does this, or the app has registered or ended the same study in the meantime, the device stops.

**The tasks count from the day on which the user has joined**, and not from the one on which a device registers them ([D38](decisions.md#d38-the-tasks-of-a-study-count-from-the-day-on-which-the-user-has-joined)). This is the `start` of the last period.
A user can join at 23:59, and the tasks are only registered after midnight. They still see what was due on the day on which they joined, also if it was due before they joined on that day.
If the study gets another task later, this one applies from the day on which it is added, because the user couldn't know about it before. [Writing a first version](behavior.md#writing-a-first-version) has the exact rule.

## Names and numbers

All UUIDs are written in lowercase. Swift writes them in uppercase and Kotlin in lowercase, and they are compared character by character.

| | Value |
|---|---|
| Task set | `https://grovealliance.org/fhir/study/task-sets/<study id>` |
| Task identifier | The `system` is the app's own one. The `value` is `study.<enrollment>.<schedule id>`, for example `study.1.0b8d9a4e-6c0f-4f4f-9d3a-0a4d6b2f7c11`. |
| `instantiatesCanonical` | `urn:uuid:<component id>` |
| [Values](data-format.md#values-of-the-app) | `study.id` (`string`): the id of the study. `study.enrollment` (`integer`): the number of the enrollment. `study.schedule` (`string`): the id of the schedule. |
| Revision | rules version × 1,000,000 + the revision of the study |

- **The identifier** makes sure that all devices mean the same task ([D41](decisions.md#d41-the-id-of-a-study-task-only-contains-its-schedule)). Nobody has to read it, because the values say where the task comes from. The ids of schedules have to be unique among all studies of an app. If two studies have a schedule with the same id, the scheduler reports that the task belongs to another task set.
- **The component** is in `instantiatesCanonical` of every version. An app uses it to find out what the user has to do: it takes the component from the version of the occurrence, and looks it up in the study.
  A schedule should keep its component. If it gets another one, it stays the same task, and its old completions count for it too. They still show what the user has done, because they point to the old version. A new component should get a new schedule with a new id.
- **The rules version** is **1**. It is the version of the rules in this document. As soon as the first app uses them, it increases whenever they change, on all platforms.
  It counts before the revision of the study. Otherwise, a device with an old release of the app, but a new version of the study, would end all tasks that only the newer rules know.
  In return, an old release doesn't change tasks any more once a newer one has written them.
- **The revision of a study** can be at most 999,999. A higher one would look like a newer version of the rules.

A component can be missing when an app looks for it, because the study doesn't have it any more, or because another device already has a newer version of the study.
The app then hides open occurrences, because the user can't do them, and shows completed ones without an action.
The same applies to open occurrences of an earlier enrollment. Tasks that don't come from the study, such as the app's own ones, aren't affected.

## Which schedules become tasks

Every schedule of a component that the user has to do becomes a task. The collection of health data doesn't.

These schedules are left out, on all platforms in the same way:

| Left out | Why |
|---|---|
| A schedule that starts when a component was completed, if the component has no other schedule | It can never start. |
| A schedule that starts when the user leaves, or when the study ends | It never had an effect. |
| A schedule whose component doesn't exist or has no title | There is nothing to show. |
| A schedule with a value that the scheduler doesn't support, such as the time 24:00, or an id that another schedule before it has | One mistake must not affect the other tasks. |

All of these are mistakes in the study. An app finds them in `FHIRScheduler.issues` as `taskLeftOut`. A schedule for the collection of health data isn't reported, and neither is one that is only due after the user has left.

A platform must not leave out others, for example because the user can't do a task on this device. It would end them for the other platforms.
It registers them, and hides them in its user interface.

All 18 schedules of My Heart Counts become tasks.

## Schedules

The first day of the enrollment is the `start` of the first period that has its number.

| Study | Task |
|---|---|
| Every few days at a time | The same, with a start date |
| Every few weeks on a weekday | The same. Without a weekday, the task has none either, so the one of the start date applies. |
| Every few months on a day | The same. Without a day, the task has none either, so the one of the start date applies. |
| Once, on a date | Once, on this date. If the study has an hour, at this time, otherwise the whole day. |
| Once, a number of days after the enrollment or the activation | Once, counted from the first day of the enrollment. If the study has a time, at this time, otherwise the whole day. |
| Once, a number of days after a component was completed | Once after [each trigger](occurrences.md#relative-schedules). The triggers are the tasks of all schedules of this component. If the study has a time, at this time, otherwise the whole day. |

- **The start date** of a repeating task is the first day of the enrollment plus the offset. It is a certain date and not an initial one, so if the study changes the offset, the task moves for everyone ([D18](decisions.md#d18-when-a-study-moves-a-task-it-moves-for-everyone)).
- **An offset** can have years, months, weeks and days, also negative ones. Years and months are added as one number of months. If that month is shorter, the result is its last day. Then, weeks and days are added as one number of days. For example, 1 year and 1 month after 29 February 2028 is 29 March 2029. If the result is outside of the years 1 to 9999, the schedule is left out.
- **A schedule that follows its own component** is one of its own triggers, so the user does it again and again. An example is the ECG that comes 5 days after the last one. With 0 days, it only follows the other schedules of the component, because it would otherwise be due again right away. A negative number of days isn't possible.
- **Triggers** are all schedules of the component, also those that are left out. Otherwise, a task would change just because the user leaves. A schedule that follows others and the ones that it follows have to keep their ids, because a new id is a new task, which doesn't continue the old one.
- **A date** needs a year, a month and a day. A time zone is ignored, because tasks are always due in local time.
- **The activation** was the day on which the study was set up on a device. It now means the same as the enrollment, because the app decides whether a new installation starts a new one.
- **The duration** is never set, so an occurrence lasts until the end of its day.

**Accepted:** if a study moves a one-time task to an earlier day, participants for whom this day is already over don't get the task any more. A new schedule instead of a changed offset doesn't help.

## Texts

| Component | Title | Instructions |
|---|---|---|
| Questionnaire | `title` | `purpose` |
| Article | `title` in the header of the file | `lede` in the header of the file |
| Custom active task | its title | its subtitle |
| Walking or running test | such as "Six-Minute Walk Test", from the string catalog of `GroveStudyDefinition` | none |

- **Languages:** a text gets all languages that its own component has. If one is missing, nothing takes its place. The files of a questionnaire are merged when the bundle is created, and translations that are the same as the text are lost there.
- **Names of languages** are used as they are in the bundle: the part of the file name after the `+`, the key in the study definition, or the `language` in the questionnaire. They have the form `en-US`. The script is only part of it if it isn't the usual one for the language in this region, such as in `zh-Hans-HK`.
- **Base language:** the title and the instructions need the same one. For a questionnaire, it is the `language` of the merged resource in the bundle. For an article or a custom active task, it is US English if there is a title in it, otherwise the first language in alphabetical order that has a title.
- **Missing texts:** an empty text counts as missing. Instructions that don't exist in the base language are left out, together with their translations.
- **Spaces:** spaces, tabs and line breaks at both ends of a text are removed.
- **The header of an article** isn't YAML, although it looks like it. Every line has the form `key: value`. The value is the rest of the line, and quotes and backslashes are normal characters.
- **The titles of walking and running tests** follow the rules for [texts from a string catalog](behavior.md#texts-from-a-string-catalog), so they can be different on another platform ([D34](decisions.md#d34-texts-from-a-string-catalog-change-without-a-new-revision)).

## Other fields

| Study | Task |
|---|---|
| Questionnaire | category `questionnaire` |
| Article | category `article` |
| Walking test, running test | category `walking-test` or `running-test` |
| Custom active task | the task's identifier as the code, in the code system `https://grovealliance.org/fhir/study/CodeSystem/active-task` |
| Completion policy | the same one. `duringEvent` is called `during`. |
| Notifications without a time | a reminder when the occurrence starts |
| Notifications with a time | a reminder at this time |
| Notification thread | nothing, because reminders are [grouped by task](decisions.md#d28-reminders-are-grouped-by-task) |

## Moving from `StudyManager`

`StudyManager` registers the tasks of a study in the old scheduler. An app that has used it registers the study with the [migration](migration.md) instead:

- The old id of a task is `studyComponentTask.<study id>.<component id>.<schedule id>`, with the UUIDs in uppercase. It becomes the new identifier of the current enrollment.
- **One-time tasks** that counted from the activation have another date now. If they were done, they stay done, unless the user did them ahead of time and the new date is still to come. If they weren't, they stay open ([D31](decisions.md#d31-an-old-completion-counts-for-the-same-day)), also if the user has had a break since.
- **After a break**, repeating tasks aren't missed on days before the user joined again.
- **A task that is new in the study** applies from the day of the migration. A task is new if the old scheduler has, or had, other tasks of the current enrollment, but not this one. The others count too if the study doesn't have them any more. A task is also new if the old scheduler only has it since the day on which the others moved, without a completion. If they haven't moved yet, that is today, and one of them has to be older. Without any old data on the device, nobody knows this, so all tasks count from the day on which the user joined.
- **After starting over**, only what the user has done since the first day of the current enrollment is imported. Old versions of tasks from before that day don't count for the first day of the new ones either. The rest stays in the old scheduler until the app [deletes it](migration.md#deleting-the-old-data), unless it has moved before. One-time tasks on a date before that day don't come back, and the old scheduler doesn't show them any more either.
- **If the user has left**, no import begins any more. If they completed something in the old scheduler right before that, although its task had moved already, it can still be imported. Everything that isn't imported stays in the old scheduler, and `SchedulerMigration.unimportedOutcomes()` returns it.
- **Tasks that follow others** move together with [everything that the user has done](migration.md#tasks-that-follow-others). From then on, only the new scheduler creates the next one.
- `StudyManager` can keep registering the study. The old scheduler [doesn't show the moved tasks](migration.md#stopping-the-old-scheduler).
- **When the user leaves or signs out**, the app also has to call `StudyManager.unenroll(from:)`. `StudyManager` would otherwise keep collecting health data for the study. It doesn't know an end in the future either, so the app does the same when that day has come. This deletes what the user did in the old scheduler, so the app first checks whether everything [was imported](migration.md#deleting-the-old-data).

[Before My Heart Counts can switch](migration.md#before-my-heart-counts-can-switch) lists what this app has to do.
