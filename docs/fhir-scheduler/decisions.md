<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Decisions and open questions

This document records why the scheduler is designed the way it is.
Read it before you suggest a different approach: the alternative may already have been considered.
For the terms used here, see the [overview](README.md#terms).

## Decisions

All decisions were made in December 2026.

### D1: All stored data is FHIR R4

FHIR resources can be read by Swift, Kotlin and servers without inventing a format.
The scheduler is meant as a FHIR scheduler for apps, not as an existing scheduler with a FHIR export.

*Rejected:* our own format, with a conversion to FHIR for the exchange with servers. It would have needed two models and a specification for the conversion on every platform.

### D2: Tasks are defined by `ServiceRequest`, and `Task` only stands for completions

`ServiceRequest` has a field for a schedule. The R4 `Task` has none, and describes one piece of work instead of a repeating one.

*Rejected:*

- `Task` for the definition, with the schedule as an input value. No other FHIR software would find the schedule there.
- One stored `Task` per occurrence whose status is updated. Repeating tasks have endless occurrences, and the stored ones go out of date.

A completion points to its version with `focus`, which FHIR describes as the request that a `Task` works on. `basedOn` is for a higher-level request that led to it, so it isn't used.

### D3: Every change creates a new version

A single resource that is overwritten would lose the history.
The active period says when each version applied, and `replaces` links them.
Every completion points to the version that the user saw, except for [migrated](migration.md) ones.

This also applies to small changes such as a corrected typo. The new resource is complete, and the old one is only ended, never edited.
[Texts from a string catalog](behavior.md#texts-from-a-string-catalog) are an exception: a corrected one doesn't need a new version ([D34](#d34-texts-from-a-string-catalog-change-without-a-new-revision)).

*Rejected:*

- Editing the texts of an existing resource. It would need fewer resources, but old completions would then show a text that the user never saw.
- Version numbers in the resource as the only link. They say nothing about when a version applied.
- FHIR's `meta.versionId`. The server assigns it, servers don't have to support it, and Firestore has nothing like it.
- `relevantHistory` as the source for the active periods. It is meant for audit information, and reading it would require a third resource.

### D4: The start date is separate from the active period

"Every 2 weeks" needs a date to count from, and this date has to survive when a new version starts on another day.
The start date defaults to the day on which the task was first registered, and later versions keep it unless the app sets another one.
FHIR has no standard extension for this.

### D5: Servers can add and change tasks without the app

A study team or a server may need to adapt a task for one participant.
The scheduler therefore works only with what is in the resources (R8), and marks the versions it writes itself, so that it recognizes everything else as someone else's.

Who wins if the server and the app both change a task is deliberately not specified. The implementation leaves the server's version alone.

### D6: Each backend owns its storage

Firestore already has a cache, a queue for unsent writes and live updates. Using them keeps the scheduler small.

*Rejected:* one local copy and one sync engine inside the scheduler, with thin backends. It would behave the same everywhere by design, but it duplicates what Firestore does, stores everything twice, and has to be built again on Android.
The shared [test suite](backends.md#what-every-backend-guarantees) is there to keep the backends consistent instead.

### D7: Occurrences follow local time

"9:00" means 9:00 wherever the user is.
Occurrences are identified by local date and time, so completions still match after travelling, and on devices in different time zones.

*Rejected:* a fixed time zone per task. It suits appointments, but a reminder from Berlin would arrive at midnight in California. It can be added later as an option.

### D8: Completions can be undone, and each one has its own id

With one shared id per occurrence, a completion made offline would be refused if another device had undone an earlier one in the meantime.
With separate ids and a status that only changes in one direction, the order in which devices sync doesn't matter, and the results of two devices are both kept.

*Rejected:* one id per occurrence. Servers could count `Task`s directly, and it would be closer to the study guide.

### D9: The app decides what happens to the result of an undone completion

Results can be questionnaire answers, health data or files, and the scheduler owns none of them.
This may change later. The undone completion keeps its reference to the result to allow it.

### D10: Reminders are scheduled by each device, without a server push

This works with every backend.
A device that hasn't refreshed may remind the user of something that is already done, which is accepted for now.
Firestore doesn't avoid this by itself: it only delivers changes while the app is running.

### D11: The migration imports completions and start dates, but no old versions

See D30 to D32 for what this means for users.
Two devices have two separate histories of versions, which are hard to merge. Completions can simply be added together.
After the import, the old data is deleted ([D39](#d39-the-old-scheduler-deletes-what-has-moved)). The versions of a moved task can't be imported later either.

### D12: Relative schedules belong to the task's definition

Every device can then calculate a follow-up from the stored completion.

An app can still create tasks by itself in special cases, but the scheduler doesn't rely on it.

*Rejected:* the app creates the follow-up when it sees a completion. Two devices would create it twice or not at all, and undoing a completion would need a cleanup. `GroveStudy` works this way today.

The first iteration only had to make sure that the format allows it. Tasks that are due once after another one were added soon after ([D36](#d36-every-trigger-leads-to-a-follow-up)). Repeating follow-ups and recorded events as triggers are still missing.

### D13: Apps use small Grove types, not FHIR resources

Most FHIR fields are optional, even those the scheduler requires.
Checking a resource once when it's loaded keeps this out of apps and user interfaces.
Views in SwiftUI will use the same types.

### D14: A new module next to the old one

Apps can try the new scheduler, or parts of it, without rewriting everything at once.
The module is called `GroveFHIRScheduler`, which still fits when the old one is gone.
It doesn't need all features of the old one, or the same programming interface.

There is a Kotlin port of `GroveScheduler`. It is not a basis for this design, and the new scheduler doesn't have to be compatible with it.

### D15: The common schedules of today's scheduler are enough at first

Supporting everything that `Timing` can express would delay the first iteration. More can be added later, because unsupported schedules are reported and left untouched (R10).

A few rarer schedules of today's scheduler are left out too: every N hours unless N divides 24, a certain weekday of a month such as the third Wednesday, a yearly date that differs from the start date, and other custom recurrence rules. FHIR has no standard way to write most of them. See [Planned schedules](occurrences.md#planned-schedules).

### D16: Changes apply right away

A changed task applies from the beginning of the current day, and a removed one is gone at once.
Corrections reach users immediately, and versions still need only dates, not times.

The catch is that a user can see a task twice on the day of the change if its time has changed and they had already completed it.
See [Possible later changes](#possible-later-changes).

### D17: One revision number for all platforms

An app has one revision number for its whole task set, and iOS and Android share it.
An older app can then tell that a newer one has already updated the tasks, and users with both platforms see each task once.

*Rejected:* a separate task set and revision per platform. A user with both would see every task twice.

### D18: When a study moves a task, it moves for everyone

If a new study revision changes on which day after the enrollment a task is due, this also applies to participants who are already in the study.
All participants then follow the same revision.

The catch is that someone who has already done a one-time task can get it again. If the new day is over already, someone who hasn't done it doesn't get it any more.
See [Possible later changes](#possible-later-changes).

### D19: The app decides what happens when a participant joins a study again

The scheduler only offers to end a task set and to resume it.
Whether a participant starts over or continues is a question for the study, so `GroveFHIRStudy` offers both, and the app chooses. See [Leaving and joining again](studies.md#leaving-and-joining-again).

The same applies when a participant installs the app again or uses another device: the app decides whether everything continues or starts over.
In `GroveStudy`, every installation starts some of the tasks again, because the scheduler has lost its data.

### D20: In a short month, a task is due on the last day

A monthly task for the 31st is due on 30 April, and on 28 or 29 February. This way, no month is left out.

*Rejected for now:* skipping months without that day, as Apple's `Calendar.RecurrenceRule` does. See [Possible later changes](#possible-later-changes).

### D21: Weeks start on Monday

"Every 2 weeks" depends on where a week begins. It is the same on every device and in every region, and Monday is the default in calendar standards.

*Rejected:* storing the first day of the week with each task. It would need another field, and no study has asked for it.

### D22: "Ends after N times" is stored as an end date

The end date is the date of the last occurrence, counted from the start date. Missed occurrences count too, as in today's scheduler.
FHIR's `count` can't be used, because it counts within the active period, which changes with every version.

### D23: A server can close an occurrence

`cancelled` means that the occurrence was skipped, for example because a study excused the participant. `failed` means that it was closed without being done.
If there is a completion as well, the occurrence counts as done.

An app can also write `cancelled`, if the user skips something ([D36](#d36-every-trigger-leads-to-a-follow-up)). It never writes `failed`. When an app moves from the old scheduler, it says which old completions mean "skipped".

### D24: A new task has no occurrences in the past

A task applies from the day on which it is registered for the first time, even if its start date is earlier.
Otherwise, days on which the user couldn't know about the task would show up as missed.

There are two exceptions. The tasks of a study count from the day on which the user has joined ([D38](#d38-the-tasks-of-a-study-count-from-the-day-on-which-the-user-has-joined)). For a schedule that the user already had elsewhere, such as in the old scheduler, the app can pass its first day.

### D25: A second result is stored too

If the user does something again that is already done, and the app passes a new result, the scheduler writes another completion.
The occurrence still counts as done once, and no result is lost.

### D26: The Firestore collections are called `schedulerServiceRequests` and `schedulerTasks`

They are below the user's document. iOS, Android and servers use the same names.

*Rejected:*

- The plain FHIR names `ServiceRequest` and `Task`. The scheduler reads everything in its collections, so an app couldn't use these names for anything else.
- `groveServiceRequests` and `groveTasks`. These names don't say which part of Grove the data belongs to.

### D27: Tasks that take the whole day remind at 9:00, and an app can change this

It is one setting per app, and a task can still have its own time. The setting isn't stored with the tasks, so all platforms have to use the same one.

*Rejected:* always 9:00, without a setting.

### D28: Reminders are grouped by task

All reminders of a task form one stack in the notification center. The format needs no field for this.

*Rejected:*

- Letting each task choose its group, as in `GroveScheduler`. It would need a field in the format that is hard to remove later.
- One group for all tasks.

### D29: Reminders start quietly

As long as the user hasn't decided about notifications, the scheduler asks iOS for the permission to deliver quietly. The user isn't asked, and reminders appear in the notification center without a sound or a banner. This is how `GroveScheduler` does it too. An app can turn it off.

*Rejected:* no reminders until the app has asked for the permission.

### D30: Missed occurrences go back to the last change of a schedule

The new scheduler only knows the current schedule of a task that comes from the old one (D11). A task therefore applies from the first day on which its current schedule describes correctly when it was due.
Tasks that are due once stay visible until the user does them.

*Rejected:*

- Calculating the whole history with the current schedule. The study of My Heart Counts has changed its schedules several times, so users would see surveys as missed that they did on another day.
- No missed occurrences from before the update. Tasks that a user could still do would disappear.

### D31: An old completion counts for the same day

If the time of a task has changed, its old completions don't fit any occurrence exactly. They then count for the nearest free time on the same day.
A task that is due once and was done counts as done, also if it has moved to another day that is over.

*Rejected:* keeping such completions separate. The same day would show the task twice, once as done and once as missed.

### D32: The old scheduler hides moved tasks itself

`GroveScheduler` got a small addition for this. It has no effect in apps that don't migrate, and no app can forget to do it.

*Rejected:* leaving `GroveScheduler` as it is. Every app would have to filter its lists and its reminders.

### D33: The data on the device is in an SQLite database

Every user has [a database of their own](backends.md#on-the-device), with one table that contains every resource as JSON. The same backend can also keep it in memory.

*Rejected:* a file with a line for every change, and a column for every field. See [why](backends.md#why-this-form).

### D34: Texts from a string catalog change without a new revision

An app can take titles and instructions from its string catalog. [All languages are stored](behavior.md#texts-from-a-string-catalog) with the task.
If a text changes in a later release, the app shows the new one without a new revision, because it is too easy to forget that a corrected translation needs one.

*Rejected:* storing only the key of the text, because no other platform and no server could show it. Requiring a new revision for every change of a text.

### D35: The app stores when a user takes part in a study

All devices of a user need the same dates for when they joined and left, or they create different tasks.
Apps with accounts often have these dates on their server already. The app therefore stores them and passes them to the scheduler, see [When a user takes part](studies.md#when-a-user-takes-part).

*Rejected:* Grove stores a FHIR `ResearchSubject` next to the tasks. Apps would get this for free, but some would have the dates in two places that can contradict each other, and every backend would need a third kind of resource. This can still be added later.

The [trial in My Heart Counts](migration.md#before-my-heart-counts-can-switch) has shown what this costs: about 200 lines in the app, and most of the mistakes that reviews found there. It stays this way for the first version, because it leaves apps more freedom.

If Grove does this later, every period could be a `ResearchSubject`, whose id is calculated from the user, the study and the position of the period. If two devices let the user join at the same time, both write the same resource, and the first one counts. Leaving sets the `status` to `withdrawn` and the end of the `period`, once. The number of the enrollment needs an extension.
Apps that already store the periods could hand them over, because they contain the same.

### D36: Every trigger leads to a follow-up

If a task follows another one that the user does several times, it comes every time. A follow-up that wasn't done stays as missed, like any other occurrence.
Skipping a task counts like completing it, and an app can skip tasks. In `GroveStudy`, a skipped ECG also leads to the next one.
If the user skips a task before its day, the follow-up counts from the planned day. If it would be due while the user has a break from the study, it comes on the first day back.
An occurrence that has `failed` has no follow-up. Only servers write this status. If a server closes an occurrence and wants the next one to come, it writes `cancelled` ([D23](#d23-a-server-can-close-an-occurrence)).
The format is described in [Relative schedules](occurrences.md#relative-schedules): a follow-up names the other task and a number of days.

*Rejected:*

- Only the newest follow-up stays open. It could disappear just when the user wants to do it, and nobody could see that one is missing.
- Each task says whether it follows every time or only the first time. No study needs this yet, and it can be added later.

### D37: A completion that the old scheduler has deleted is imported as done

`StudyManager` deletes the completion of an ECG or a walk test that the user did before its time. The migration can prove that the user completed or skipped it, but not which of the two.
It is imported as done, because skipping is the exception, and marked with `restored`, so that a study can leave it out.

*Rejected:* importing it as skipped. This would never claim something that nobody has recorded, but it would be wrong for most of them.

This only happens during the migration. In the new scheduler, a completion is a resource of its own, which is never deleted (R4).

### D38: The tasks of a study count from the day on which the user has joined

They apply from this whole day, also if a device registers them later. So nothing depends on when a device had a connection, or on which side of midnight it registered the tasks.
A task that is due at 9:00 is there on this day, also if the user joined at 23:00.

A task that a later revision of the study adds applies from the day on which it is added. The user would otherwise see it as missed for months in which it didn't exist.
In an app without a study, a task applies from the day on which it is registered, unless the app says otherwise ([D24](#d24-a-new-task-has-no-occurrences-in-the-past)).

**Accepted:** if someone joined long ago, and nothing about their tasks is known on any device or server, everything since then shows up as missed. [Writing a first version](behavior.md#writing-a-first-version) lists two rarer cases.

*Rejected:* counting from this day only if a device registers the tasks within 7 days. It was meant for devices that are offline, but users need a connection to join.

### D39: The old scheduler deletes what has moved

The migration happens once: it reads the old data, creates the same in the new scheduler, checks that everything has arrived, and then [deletes](migration.md#deleting-the-old-data) it. The old scheduler will be removed at some point, and personal data shouldn't stay on the device without a purpose.
This also means that a release can't go back to the old scheduler without losing what the user has done, and that values that an app has attached to old tasks and outcomes are gone.

Several people who share a device aren't supported, so nothing records whose data it is.

*Rejected:*

- Keeping the old data, so that a later release can import more, such as old versions.
- Recording who has signed in, so that everyone only gets their own data. It was a large part of the migration, and an app can delete the old data when someone signs out.

### D40: Each backend decides what works offline

The scheduler does nothing special for devices that are offline for a long time. Data on the device is always there, Firestore has its own cache and its own queue, and other backends decide for themselves.

A backend has to be able to say that it couldn't load the tasks, and the scheduler passes this on: `loadingState` tells an app whether [an empty list](behavior.md#an-empty-list) means that there is nothing to do.

### D41: The id of a study task only contains its schedule

It is `study.<enrollment>.<schedule id>`. `StudyManager` put the ids of the study, the component and the schedule into the id of a task, which made it 129 characters long.
Now, the id only makes sure that two devices that register the same study without knowing about each other mean the same task. Everything else is stored with the task: the component in its own field, and the study, the enrollment and the schedule as [values](#d42-an-app-can-attach-values-to-a-task). An app doesn't take the id apart.

In Grove, `StudyDefinition.component(for:in:)` returns the component that the user has to do. The old scheduler stored a copy of it with every task, as `studyScheduledTaskAction`. The new one looks it up, so it always fits the current version of the study.

*Rejected:* keeping all three ids. A study that changes the component of a schedule would then get a new task, but every stored task, completion and trigger would contain the long id.

### D42: An app can attach values to a task

A task can have values with a key. They are in an [extension](data-format.md#values-of-the-app) of every version, so an occurrence has them without a copy.

Values can have any type that a platform can turn into JSON. A text, a number, and `true` or `false` are stored as FHIR values, so all platforms and servers can read them directly. Everything else is stored as JSON.
On iOS, a type decides about this with its `Codable` code, so the scheduler needs no protocol of its own. The macro `@UserInfoEntry` turns a value into a property.

Errors aren't hidden, as in `GroveScheduler`: a value that can't be encoded is refused when the task is registered.

*Rejected:*

- A choice of the encoding for each value, as in `GroveScheduler`. Property lists only exist on Apple platforms, and all devices have to write the same.
- JSON as `base64Binary`. Nobody could read it in a database without decoding it first.
- Objects as nested FHIR extensions. Every platform would need an encoder and a decoder for this, and an extension can't express an empty list. Other FHIR software still wouldn't know what the fields mean.
- The name `@Property`, which the macro of `GroveScheduler` has. An app that imports both modules wouldn't compile.
- No values at all. An app would have to keep them in a place of its own, by the ids of the tasks.

### D43: The id of a version is calculated

It is [derived](data-format.md#ids) from the user, the task, the run and the revision. So two devices that register the same tasks write the same resource, and not two.

*Rejected:* random ids. A backend would have to find out which of two versions counts, and every device would have to agree with it.

### D44: Every change that ends versions has an id

A server can receive the same change twice, for example from Firestore's queue. It can also receive one from a device that was too slow, because another one has already ended the version for the same revision.
The first one has to succeed, and the second one has to be refused. Without the [id](data-format.md#registration-mark), both would look the same.

### D45: The names in the data format

All extensions, code systems and codes have the names in [Data format](data-format.md). None of them contains the name of the Swift module (R13), because renaming the module would otherwise need a migration of everyone's data.
They can still change until the first app ships with the scheduler, above all if the format becomes part of a guide ([Q2 and Q3](#open-questions)).

### D46: Every platform calculates dates itself

The rules in [Calculating occurrences](occurrences.md#calculating-occurrences) are implemented on every platform, because calendar libraries differ. Foundation skips a month without a 31st, for example.
[Shared test cases](occurrences.md#shared-test-cases) make sure that the results are the same.

Platforms also handle clock changes differently, so there is one rule for all: a [local time that doesn't exist](occurrences.md#from-local-time-to-a-point-in-time) moves forward by the length of the gap, and of one that exists twice, the first one counts. An occurrence never ends before it starts.

*Rejected:* creating a `Calendar.RecurrenceRule` whenever dates are needed. Android has nothing that is guaranteed to give the same dates.

### D47: A start date from the old scheduler is never compared

"Every 2 weeks" needs a start date to know which weeks are meant. In the old scheduler, every device had its own one. The first one that is stored applies to all devices, and a different one on another device isn't a change of the task.
The same applies to the [first day](migration.md#the-first-day) of a task that has moved.

*Rejected:* treating it like the start date of any other task. Two devices would replace each other's versions again and again.

### D48: A task set that is resumed has a new run

The [run](behavior.md#ending-and-resuming-a-task-set) of a task set increases whenever it is registered again after it was ended, for example because a user joins a study again. Runs count before revisions.
So a device that doesn't know yet that a user has left can't bring back tasks that have ended, not even with a newer revision.

### D49: Signing out makes the scheduler forget the task sets

This only concerns its memory, and nothing is deleted on the server. The registered sets can belong to the user, such as the tasks of their study, and the next user may take part in another one.
The app [registers them again](behavior.md#accounts) after the next sign-in.

### D50: A study becomes the same tasks on every platform

[Studies](studies.md) has the rules for this, with all names and numbers. If two platforms had different ones, a user would see tasks twice, or each device would end the tasks of the other.
Among other things, a study's tasks don't apply any more on the day on which the user leaves, and a schedule that can never start is left out.
Whenever the rules change, the [rules version](studies.md#names-and-numbers) increases.

### D51: A completion refers to its result

The `output` of a completion contains [references](data-format.md#a-completion-task), and not the results themselves. A measured blood pressure, for example, is an `Observation` of its own, where other FHIR software looks for it.

*Rejected:* values in the `output`, such as a weight. FHIR allows this, but the measurement would then only exist in the completion.

An app can't attach anything else to a completion, except for a reason why something was skipped. No app needs this yet.

### D52: The scheduler knows backends, but no accounts

An app decides which backend the scheduler uses, and when. It registers its tasks when the right backend is connected, for example after the user has signed in.
The scheduler doesn't know whether anybody is signed in, or what kind of account it is. So it doesn't move anything from before the sign-in either.

An app with Firebase that lets people start without an account can sign them in anonymously. They keep their id when they create an account later, and with it their tasks.

### D53: Apps filter occurrences with their own code

The scheduler returns the occurrences of a range of dates as a list, which an app filters like any other one. Everything is in memory, so this is fast, also with thousands of completions. In the trial in My Heart Counts, this replaced three types of queries.

*Rejected:* a type for queries, like `@EventQuery` in `GroveScheduler`. Tags aren't needed either, because an app can [attach](#d42-an-app-can-attach-values-to-a-task) what it wants to filter by.

### D54: The new scheduler needs iOS 18, macOS 15 and watchOS 11

These are the minimum versions of My Heart Counts too, and no other app needs older ones.

### D55: Every platform chooses translations in its own way

A device shows a task in the language that its system would choose for an app. So a task never has another language than the rest of the app on this device.
In rare cases, two platforms show different ones, for example if a user prefers European Portuguese and there is only a Brazilian translation. Nothing that is stored depends on this.

*Rejected:* the same rules on all platforms.

### D56: The backend for a custom server waits for the first app that needs one

Until then, only the tests have a small one, together with a small server. It shows that a server only has to answer [two requests](backends.md#custom-server-planned), and that everything else can be the same for all servers.
The scheduler's other tests use it too, wherever they need a server and several devices.

*Rejected:* a finished backend now. Nobody could use it yet, and the first app will show what is missing.

### D57: The format follows the guide

A [draft of the FHIR guide](https://github.com/SchmiedmayerLab/grove-fhir/pull/129) describes the format. Writing it has shown two things that were changed here too:

- **A start date and a trigger have an extension each.** Before, `grove-scheduler-start` contained either a date or the parts of a trigger. FHIR's tools refuse an extension that can have both.
- **A point in time with a leap second is unsupported.** Many platforms can't read one, so two devices could disagree on which of two completions was the first.

*Rejected:* waiting until the guide is reviewed. Nobody has stored data in this format yet, so a change doesn't need a migration now.

### D58: Task sets have a type of their own

An app names a task set with `FHIRScheduler.TaskSet`, and not with a text. It writes each name in one place only, so that a typo can't create a second set. The tasks would then belong to the wrong one, and a task can't move.

`TaskSet.main` is for the app's own tasks. Its name comes from the `system` of the app's task identifiers, which every app has to choose anyway, and which is already the same on all platforms.

*Rejected:*

- Making the name from the app's bundle identifier. It is often a different one on Android, in a watch app and in test builds, so the same tasks would belong to different sets. It also isn't a URI, and would need a domain.
- Using `main` if an app doesn't name a set. `setTasks([task], revision: 1)` doesn't show that it only replaces the tasks of one set.

### D59: The function that takes all tasks is called `setTasks`

`setTasks(_:of:revision:)` replaces the tasks of a set, as `setNotificationCategories(_:)` does for notifications in iOS. The documentation says first that a missing task ends.

*Rejected:* `register`, its first name. It sounds as if it added tasks, and `register([walk], …)` would have ended all others. A study is still registered with `register(_:for:)`, because it always contains all of its tasks.

These documents still call it "registering a task set" when it is about the rules, and the note on a version is the [registration mark](data-format.md#registration-mark).

### D60: A backend delivers all resources, and the store keeps them in memory

After every change, a backend gives the scheduler a snapshot with everything that is stored, and not only what somebody asks for. On the device, the store keeps all resources of the two types in memory for this, and makes sure itself that they are up to date. See [why](backends.md#why-everything-is-also-in-memory).

*Rejected:*

- A copy that the backend keeps next to the store, which is how it was at first. The backend had to update both, and remember what it had read already.
- Reading everything from the database for every snapshot. Completing a task would take longer the more completions there are.
- Sending only what has changed. The scheduler would have to put it together, and would keep wrong data after one missed change. After a missed snapshot, the next one corrects everything.
- Loading only the dates that are shown. It isn't needed yet, and every backend would have to be able to do it.
- Keeping only some resources of a type in memory, chosen by a filter. Whoever asks for all of them would still need the others.

### D61: The store only contains valid FHIR

`FHIRStore` takes and returns the types of FHIRModels, and never JSON. Whatever is stored can be read again, because `save` tries this first. If something can't be decoded all the same, reading it is an error.

Backends whose data also comes from others, such as Firebase or a server, still work with JSON. FHIRModels leaves out what it doesn't know, so writing a resource back would delete it there.

*Rejected:* JSON in and out of the store, which is how it was at first. On the device, nobody else writes, so there was nothing to preserve. It also needed code for resources that can't be decoded, which didn't exist.

If the store ever contains a copy of what a server has, this comes up again. It can then be added: the table contains the JSON already.

## Possible later changes

These were decided one way, but may be changed later. Don't build anything that makes them impossible, and don't present the current behavior as a guarantee.

| Now | Possible later | See |
|---|---|---|
| Changes apply right away. | They apply from the next day. Nothing would change for the user in the middle of a day, and a task would show up twice less often: only if the user completed the old occurrence early, or on a device that hadn't received the change yet. The catch is that corrections arrive a day late. In [Ending a version](behavior.md#ending-a-version), the last day would be today, and the new version would begin tomorrow. | D16 |
| A study that moves a task moves it for everyone. | Only new participants get the new day. Nobody would get a survey twice, and running participants would keep their rhythm. The study would use an [initial start date](behavior.md#the-start-date). | D18 |
| The app decides what happens to the result of an undone completion. | The scheduler marks the result as well. | D9 |
| In a short month, a task is due on the last day. | It is skipped in months that don't have the wanted day. Both could be offered as a choice, which needs a new field in the format. | D20 |
| The server's version stays if a server and an app both change a task. | Any other rule. | D5 |
| Tasks follow local time. | A task can have a fixed time zone. | D7 |
| Reminders don't use a server push. | Servers can send a silent push after a completion. | D10 |
| Every reminder is scheduled on its own, so they run out if the app isn't opened for a long time. | A task without an end that is due every day could use one repeating notification. It would also remind on days on which the task is already done. | [How many reminders](behavior.md#how-many-reminders) |
| The backend on the device creates its own store. | An app can pass one in. The backend then has to [learn about every change](backends.md#if-an-app-passes-in-its-own-store). | D60 |
| Everything that is stored is in memory. | Only the dates that are shown are loaded, if apps have tens of thousands of completions. | D60 |
| The app stores when a user takes part in a study. | Grove can store it too, as a `ResearchSubject`. | D35 |
| Apps build their own lists of today's, missed and completed tasks, and their own tile if the simple one isn't enough. | Grove offers these. The list and the tile in `GroveFHIRSchedulerUI` can already do some of it, but only for one day. Skipped tasks could say when they were skipped. | L68, L88 |
| An app can only attach references to a completion. | It can attach its own data, like the `userInfo` of a task. Apps that don't know this ignore it, so nothing has to be migrated. | D51 |
| The migration imports no old versions. | An "import everything" mode. It would only help users whose tasks haven't moved yet, because the others don't have the old versions any more. | D11, D39 |

## Assumptions

An assumption is a detail that was filled in while writing these documents, and that nobody has confirmed yet. There are none at the moment. Until the first app ships with the scheduler, the decisions that they became can still be changed.

| Assumption | Decision |
|---|---|
| A1, A2 | D16, D17 |
| A3 | D43 |
| A4 to A8 | D20, D21, D15, D22, D23 |
| A9 | D36 |
| A10 | D31 |
| A11, A19 | D45 |
| A12, A13 | D46 |
| A14 | D47 |
| A15, A16 | D24, D27 |
| A17, A18 | D3, D8 |
| A20 | D25 |
| A21, A22 | D48, D49 |
| A23 | D33 |
| A24 | D44 |
| A25 | D2 |
| A26, A27 | D39, D38 |
| A28 | D50 |
| A29 | D37 |

## Open questions

Q6 has been decided and became D19, Q7 became D35 and [Studies](studies.md), Q9 became D28, Q10 became part of D14, Q15 became part of D19, Q16 became D26, Q17 became part of [D23](#d23-a-server-can-close-an-occurrence) and D36, Q18 was decided in [L88](decision-log.md) and D40, Q19 became part of D35, Q4 became D55, Q5 became part of D42 and D51, Q11 became D54, Q12 became D52, and Q13 became D53.

### Affect the data format

- **Q1: Does a server have to accept a completion before it counts?** Some study platforms may need this. Backends can already report changes that the server hasn't confirmed, so an app could show them differently. Raised in [Grove#83](https://github.com/SchmiedmayerLab/Grove/issues/83).
- **Q2: How does this fit the study guide?** Either the guide changes where the two [don't fit together](data-format.md#relation-to-the-grove-study-guide), or the scheduler converts its data. The guide also only allows `http` and `https` URLs for study components, but [the scheduler uses](studies.md#names-and-numbers) `urn:uuid:`. Changing this later creates a new version of every task. Also raised in Grove#83.
- **Q3: Where is the format published?** The proposal is a new, general scheduler guide in [grove-fhir](https://github.com/SchmiedmayerLab/grove-fhir) that the study guide can build on. There is a [draft](https://github.com/SchmiedmayerLab/grove-fhir/pull/129).
- **Q8: How do tasks work that users create themselves?** They aren't part of a set that every device knows. One idea is a task set per task, whose revision increases with every change. In a test with two devices, one added such a task, the other one changed it, and the first one ended it. What is missing is a simple way for an app to read the set and the current revision of a task, which are only in the FHIR resource of an occurrence so far, and a rule for two devices that change the task at the same time.

### Specific to My Heart Counts

- **Q14: Are completions restored that were lost in earlier reinstalls?** The server still has the questionnaire answers and other results, so some of them could be rebuilt.

## To be tested before the format is final

- What the scheduler writes, with the official FHIR validator and the final profiles. With the [draft of the guide](https://github.com/SchmiedmayerLab/grove-fhir/pull/129), 17 resources pass: all kinds of tasks, and tasks that were changed, ended, completed, skipped and undone.
- An import of `GroveScheduler` data of real users. Data that the released version of My Heart Counts has created in the simulator [was imported correctly](migration.md#before-my-heart-counts-can-switch).
- Whether scheduled notifications without a time zone move along when the user travels.
