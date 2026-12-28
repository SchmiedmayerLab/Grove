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

The details in this document that aren't marked with a decision are **assumption A28**.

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

All dates are local dates without a time zone. A point in time would be a different day in another time zone, and the tasks would move back and forth between two devices.
If joining takes several days, `start` is the day on which the user has finished, and not the one on which their account was created. Otherwise, tasks of the days before are missed.

**The app stores this list once per user** ([D35](decisions.md#d35-the-app-stores-when-a-user-takes-part-in-a-study)), for example with the other data of their account. It has to make sure of two things, because two devices can change it at the same time:

1. A period is never overwritten once it exists, and its end is only set once. The first one counts. A server can do this with a transaction.
2. The app only registers tasks with a list that the server has confirmed.

**An end in the future** is possible, for example if everyone takes part for 90 days. The period has only ended when this day has come.
Until then, the tasks are registered. Repeating ones end on the day before, and those that are due once on this day or later are left out.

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
2. For every period whose end is today or earlier, the first one first, it [ends the run](behavior.md#ending-and-resuming-a-task-set).
3. If the last period hasn't ended, it registers the tasks with the number of periods as the run.

Every device does step 2 for all periods, not only the one on which the user has left. Another device can have added a task before it knew that the period was over.
Because the enrollments share a task set, step 3 also ends what is left of an earlier enrollment if step 2 was never done.

If a file of the study is missing or can't be read, the device registers nothing. It would otherwise end the task on all devices, although they can read the file.

**The first days.** During the first 7 days of an enrollment, tasks that aren't stored yet get its first day as their [first day](behavior.md#writing-a-first-version) (**assumption A27**).
A user can join at 23:50, and the tasks are only registered after midnight. They would then never see what is due on the day on which they joined, and a survey that is due every 6 months would come 6 months later.
This is an exception from [D24](decisions.md#d24-a-new-task-has-no-occurrences-in-the-past), which is about days on which the user couldn't know about the task.

## Names and numbers

All UUIDs are written in lowercase. Swift writes them in uppercase and Kotlin in lowercase, and they are compared character by character.

| | Value |
|---|---|
| Task set | `https://grovealliance.org/fhir/study/task-sets/<study id>` |
| Task identifier | The `system` is the app's own one. The `value` is `study.<enrollment>.<study id>.<component id>.<schedule id>`. |
| `instantiatesCanonical` | `urn:uuid:<component id>` |
| Revision | rules version × 1,000,000 + the revision of the study |

- **The component** is part of the identifier. If a study changes which component a schedule refers to, completions of the old one don't count for the new one. An app also needs it to find out what the user has to do.
- **The rules version** is **1**. It is the version of the rules in this document and increases whenever they change, on all platforms.
  It counts before the revision of the study. Otherwise, a device with an old release of the app, but a new version of the study, would end all tasks that only the newer rules know.
  In return, an old release doesn't change tasks any more once a newer one has written them.
- **The revision of a study** can be at most 999,999, so that the result fits into FHIR's `unsignedInt`.

A component can be missing when an app looks for it, because the study doesn't have it any more, or because another device already has a newer version of the study.
The app then hides open occurrences, because the user can't do them, and shows completed ones without an action.
The same applies to open occurrences of an earlier enrollment.

## Which schedules become tasks

Every schedule of a component that the user has to do becomes a task. The collection of health data doesn't.

These schedules are left out, on all platforms in the same way:

| Left out | Why |
|---|---|
| A schedule that starts when another component was completed | [Relative schedules](occurrences.md#relative-schedules-planned) aren't supported yet. |
| All other schedules of that other component | As long as an app uses the old scheduler for these tasks, only it can start the follow-up, and it only notices its own completions. |
| A schedule that starts when the user leaves, or when the study ends | It never had an effect. |
| A schedule whose component doesn't exist or has no title | There is nothing to show. |
| A schedule with a value that the scheduler doesn't support, such as the time 24:00, or an id that another schedule before it has | One mistake must not affect the other tasks. |

A platform must not leave out others, for example because the user can't do a task on this device. It would end them for the other platforms.
It registers them, and hides them in its user interface.

The follow-ups will be supported by a later version of the rules. Until then, My Heart Counts can use the new scheduler for 14 of its 18 schedules.

## Schedules

The first day of the enrollment is the `start` of the first period that has its number.

| Study | Task |
|---|---|
| Every few days at a time | The same, with a start date |
| Every few weeks on a weekday | The same. Without a weekday, it is the one of the start date. |
| Every few months on a day | The same. Without a day, it is the one of the start date. |
| Once, on a date | Once, on this date. If the study has an hour, at this time, otherwise the whole day. |
| Once, a number of days after the enrollment or the activation | Once, counted from the first day of the enrollment. If the study has a time, at this time, otherwise the whole day. |

- **The start date** of a repeating task is the first day of the enrollment plus the offset. It is a certain date and not an initial one, so if the study changes the offset, the task moves for everyone ([D18](decisions.md#d18-when-a-study-moves-a-task-it-moves-for-everyone)).
- **An offset** can have years, months, weeks and days, also negative ones. Years and months are added as one number of months. If that month is shorter, the result is its last day. Then, weeks and days are added as one number of days. For example, 1 year and 1 month after 29 February 2028 is 29 March 2029.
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

- **Languages:** a text gets all languages that its own component has. If one is missing, nothing takes its place.
- **Base language:** the title and the instructions need the same one. For a questionnaire, it is the `language` of the merged resource in the bundle. For the others, it is US English if there is a title in it, otherwise the first language in alphabetical order that has a title.
- **Missing texts:** an empty text counts as missing. Instructions that don't exist in the base language are left out, together with their translations. A translation that is the same as the text in the base language is left out too.
- **Spaces:** spaces, tabs and line breaks at both ends of a text are removed.
- **The header of an article** isn't YAML, although it looks like it. Every line has the form `key: value`. The value is the rest of the line, and quotes and backslashes are normal characters.
- **The titles of walking and running tests** come from a string catalog, so they can be different on another platform ([D34](decisions.md#d34-texts-from-a-string-catalog-change-without-a-new-revision)).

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
- **One-time tasks** that counted from the activation have another date now. If they were done, they stay done. If they weren't, they stay open ([D31](decisions.md#d31-an-old-completion-counts-for-the-same-day)).
- **After starting over**, only what the user has done since the first day of the current enrollment is imported. The rest stays in the old scheduler, unless it has moved before.
- `StudyManager` can keep registering the study. The old scheduler [doesn't show the moved tasks](migration.md#stopping-the-old-scheduler), and still creates the follow-ups.

[Before My Heart Counts can switch](migration.md#before-my-heart-counts-can-switch) lists what this app has to do.
