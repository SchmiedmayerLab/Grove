<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Schedules and occurrences

This document defines which schedules the scheduler supports and how it calculates occurrences from them.
Every platform has to get exactly the same result from the same resources.
For the terms used here, see the [overview](README.md#terms).

## Supported schedules

A schedule is a FHIR `Timing` with a `repeat` element.
The scheduler supports exactly the combinations below. A schedule with any other field or combination is unsupported (R10).

| Schedule | Required | Optional |
|---|---|---|
| Once | `count: 1` | one `timeOfDay` |
| Every N days | `frequency`, `period: N`, `periodUnit: d` | `timeOfDay` |
| Every N weeks | `frequency`, `period: N`, `periodUnit: wk` | `timeOfDay`, `dayOfWeek` with one or more days |
| Every N months | `frequency`, `period: N`, `periodUnit: mo` | `timeOfDay`, the day of the month |
| Every N years | `frequency`, `period: N`, `periodUnit: a` | `timeOfDay` |

Every schedule also has an active period in `boundsPeriod`, and usually a start date or triggers.

- **`timeOfDay`** contains the local times on each due day. Without it, an occurrence takes the whole day.
- **The day of the month** is the standard extension `http://hl7.org/fhir/StructureDefinition/timing-dayOfMonth` on `repeat`, with a `valuePositiveInt` from 1 to 31. It may appear once.
- **`duration`** with `durationUnit` (`s`, `min` or `h`) says how long an occurrence lasts. Both can be added to any schedule with a `timeOfDay`, and the duration has to be at least one millisecond and less than 2,147,483,647 seconds. Without them, an occurrence lasts until the end of its day.
- **`period`** has to be a positive whole number, up to 2,147,483,647.
- **`frequency`** says how many occurrences one period contains: the number of days in `dayOfWeek`, or 1 without them, multiplied by the number of times in `timeOfDay`, or 1 without them. A different value makes the schedule unsupported, because it's unclear which of the two is right.
- **`dayOfWeek` and `timeOfDay`** must not contain duplicates.
- **The start date** appears at most once, with a complete `valueDate` and nothing else. A task that is due once can name [triggers](#relative-schedules) instead.

A one-time task whose start date is outside of its active period has no occurrence. This isn't an error.

> [!NOTE]
> The comments in FHIR R4 say that `frequency` and `period` cannot be used together with `dayOfWeek` or `timeOfDay`.
> R4's own table of example timings combines them anyway ("Every day at 10am"), no R4 validation rule forbids it, and FHIR R5 removed the sentence.
> This design therefore combines them.

### Examples

| Schedule | `repeat` | First occurrences |
|---|---|---|
| Every other week at 14:00, starting on the day of a study enrollment, which is Thursday, 7 January 2027 | `frequency: 1`, `period: 2`, `periodUnit: wk`, `timeOfDay: 14:00:00`, start date 2027-01-07 | 7 January, 21 January, 4 February |
| Every third week on Wednesday at 9:00, starting in the week of the enrollment, which is Monday, 4 January 2027 | `frequency: 1`, `period: 3`, `periodUnit: wk`, `dayOfWeek: wed`, `timeOfDay: 09:00:00`, start date 2027-01-04 | 6 January, 27 January, 17 February |
| The same, but the enrollment is on Thursday, 7 January 2027 | the same with start date 2027-01-07 | 27 January, 17 February, 10 March |
| Every 3 months at 9:00, starting on 30 November 2026 | `frequency: 1`, `period: 3`, `periodUnit: mo`, `timeOfDay: 09:00:00`, start date 2026-11-30 | 30 November, 28 February, 30 May |
| Every month on the 15th at 8:00, starting on 20 January 2027 | `frequency: 1`, `period: 1`, `periodUnit: mo`, day of the month 15, `timeOfDay: 08:00:00`, start date 2027-01-20 | 15 February, 15 March, 15 April |
| Every 3 days at 8:00 and 20:00, starting on 1 March 2027 | `frequency: 2`, `period: 3`, `periodUnit: d`, `timeOfDay: 08:00:00, 20:00:00`, start date 2027-03-01 | 1 March at 8:00 and 20:00, 4 March at 8:00 and 20:00 |
| Every year on 29 February, starting in 2028 | `frequency: 1`, `period: 1`, `periodUnit: a`, start date 2028-02-29 | 29 February 2028, 28 February 2029 |

In the third example, the Wednesday of the enrollment week is already over, so the first occurrence is three weeks after that Wednesday.

A study passes in the date of the enrollment, plus an offset if it has one, as the [start date](behavior.md#the-start-date).
The scheduler itself doesn't know what an enrollment is. [Studies](studies.md#schedules) explains which date it is.

### Planned schedules

The first iteration reports all of these as unsupported ([D12](decisions.md#d12-relative-schedules-belong-to-the-tasks-definition) and [D15](decisions.md#d15-the-common-schedules-of-todays-scheduler-are-enough-at-first)).

| Schedule | How it would be stored |
|---|---|
| **Repeating, relative to a trigger**, or relative to something the app recorded | See [Relative schedules](#still-open). |
| **On the third Wednesday of every month** | `periodUnit: mo` together with `dayOfWeek: wed`, and a new extension on `repeat` for "the third". FHIR has no standard extension for it. |
| **Every year on a date that differs from the start date** | FHIR has no standard way for it. Until then, the start date has to be on that day. |
| **Every N hours**, where a day can't be divided by N | `periodUnit: h`, with a rule for the time of the first occurrence. Every 6 or 12 hours already works with several times in `timeOfDay`. |
| **Several times a day at any time**, morning or evening, before meals | FHIR's `frequency` without `timeOfDay`, and `when`. This needs an answer to the question what identifies an occurrence without an exact time. |

### Schedules that end

A schedule that ends on a date has that date in `boundsPeriod.end`.
"Ends after 10 times" is converted into the date of the tenth occurrence, counted from the start date. Missed ones count too. If a day has several occurrences, the number must be a multiple of them.
FHIR's `count` is only used for one-time tasks, because FHIR counts within the active period, so every new version would have to store how many are left ([D22](decisions.md#d22-ends-after-n-times-is-stored-as-an-end-date)).

## Calculating occurrences

All of this works on calendar dates in the Gregorian calendar and on local times.
It involves no time zones, no daylight saving time and no language settings (R6, R9).

Every platform implements these rules itself, instead of using its calendar library ([D46](decisions.md#d46-every-platform-calculates-dates-itself)). Calendar libraries can differ from them. Foundation, for example, skips a month that has no 31st.

### One version

Let `S` be the start date, or the start of the active period if there is none.
`N` is the period.
`day(x)` counts days from any fixed date, `month(x)` is year × 12 + month, and `monday(x)` is the Monday on or before `x`.

The version has an occurrence on date `D` if `D` is in the active period, `D` is not before `S`, and this is true:

| Schedule | Condition |
|---|---|
| Once | `D = S`. A version with triggers has no `S`, and creates its occurrences only as described in [Relative schedules](#relative-schedules). |
| Days | `day(D) − day(S)` is divisible by `N` |
| Weeks | `(day(D) − day(monday(S))) div 7` is divisible by `N`, and the weekday of `D` is in `dayOfWeek`. Without `dayOfWeek`, it is the weekday of `S`. |
| Months | `month(D) − month(S)` is divisible by `N`, and the day of `D` is the wanted day. That is the day of the month from the extension, or else the day of `S`. In a shorter month, it is the last day of that month ([D20](decisions.md#d20-in-a-short-month-a-task-is-due-on-the-last-day)). |
| Years | the same as months with `12 × N`, always with the day of `S` |

Weeks always start on Monday, on every device and in every region ([D21](decisions.md#d21-weeks-start-on-monday)).
No occurrence is before 1 January 0001 or after 31 December 9999, because FHIR can't express such dates.

A date that meets the condition has one occurrence for each `timeOfDay`, or one that takes the whole day.

### All versions of a task

Several versions of a task normally have active periods that don't overlap.
They can still overlap for a while, for example when a new version has arrived on a device but the end of the old one hasn't.

1. Collect all versions with the same task identifier, except those with the status `entered-in-error`.
2. For each date, find the versions whose active period contains it. If there are several, use the one whose active period starts last. If these are equal, use the later `authoredOn`, compared as points in time. If these are equal too, use the `id` that comes last when compared character by character. A version whose `authoredOn` is missing or can't be read counts as later than all others.
3. Only this version creates occurrences on that date. If it is unsupported, there are none on that date, and the version is reported.

An unsupported version is included in step 2 on purpose: something newer applies on these dates, and showing the old schedule instead would be wrong.
It is only left out if its active period can't be read. See [What makes a resource unsupported](data-format.md#what-makes-a-resource-unsupported).

The status doesn't matter here, except for `entered-in-error`, because the active period already says when a version applies.

An example: a daily task moves from 8:00 to 9:00, and the change is registered on 10 February 2027.

| Date | Occurrence | From |
|---|---|---|
| 9 February | 8:00 | old version |
| 10 February | 9:00 | new version, which applies from the day of the change |
| 11 February | 9:00 | new version |

If the user already completed the task at 8:00 on 10 February, this completion is kept and shown too, see below.

### Adding what is stored

An occurrence is identified by the task identifier, the date and the time, if there is one.
All stored `Task`s with the same task identifier, date and time belong to it, no matter which version they point to.
Their status decides whether the occurrence is open, done, skipped or failed, see [Status](data-format.md#status). An unsupported `Task` doesn't change anything.

- **A completion without an occurrence.** A completion can have a date and time for which no version creates an occurrence, for example because the task moved to another time after the user had completed it. It is then shown as a done occurrence of its own (R7), which lasts until the end of its day. The same applies to a skipped occurrence, because it can still be a [trigger](#when-a-trigger-happens), and the user has to be able to undo it. A `failed` one isn't shown in this case.
- **Several completions.** If an occurrence has several completions, the one with the earliest `executionPeriod.end`, compared as points in time, counts wherever only one can be used. If two are equal, it is the one whose `id` comes first when compared character by character.
- **The title.** A done occurrence is shown with the title and instructions of the version that its completion points to, because this is what the user saw. If that version is missing, if nobody can tell that it belongs to this task, or if its title can't be read, the version that creates the occurrence is used, then the version that applies on that date, and then the latest version with a title. If there is none, the value of the task identifier is shown. A skipped occurrence that no version creates is shown in the same way, with the version that the `Task` with its `statusReason` points to. All other occurrences use the version that creates them. An app can show its own text for that version instead, see [Texts from a string catalog](behavior.md#texts-from-a-string-catalog).

"Missed" is not a stored state. An occurrence is missed if it is over and still open.

### From local time to a point in time

The user interface, reminders and the completion policy need a point in time.
It is calculated with the device's current time zone whenever it's needed, and never stored.
Clock changes are handled in the same way on every platform ([D46](decisions.md#d46-every-platform-calculates-dates-itself)):

- A local time that doesn't exist because the clocks go forward is moved forward by the length of the gap. In Berlin, 2:30 on 28 March 2027 becomes 3:30.
- A local time that exists twice because the clocks go back is the first of the two.
- An occurrence that lasts the whole day, or until the end of its day, ends where the next local date begins.
- An occurrence with a duration ends that much later in elapsed time.
- An occurrence never ends before it starts. In Greenland, the clocks go forward from 23:00 to midnight, so an occurrence at 23:30 on that day starts and ends on the next one.

In Kotlin, `ZonedDateTime.of(date, time, zone)` follows the first two rules. In December 2026, Java 27 and the Swift code gave the same result for about 424,000 local times around every clock change until 2040, in all 604 time zones.
The only exception was Cuba, because the two time zone databases had different versions. The same can happen on two devices of a user. It only moves the point in time, and never the occurrence, because the local date and time identify it.

## Completion policy

The policy limits when the user may complete an occurrence.
Its code comes from the code system `https://grovealliance.org/fhir/scheduler/CodeSystem/grove-scheduler-completion-policy`.
"Today" is the current local date on the device.

| Code | The occurrence can be completed |
|---|---|
| `anytime` | always, also before it starts |
| `same-day` | when today is the date of the occurrence |
| `after-start` | from its start on, without an end |
| `same-day-after-start` | from its start until the end of that date |
| `during` | from its start until its end |

The policy is checked when the user completes something.
It is never used to reject or hide a completion that is already stored.

## Relative schedules

Some tasks depend on something that happened, such as "take the survey 3 days after the walking test".
What happened is called the **trigger**. The task that depends on it is a **follow-up**.

The rule belongs to the task's definition ([D12](decisions.md#d12-relative-schedules-belong-to-the-tasks-definition)).
Nothing is created when the trigger happens. Every device calculates the follow-ups from what is stored.

For now, a trigger is always another task that was done or skipped, and a follow-up is due once for each of them.
Repeating follow-ups and [other events](#recorded-events-planned) are planned.

### Format

The extension `grove-scheduler-trigger` names the trigger:

```json
"occurrenceTiming": {
  "repeat": {
    "extension": [
      {
        "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-trigger",
        "extension": [
          {
            "url": "task",
            "valueIdentifier": { "system": "https://example.org/my-app/tasks", "value": "walking-test" }
          },
          { "url": "days", "valueUnsignedInt": 3 }
        ]
      }
    ],
    "boundsPeriod": { "start": "2027-01-05" },
    "count": 1,
    "timeOfDay": ["09:00:00"]
  }
}
```

- `task` is the identifier of the other task. It can also be the task itself: each ECG in My Heart Counts leads to another one 5 days later. Such a task is called a **chain**.
- `days` is the number of days from the trigger to the follow-up, from 0 to 2,147,483,647. If the task names itself, it is at least 1.
- A task with several triggers has one such extension for each of them. No task may be named twice, and a start date can't be combined with a trigger.
- The schedule has `count: 1`. Everything else is unsupported for now.
- The active period can have an end.

Any other content of the extension makes the version unsupported, also inside the identifier, so an older release reports a kind of trigger that it doesn't know.

### When a trigger happens

An occurrence of the named task is a trigger if at least one of its `Task`s has the status `completed` or `cancelled`.
Every occurrence counts once, however many `Task`s it has. Whether the task still has this occurrence in its schedule doesn't matter.
An occurrence that is open or has `failed` is no trigger. A server that closes an occurrence and wants the next one to come uses `cancelled`.

If there are several such `Task`s, only the earliest one counts here, also if it is a skipped one and the user has completed the occurrence since. Otherwise, a follow-up that was already done could come again.
"Earliest" compares `executionPeriod.end` as points in time, and then the `id`. A `cancelled` `Task` without `executionPeriod.end` uses `authoredOn`.

This `Task` gives two dates:

- **`T`, the day on which it happened:** the local date in this field as it was written, with the UTC offset of the device at that moment (R12). If the user does something two days late, the follow-up also comes two days later.
- **`C`, the day from which the follow-up counts:** the same as `T`. There are two exceptions, where `D` is the date of the occurrence:
  - If it was skipped before its day, `C = D`. Someone who skips the ECG of 11 January on 7 January gets the next one on 16 January, and not on 12 January.
  - If it is an occurrence of the follow-up itself, and `T + days` isn't after `D`, `C = D`. Otherwise, a second ECG on the same day would lead to itself, and no ECG would ever come again.

### Which day a follow-up is due

A trigger leads to at most one follow-up of a task.

Each version that names the trigger would put the follow-up on a day `P`. This is `C + days`, or the first day of the version's active period if that is later.
The first day may only be used if the task has a version that names the trigger and whose active period starts on `T` or before. Otherwise, this version doesn't count for this trigger.

Go through these versions in the order of their [priority](#all-versions-of-a-task), the lowest first. The first one for which one of these is true decides:

1. It is the version that applies on `P`. The follow-up is due on `P`.
2. An occurrence on `P` was completed or skipped by a `Task` that points to this version. That is the follow-up, and there is no other one. A `Task` that points to another version is about the follow-up of another trigger.

Versions with the status `entered-in-error` are included, although they never apply. An unsupported version names no trigger.

What the rules are for:

- **A version's first day** keeps a promise: the user did something while the task already existed, so a follow-up has to come. Without it, a chain stops for good if the next day falls into a break of the study, or if a new version shortens the number of days.
- **A new task** doesn't get follow-ups for triggers from before, unless their day is still to come ([D24](decisions.md#d24-a-new-task-has-no-occurrences-in-the-past)).
- **The second condition** keeps a follow-up done if its version changes on the same day, or if the user leaves the study on that day. Without it, it would come again on another day, and a chain would then run twice.

An example with 5 days. The study changes it to 7 days on 10 February, and the user has a break from 1 March to 31 March:

| Trigger | Follow-up | Why |
|---|---|---|
| 20 January | 25 January | from the first version |
| 4 February | 9 February | from the first version. The second one would say 11 February, but there is only one follow-up. |
| 8 February | 15 February | 13 February isn't covered by the first version any more, so the second one decides. |
| 26 February | 1 April | 5 March lies in the break. The version after the break applies from 1 April. |
| 1 March, before the user leaves on that day | 1 April | 8 March lies in the break. No version applies on 1 March, but one has started before. |

- If two triggers lead to the same date, there is one occurrence, because it has the same identity.
- If a trigger is undone, a follow-up that is still open disappears, unless another trigger leads to it too. One that was already done stays (R7).
- An unanswered follow-up stays open like every other occurrence, also if the trigger happens again ([D36](decisions.md#d36-every-trigger-leads-to-a-follow-up)).

**Accepted:** the date of an old trigger can still change, if it is undone and done again, or if a completion with an earlier date arrives from another device.
An open follow-up moves with it. If the follow-up was already done, it stays, and another one is open. A chain then has two open occurrences, and goes on twice until the user does both on the same day.
The same happens if a study moves the first task of a chain to another day, so that the user does it again.
An app can prevent this by completing all open occurrences of the task that are due when the user does it once.

### Recorded events (planned)

Other events, such as "first dose taken", would be another part of the trigger extension: a code for the kind of event instead of a `task`.

A custom event has to be stored, because a device can only calculate a schedule if it knows what happened and when.
It would be a third kind of stored resource, with the same rules as a completion: its own id, written once, and `entered-in-error` to take it back.
It needs a code for the kind of event, the user, and the time with a UTC offset.

`Observation` is the best candidate so far, because it has all of these fields, and FHIR describes it as also covering simple statements about a person.
`Basic` has no status, so an event couldn't be taken back.
Some events already have a resource of their own, for example `ResearchSubject.period.start` for a study enrollment.

### Still open

- **Repeating follow-ups**, such as "ask about side effects every week, starting on the day of the first dose". If the trigger happens again, it isn't clear whether a second series starts next to the first one or replaces it.
- **Longer circles.** Two tasks that only name each other stop if the user does both on the same day twice, because the exception for a task that names itself doesn't apply.

### Why not the standard extension

FHIR has an extension for this, `http://hl7.org/fhir/StructureDefinition/relative-date`. It isn't used, for three reasons:

- FHIR R4 itself defines it with other required parts (`event`, `relationship` and `offset`) than the current extensions package `hl7.fhir.uv.extensions.r4`. A server that validates against R4 would refuse the form that names a task.
- It names the task with a `Reference`. R4 allows a server to replace the identifier in a reference with an address, and the identifier can then be gone.
- It has the status "trial use", and HL7 has announced a successor called `relative-time`.

## Shared test cases

The rules in this document need one set of test cases that Swift, Kotlin and servers all run: resources and a range of dates as the input, and the list of occurrences with their states as the expected result.
The cases are in [`occurrence-cases.json`](../../Tests/GroveFHIRSchedulerTests/Resources/occurrence-cases.json) until the format is published. After that, they should live next to it. The [draft of the guide](https://github.com/SchmiedmayerLab/grove-fhir/pull/129) contains the same cases, so change both together.

In each case, `version` is the id of the supported `ServiceRequest` that an occurrence is shown with, `time` is missing if the occurrence takes the whole day, and `reported` lists the unsupported resources.
`title` and `reason` (the text of `statusReason`) are only there if a case is about them.
Write the expected results by hand from this document, never by running an implementation.

Points in time aren't part of the set yet. The cases for local times that don't exist or exist twice are in [`LocalDateTests.swift`](../../Tests/GroveFHIRSchedulerTests/LocalDateTests.swift).
It must not cover what is deliberately [not guaranteed](behavior.md#what-happens-to-each-task), such as who wins when a server and an app both change a task.
