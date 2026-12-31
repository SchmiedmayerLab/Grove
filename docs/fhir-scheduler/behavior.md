<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Behavior

This document describes what the scheduler does when an app uses it, and what it writes.
For the terms used here, see the [overview](README.md#terms).
The Swift code shows the intent. For what is implemented, the module's own documentation is authoritative.

## Working with tasks

Apps work with small Grove types instead of raw FHIR resources.
A resource is checked once, when it is loaded. After that, everything the scheduler needs is there, so an app never has to unwrap optional FHIR fields.
The FHIR resource is available as a property for code that needs it.

```swift
let scheduler = FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", backend: backend)

let bloodPressure = TaskDefinition(
    id: "bp-weekly",
    title: TaskDefinition.Text(localized: "Measure your blood pressure"),
    schedule: .weekly(every: 2, on: .monday, at: "09:00"),
    completionPolicy: .sameDay,
    reminder: .atStart
)

try await scheduler.setTasks([bloodPressure], of: .main, revision: 4)
```

```swift
ForEach(scheduler.occurrences(on: today)) { occurrence in
    TaskTile(occurrence) {
        try await scheduler.complete(occurrence, result: reference)
    }
}
```

An occurrence has its state, its start and its end.
`occurrence.version?.serviceRequest` returns the FHIR resource.

The app sets the `system` of its task identifiers once, and the `id` of a definition becomes the `value`.
The text for `subject.reference` comes from the [backend](backends.md), because it belongs to the user.
Both have to be the same on all platforms, because they are part of the [ids](data-format.md#ids).

Anything the scheduler reports, such as an unsupported resource or a refused change, is logged and made available to the app.

## Registering tasks

An app registers its complete task set whenever it starts.
It passes the name of the set and a revision, which is a whole number that it increases whenever something in the set changes.

> [!IMPORTANT]
> `setTasks` replaces the whole list. A task of the set that isn't in the new list ends, also if the app only wanted to add another one. An empty list ends all of them.

What the user has done always stays, and so do unchanged tasks and those of other sets. Each part of an app that changes independently therefore has a set of its own.
Most apps only need `TaskSet.main` ([D58](decisions.md#d58-task-sets-have-a-type-of-their-own)) and a set for each study.
For the tasks of a study, the name and the revision are [the same in every app](studies.md#names-and-numbers).

All apps that register the same set share one count, also across platforms.
The same revision has to mean the same tasks with the same content on iOS and on Android.
[Texts from a string catalog](#texts-from-a-string-catalog) are the exception.

**Why the app sets the revision, and not the scheduler:** two devices can have different releases of an app. Both register their tasks when they start, and each of them can see that a stored task differs from its own.
But neither can see which one is newer. If every device increased the revision whenever something is different, the old release would replace the tasks of the new one, the new one would replace them again, and this would go on with every start.
The number has to come with the release, so that the older one knows that it is out of date (row 3 below).

A set also has a **run**, which is 1 unless the set was ended and started again, see [Ending and resuming a task set](#ending-and-resuming-a-task-set).
In the following, a revision is newer than another one if its run is higher, or if the run is the same and the number is higher. "This revision" is the run and the revision that the app registers.

### Before anything is written

Registering first asks the backend to catch up with the server (R11).
It also waits until the server has confirmed or refused all earlier changes that this device made to versions. Otherwise, the device could decide based on a version that another device has already replaced.

If the server can't be reached, `setTasks` returns and says that the tasks are waiting, and the scheduler registers them as soon as it has caught up.
It waits for the backend's next snapshot, and also tries again by itself, with a delay that grows with every failure. The same happens if changes couldn't be stored on the device.
A later registration of the same set replaces one that is waiting.
On a device that has never reached the server for this user, no registered tasks appear until then. On all other devices, the stored ones are shown.

If one of its changes has no effect because another device was faster, registering runs again from the beginning. It then either finds that nothing is left to do, or decides again with the current data.
Everything that the app has done with the same task set since it started is checked again first, in the same order. Otherwise, the next run could end the tasks of an earlier one with a wrong date if the end of that run was refused.
If it comes to the same change again and this still has no effect, the server doesn't allow it. The scheduler then stops, tells the app, and tries again the next time the app starts.
If this was the end of a run, the next run isn't registered as long as the old one hasn't ended, for example by another device. It would end the old tasks with a wrong date, and that could never be corrected.

### What happens to each task

These terms are used in the rules:

- **Late version:** a version with the status `active` whose registration mark has an older revision than the mark of another version of the same task. It comes from an app that was out of date, and arrived after the newer one.
- **Latest version:** the version that applies on the latest date, using the order from [All versions of a task](occurrences.md#all-versions-of-a-task). Late versions and those that are `entered-in-error` are left out.
- **Last written version:** the version with the latest `authoredOn`, compared as points in time. If two are equal, it is the one whose `id` comes last when compared character by character. Versions that are `entered-in-error` count too, unless they have no readable `authoredOn`. Left out are all versions whose registration mark is older than the newest one of the task, whatever their status is. This includes late versions that were already cleaned up. Otherwise, cleaning up would hide that a server had acted last, and a task that the server ended would come back the next time.
- **A revision has written a version** if it is in the version's valid registration mark. **It has ended a version** if it is in its `grove-scheduler-ended-by`. An entry there without a revision ended the whole run, and counts as newer than every revision of this run. Versions that are `entered-in-error` count here too.
- **The set of a task** is the one in the valid registration mark with the newest revision. A task without any valid mark belongs to no set. A task keeps its set for good. To move it to another set, the app has to give it a new identifier.

The scheduler goes through the tasks of the set. For each one, the first row that applies decides:

| | The stored versions of the task | What happens |
|---|---|---|
| 1 | One of them is unsupported and isn't `entered-in-error`. | Nothing, and it is reported. |
| 2 | The task belongs to a different set. | Nothing, and it is reported as an error. |
| 3 | A newer revision has written or ended one of them. | Nothing. This app is out of date. |
| 4 | This revision has written one of them. Or it has ended one, and none has the status `active`. | Nothing. If this revision wrote the latest version, and that version has the status `active` but different content, it is reported as an error: the app forgot to increase the revision. [Texts from a string catalog](#texts-from-a-string-catalog) and the end of a [study's task](studies.md#when-a-user-takes-part) don't count as different here. |
| 5 | Someone else acted last: the last written version has the status `active` and no valid registration mark, or it was ended without `grove-scheduler-ended-by`. | Nothing. This is normal and isn't reported. |
| 6 | There is no latest version: apart from late versions, there are none, or all of them are `entered-in-error`. | A first version is written. |
| 7 | The latest version has the status `active`, the same content, and a registration mark from this run. | Nothing. |
| 8 | Anything else. | The new version replaces the latest one. |

In rows 4 to 7, the scheduler also ends late versions, if there are any. In row 8, all versions with the status `active` end anyway.

When a late version is cleaned up in rows 4 to 7, its `grove-scheduler-ended-by` names the newest revision in the registration marks of the task, not the revision that is being registered.
That revision is the reason why it ended. If the current revision were named, row 4 would treat the whole task as ended by it, and a task that is removed and added again at almost the same time could stay away for good.
This doesn't apply to tasks that were removed from the set, see below: their late versions are ended by the revision that is being registered, like all others.

After that, the scheduler ends the tasks that were removed from the set.
These are all tasks that belong to the set and aren't registered any more, unless a newer revision has written or ended one of their versions.
All their versions with the status `active` end. A task with an unsupported version is left alone and reported (R10).

These rules were tested with a simulation of several devices, app revisions, time zones and lost connections.
Change them only together with such a test, because small changes can make a task disappear or come back.

**Accepted:** if a newer revision finds a task unchanged, it writes nothing, so the stored version keeps the older revision.
An app whose revision lies between the two can then still change or remove the task. The newest app corrects this from the day on which it starts again. If the task was removed, the days in between stay without it, and a one-time task that was due on them is lost.

> [!NOTE]
> It is deliberately not guaranteed who wins when a server and an app both change a task.
> The rules above describe what the scheduler does for now: it leaves the server's version alone.
> The exception is a task that was removed from its set, which also ends for users whose version a server has adapted.
> Every platform should do the same, but apps and servers shouldn't rely on it, and the shared test cases must not cover it.

### What counts as the same content

The scheduler compares what the app defined, not the JSON: title, instructions, their translations and their language, category, schedule including its end, completion policy, reminder, study component and [values](data-format.md#values-of-the-app).
It doesn't compare the start of the active period, the authoring date or the registration mark.

The start date is only compared if the app asks for a specific one, see below.
For a task that follows others, the tasks that it follows are compared with their numbers of days, in any order.

With a new revision, a change that only affects the texts creates a new version too. Texts are compared character by character, so "é" as one character and as "e" with an accent are different.

### The start date

An app has three choices:

| The app | First version | Later versions |
|---|---|---|
| doesn't set a start date | the day of the first registration | keep it |
| sets a start date | that date | use the date that the app sets. A different date is a change. |
| sets an initial start date ([D47](decisions.md#d47-a-start-date-from-the-old-scheduler-is-never-compared)) | that date | keep the stored one. It is never compared. |

A task that [follows others](occurrences.md#relative-schedules) has no start date. If it becomes one with a start date and the app doesn't set it, that is the day of the change.

If an app doesn't set a start date, but a [first day](#writing-a-first-version) in the past, the schedule counts from that day.

A task has been registered if a revision has written a version of it, also if that version is `entered-in-error` because it was ended on its first day. In row 6, the start date therefore comes from the last written version, if its schedule can be read, also if something else in it isn't valid. Otherwise, a task that is due once would come back if the user leaves a study on the first day and resumes it later.

**A study** sets a start date, which is the date of the enrollment plus an offset.
If a new study revision changes the offset, the task moves for all participants, also for those who are already in the study. Someone who has already done a one-time task gets it again if its new day isn't over yet.

This only works if all devices calculate the same date. The enrollment therefore has to be stored once per user as a plain date, see [When a user takes part](studies.md#when-a-user-takes-part).

**An initial start date** is only for tasks that come from the old scheduler, see [Migration](migration.md#the-start-date). Every device has its own old start date there, and the first one that is stored applies to all of them.

### Writing a first version

The active period begins today, or on the start date if that is in the future ([D24](decisions.md#d24-a-new-task-has-no-occurrences-in-the-past)).
A new task therefore has no occurrences in the past, even if its start date is.

An app that restores a schedule that the user already had, such as during the [migration](migration.md#the-first-day), can pass an earlier first day.
The active period then begins on that day, or on the start date if that is later. The first day is only used if no version of the task is stored yet, also none that is `entered-in-error`, and is never compared.

**The tasks of a study** apply from the day on which the user has joined, or joined again after a break, also if a device registers them later ([D38](decisions.md#d38-the-tasks-of-a-study-count-from-the-day-on-which-the-user-has-joined)). If the start date of a task is later, it applies from there.
This only counts as long as no version of any task of the set was written or ended by another revision of the same [run](#ending-and-resuming-a-task-set), whether that revision is older or newer. Otherwise, the task applies from today, like all others. So what a later revision adds isn't missed on days before it existed, and an app that is out of date doesn't add a removed task to the past.
In a later run, the tasks can already have versions. The rule then only counts for a task without a version that is still `active`.

**Accepted:**

- A revision that stores nothing, for example because the study has no tasks yet, leaves no trace. The next one then counts as the first.
- If the app is closed after it has stored only some of the tasks, and the study has a new revision when it starts again, the others apply from today.

A task that is over is then written too, if it was due on or after its first day. Without the first day, it would be left out, see [Versions that would never have an occurrence](#versions-that-would-never-have-an-occurrence).

### Ending a version

Changes apply right away, from the beginning of the current day.
Replacing and removing a task both end versions, in the same way:

1. Only versions with the status `active` change.
2. If the active period begins today or later, the version becomes `entered-in-error`.
3. Otherwise, it becomes `revoked`. Its last day is yesterday, or its existing end if that is earlier.
4. `grove-scheduler-ended-by` is added, with an id for this change.

### Replacing a version

1. All versions of the task that have the status `active` end.
2. The new version applies from today, or from the day on which the user has joined again if it is the [first one of a run](#writing-a-first-version). If a `revoked` version of the task still has a last day on or after that day after step 1, the new version applies from the day after the latest such day instead. Versions that are `entered-in-error` don't count here.
3. `replaces` names the latest version that isn't `entered-in-error` after step 1. Late versions don't count.

The ends of the old versions and the new version are passed to the backend in one call to `save`: either all of them are stored or none ([B9](backends.md#what-every-backend-guarantees)).

What the user sees on the day of a change:

| Change | On that day |
|---|---|
| Only the text changes | Today's occurrences are shown with the new text. One that was already completed stays done and keeps the text that the user saw. |
| The time changes from 8:00 to 14:00 | The occurrence at 14:00 is open. If the one at 8:00 was already completed, it is shown as done as well. If not, it is gone. |
| The task is removed | Today's open occurrences are gone. Completed ones stay. |

**Different time zones.** It can already be tomorrow for another device of the user, or the user may have travelled west since the last change. A version that was ended there can have a last day of today or even later on this device, and it can't be changed again (R3).
A change or removal then only takes effect after that last day, and the ended version applies until then. This also means that a new one-time task that is due before that is skipped. This is accepted, because it only happens if the same task is changed twice within about a day in different time zones.

If the call reaches the server days later, the new version still begins on the day that was determined when it was written. If the task's time has changed, days on which the user completed the old occurrence on another device then also show a missed new one. This is accepted.

### Versions that would never have an occurrence

A first version or a replacement that would never have an occurrence isn't written, for example because its end is in the past or a one-time task is already over.
The old versions still end.
A task that follows others is always written, unless its end is before its first day, because nobody knows yet whether it will be due.

"Today" and "yesterday" are local dates on the device.

### Ending and resuming a task set

When a participant leaves a study, all of its tasks have to end, although the study's revision hasn't changed. They may also come back later.
The scheduler offers two functions for this ([D48](decisions.md#d48-a-task-set-that-is-resumed-has-a-new-run)). [Studies](studies.md#registering) explains when a study uses them.

```swift
try await scheduler.end(.main, run: 1, on: lastDate)
try await scheduler.setTasks(tasks, of: .main, revision: 4, run: 2)
```

**Ending a set** ends all versions with the status `active` of all tasks that belong to it, whatever their revision is.
The app passes the date on which the user stopped taking part. From this date on, the tasks don't apply any more:

1. Tasks for which a higher run has already written or ended a version are left out. So are tasks with an unsupported version, which are reported (R10).
2. A version whose active period begins on this date or later becomes `entered-in-error`. All others become `revoked`, with the day before as the last day, or their existing end if that is earlier.
3. `grove-scheduler-ended-by` names the set and the run, but no revision. This keeps devices that don't know about it yet from bringing these tasks back with a newer revision.

Like registering, ending first catches up with the server. If one of its changes has no effect because another device was faster, it runs again.
A registration of this run that is still waiting for the server on this device is cancelled, and nothing more is [imported](migration.md) for it. If another end of this run is waiting, the earlier date counts, because an ended version can't be changed again.

**Resuming a set** means registering it with the next run. All of its tasks get new versions that apply from today, also if their content hasn't changed. Those of a study apply from the day on which the user has [joined again](#writing-a-first-version).
They keep their start dates, so "every 2 weeks" keeps its rhythm. One-time tasks whose day is before the first day of the new version aren't written again. Tasks that follow others are, and what was due during the break then comes on the first day after it.

The app has to make sure of three things, because only it knows whether the user is taking part:

1. The run, and the date on which each earlier run ended, are stored once per user, like the date of the enrollment.
2. While the set is ended, the app doesn't register it.
3. Every device that learns that a run was ended calls `end` for it, also if the set has already been resumed. It does this whenever the app starts, before it registers the next run, and begins with the lowest run if there are several. Another device may have added tasks to an old run in the meantime. The scheduler can only repeat a refused change if the app has asked for it since it was started.

The days between two runs aren't covered by any version, so nothing was missed on them.
**Accepted:** if a change by a device that didn't know about the end arrives late, some of these days can stay covered and show up as missed.

### Planned or open

- **Tasks that users create themselves**, such as their own reminders, can't be part of a set that every device registers. Each one can have a set of its own, but this isn't complete yet ([Q8](decisions.md#open-questions)).

## Completing an occurrence

Completing writes one `Task`, see [Data format](data-format.md#a-completion-task). These checks are made in this order:

1. If the occurrence is already done on this device, the app gets the existing completion, and nothing is written. The exception is a call with a result that no completion refers to yet. This writes another completion, whatever the policy says, so that the result isn't lost ([D25](decisions.md#d25-a-second-result-is-stored-too)).
2. If the completion policy doesn't allow it, the app gets an error.
3. Otherwise, a completion is written. This is also possible for a skipped or failed occurrence, which is then done. Tasks that follow it [keep their day](occurrences.md#when-a-trigger-happens).

The completion points to the version that the user saw, also if the task has changed since then (D3). If the text of another version was shown because the right one was missing, it is that one. Whether it is allowed now depends on the current version. If that one doesn't have the occurrence any more, the version that the user saw decides.

The completion counts right away. The scheduler doesn't wait for the server. Whether some servers need to accept a completion first is an open question ([Q1](decisions.md#open-questions)).

The app can pass a reference to the result. The scheduler stores the reference, but doesn't read, upload or change the result itself.
Two references mean the same result if their `reference` is equal, or if they have none and are equal in everything else.

If two devices complete the same occurrence while they are offline, both completions are stored and keep their results. The occurrence shows as done once.
A server that counts progress has to count done occurrences, not `Task`s.

## Skipping an occurrence

An app can let the user skip an occurrence that they don't want to do or can't do, and say why.
This writes a `Task` with the status `cancelled`, and counts right away like a completion.

- Nothing is written if the occurrence isn't open.
- The completion policy doesn't matter. It limits when the user can do a task.
- There is no reminder any more.
- Tasks that follow it are due as if the user had done it ([D36](decisions.md#d36-every-trigger-leads-to-a-follow-up)). If the user skips it before its day, they [count from its day](occurrences.md#when-a-trigger-happens).

## Undoing

Undoing a completion sets all completions of the occurrence that the device knows to `entered-in-error`.
The occurrence is then open again, unless it was also skipped, or a server has marked it as failed.
Undoing a skip does the same with all `Task`s that say `cancelled`, also with those from a server.

If no version creates an occurrence for that date and time any more, it disappears instead.
[Follow-ups](occurrences.md#which-day-a-follow-up-is-due) that are still open disappear too.
Completing it again writes a new `Task` with a new id.

| What happens | Result on all devices after syncing |
|---|---|
| Two devices complete the same occurrence offline | done |
| One device undoes a completion while another one is offline | open |
| One device undoes a completion, and another one completes the same occurrence offline, where it was still open | done, because the user did it again |
| The same, but the other device already showed the occurrence as done | done if the app passed a new result, otherwise open |

The result of an undone completion is left to the app.
Undoing tells the app which results belonged to it, and the app decides what to do with them.
If undoing fails halfway because an occurrence has several completions, the app gets an error and finds the results in the completions that it had before.
This is current behavior and not a guarantee: the undone `Task` keeps its reference, so a later release could also mark the results.

## Reminders

Every device schedules its own reminders from what it knows. Nothing about them is stored except the setting in the task's definition.

- There is a reminder for every open occurrence whose task has one, if the time of the reminder is in the future.
- A reminder for a task that takes the whole day comes at 9:00, unless the task sets another time. An app can change this time for all its tasks (D27). It isn't stored, so the apps for all platforms have to use the same time.
- If several occurrences of a task have the same time for their reminder, there is only one, which belongs to the earliest open occurrence. An example is a task that is due at 10:00 and at 18:00 and always reminds at 9:30.
- A scheduled reminder disappears when the device learns that the occurrence isn't open any more, or that the task has ended or doesn't remind any more. If its text or its time has changed, it is replaced.
- A reminder that was delivered and that the user can still see disappears when its occurrence isn't open any more, or doesn't exist any more. If a completion is undone before the reminder was due, it comes back.
- All reminders of a task form one group (D28).
- The reminder's text is chosen when it's scheduled, so reminders are scheduled again when the language or the time zone changes.
- Its category for the notification center is built from the system and the code of the task's category.
- Its identifier is derived from the user, the task identifier and the occurrence, like the [ids of versions](data-format.md#ids). It doesn't contain the module's name (R13).
- When the user signs out, all reminders disappear. As long as the scheduler doesn't know the data of the user after a start, the reminders from before stay.

As long as the user hasn't decided about notifications, reminders are delivered quietly where the system supports it (D29).

An app can leave out or change single reminders, and find out which occurrence a tapped reminder belongs to.

### How many reminders

On Apple platforms, the system only keeps 64 scheduled notifications per app. The scheduler schedules up to 30, and fewer if the rest of the app needs the space.

The next reminder of every task comes first, and the others follow in the order of their dates. Otherwise, a few daily tasks would leave out the reminder of a survey that is due in three weeks.
The scheduler looks four weeks ahead, or a year if there are fewer reminders in that time than it can schedule. Reminders that the app leaves out don't count.

If the app isn't opened or refreshed for a long time, the reminders run out. A user with three daily reminders gets them for ten days.

### Refreshing in the background

The scheduler has one refresh function. It asks the backend to catch up with the server, updates the reminders, and then returns.
If the server can't be reached, it updates the reminders from what is stored on the device.
The scheduler's own background refresh calls it, and an app should call it whenever the system wakes it up in the background.

The system can stop the refresh early. The reminders are therefore updated with the stored data at the same time as the server is asked, and the next refresh is requested at the beginning.

On iOS, the scheduler asks to be woken up an hour before the next reminder, so that it knows whether the user has already done the task on another device. It asks for at least one refresh per day and at most one per hour. The system decides whether and when this really happens.

This can be many hours later. In a test with a real iPhone in December 2026, the scheduler had asked for a refresh from about 21:00 on. The app was new and had only been opened twice, and the iPhone wasn't connected to power. iOS didn't run the app during the night, so reminders arrived for tasks that were already done on another device. At 10:45, iOS started the app in the background. Within a second, it had the completions of the night, and it removed the reminders that were no longer needed.
Apple names what it takes into account, such as how the app is used, the battery, and how often the app has already run on that day. So an app must not depend on a refresh at a certain time.

iOS only keeps one request for such a refresh per app. An app that has its own calls the scheduler's refresh function when it runs, and doesn't turn on the scheduler's.

A device that hasn't refreshed can remind the user of something they already did on another device. This is accepted for now.
A server could prevent most of these cases with a silent push to the other devices, which would call the same refresh function. This is planned as a recommendation, not as a requirement.

## Texts and translations

A `ServiceRequest` contains a title and instructions in one language, and [all their translations](data-format.md#texts). Every device chooses one of them when it shows the task.
The language of the device never changes what is stored (R8).

There are two ways to set a text:

- **From data**, for example from a study or a server: the app passes the text in all languages, on iOS as a `LocalizationsDictionary<String>`.
- **From the app's string catalog**: the app passes a reference to the text, on iOS with `TaskDefinition.Text(localized:)`.

**Choosing a translation** ([D55](decisions.md#d55-every-platform-chooses-translations-in-its-own-way)): the device chooses in the same way in which the system chooses the language of an app, so that a task doesn't show up in another language than the rest of the app. If no language fits, it shows the text without a translation.
If the language of that text isn't known, only the language that the user prefers most counts.

### Texts from a string catalog

When the app registers the task, the scheduler reads the text from the catalog in all languages of the app, and stores all of them. It doesn't use the language of the device for that, so devices with the same release store the same.
The text in the app's development language becomes the title, and the others become its translations. A language in which the text isn't translated is left out. Numbers in a text are written in the way of each language, and not of the region of the device.
There are two exceptions, which an app should avoid: dates use the calendar and the time zone of the device, unless their format sets them, and a text can have variations for different types of devices.

The key of the text in the catalog is never stored.
`GroveScheduler` does store it. This is why tasks created from data are hard to translate there, why changing the language creates a new version of each study task, and why an iOS update required a data migration.

**A text can change without a new revision** ([D34](decisions.md#d34-texts-from-a-string-catalog-change-without-a-new-revision)). Corrected translations and new languages are part of every release, and nobody should have to think of the revision then:

| The text in the catalog has changed, and the app | What is stored | What this app shows |
|---|---|---|
| hasn't increased the revision | nothing changes, if this revision wrote the current version | the text from its catalog, also for what the user did with the current version |
| has increased the revision | a new version with the new text, like for any other change | the new text. What the user did before keeps the old one. |

It doesn't matter in which language the text has changed. A new key with the same text isn't a change, because the key isn't stored.

An app should increase the revision if the text means something else now, for example if the user has to measure twice instead of once. Otherwise, the history would say that they had done that before.

The app shows the text from its catalog only for a version that is exactly what it has registered:

- It is the latest version of the task, and has the status `active`.
- The same revision of the same set and run wrote it.
- Everything else in it is the same as in the app.

Otherwise, the stored text belongs to another change, and the app shows that one. This includes the time in which a new revision waits for the server: completions still point to the old version then, so the user has to see its text.
The stored text is also shown until the app has registered its tasks, and by apps that don't have the text, such as those of other platforms.

**The revision often hasn't written the current version**, because nothing in the task had changed when the revision was increased. Row 8 above then applies to a new text: the task gets a new version, and what the user did before keeps the old text.
This happens at most once for each revision, so releases with different texts don't replace each other's versions.

**Reminders** keep the text from the catalog if the system starts the app in the background and the app doesn't register its tasks there, as long as the task has no new version.

**Accepted:** two devices with different releases can show different texts for the same task, like the rest of the app. Other platforms and servers get a corrected text with the next revision of the set, whatever else that revision changes. The correction then isn't shown any more for what the user did before.

## Accounts

A scheduler shows the data of one user at a time.
Everything that waits belongs to the user for whom it was started. If the user signs out in the meantime, the call fails or is cancelled. If its change was already stored, it can also succeed, and the change stays with this user. It never continues with the data of the next user (B8).
The same applies to an occurrence that is still on the screen. Two users can have the same task at the same time, so the scheduler checks whose occurrence it is.

- **Signing in** connects the scheduler to that user's data. This is finished when their tasks are there, so an app can show them right after it. It doesn't wait for the server if there is data on the device. It also ends if the data can't be read ([L65](decision-log.md)). If the user signs out in the meantime, it fails, so that the app doesn't go on and register their tasks for the next user. The data of the user before is gone as soon as it starts.
- **Signing out** disconnects it, removes all reminders and clears the data from memory. It deletes nothing on the server. The scheduler also forgets which task sets were registered, because they can belong to the user, such as the tasks of their study. The app registers them again for the next user ([D49](decisions.md#d49-signing-out-makes-the-scheduler-forget-the-task-sets)).
- An app that deletes its local data when the user signs out should first give the backend time to send its changes, see [Signing out](backends.md#signing-out).
- If a user deletes the app, changes that haven't been sent are lost. This is accepted.

Tasks and completions from before the sign-in aren't moved ([D52](decisions.md#d52-the-scheduler-knows-backends-but-no-accounts)). An app with accounts registers its tasks when the right backend is connected.

### An empty list

A list can be empty because there is nothing to do, or because the tasks couldn't be loaded. The scheduler tells the app which of the two it is ([D40](decisions.md#d40-each-backend-decides-what-works-offline)), so that the app doesn't say that everything is done. The first row that applies counts:

| `loadingState` | When |
|---|---|
| `signedOut` | The scheduler isn't connected to a user. |
| `loaded` | The scheduler has caught up with the server since it was connected (`isCaughtUp`). |
| `notUpdated` | The device has versions of tasks, also if they are over. These are the ones that it already had. |
| `failed` | The backend has said that the connection was lost (`disconnected`), for example because the server doesn't let the user read the data, and nothing has come since. |
| `notLoaded` | The backend has delivered an empty snapshot, but nothing from the server. The device is offline and has never had the tasks. |
| `loading` | The backend hasn't delivered anything yet. |

Tasks that the app still has to register aren't included. If they have to wait for the server, registering them returns `waiting`.
