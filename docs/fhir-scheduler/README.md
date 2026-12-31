<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# FHIR scheduler

> [!IMPORTANT]
> The new scheduler is being built in the module [`GroveFHIRScheduler`](../../Sources/GroveFHIRScheduler/GroveFHIRScheduler.docc/GroveFHIRScheduler.md) and shouldn't be used in released apps yet. The format of the stored data can still change, see [What is implemented](#what-is-implemented) and [To be tested before the format is final](decisions.md#to-be-tested-before-the-format-is-final).
> The scheduler that ships today is [`GroveScheduler`](../../Sources/GroveScheduler/GroveScheduler.docc/GroveScheduler.md).

These documents describe the scheduler that will replace `GroveScheduler`.
They are the reference for three groups of readers:

- people and agents who work on the Swift implementation and must not break its rules by accident,
- whoever builds the Android version, which has to read and write the same data, and
- anyone who wants to understand why the scheduler works the way it does.

They are living documents: a change to the scheduler's behavior or data changes them in the same pull request.
See [Keeping these documents up to date](#keeping-these-documents-up-to-date).

## Why a new scheduler

`GroveScheduler` stores its state in a SwiftData database on the device.
A user who deletes and reinstalls an app keeps everything the server has, but loses the scheduler's state.
A second device never learns what the first one did, and an Android app cannot read the data at all.

The new scheduler fixes this with three changes:

1. **All stored data is FHIR R4.** Swift, Kotlin and servers read the same resources.
2. **Storage is exchangeable.** The same scheduler runs in memory, on the device, on Firebase or on a custom server.
3. **Several devices can share one state.** They all calculate the same tasks from the same resources.

## How it works

| Concept | FHIR resource | Stored? |
|---|---|---|
| A task and its schedule | `ServiceRequest` with a `Timing` | yes, one resource per version |
| An open occurrence of a task | none | no, calculated when needed |
| A completed occurrence | `Task` with status `completed` | yes, one resource per completion |
| A skipped occurrence | `Task` with status `cancelled` | yes |

For example, "measure your blood pressure every other Monday at 9:00" is one `ServiceRequest`.
The scheduler calculates that there is an occurrence on 4 January 2027 at 9:00.
When the user completes it, the scheduler stores one `Task` that points to the `ServiceRequest` and names that date and time.
If the wording changes later, a second `ServiceRequest` replaces the first one, and the first one stays for the history.

## What is implemented

| Part | State |
|---|---|
| Reading and writing the [data format](data-format.md), and calculating [occurrences](occurrences.md) | implemented |
| [Registering](behavior.md#registering-tasks), changing, removing, [ending and resuming](behavior.md#ending-and-resuming-a-task-set) tasks | implemented |
| [Completing](behavior.md#completing-an-occurrence), [skipping](behavior.md#skipping-an-occurrence) and [undoing](behavior.md#undoing) | implemented |
| [Tasks that follow another task](occurrences.md#relative-schedules) | implemented for tasks that are due once after each time |
| Backend [on the device](backends.md#on-the-device), on disk or in memory | implemented, on top of the store in `GroveFHIRStore` |
| [Firebase backend](backends.md#firebase) with its security rules | implemented in `GroveFirebaseFHIRScheduler`, and tested with the Firestore emulator and a real Firebase project |
| [Backend for a custom server](backends.md#custom-server-planned) | planned. The tests have a small one, together with a small server. |
| [Reminders](behavior.md#reminders) and refreshing in the background | implemented for iOS, and tried on an iPhone, where [the refresh came late](behavior.md#refreshing-in-the-background). On macOS and watchOS, there are reminders, but no refresh in the background. |
| Texts from an app's [string catalog](behavior.md#texts-from-a-string-catalog) | implemented |
| [Migration](migration.md) from `GroveScheduler` | implemented in `GroveSchedulerMigration`, and tested with the old scheduler's own database |
| User interface | A list for one day and a tile for one task, in `GroveFHIRSchedulerUI`. Apps [build the rest themselves](decisions.md#possible-later-changes) in the first version. |
| [The tasks of a study](studies.md) | implemented in `GroveFHIRStudy`. `GroveStudy` itself still uses the old scheduler, and both can be used together. |

## Documents

| Document | Answers |
|---|---|
| [Data format](data-format.md) | Which resources and fields are stored, and which fields may ever change? |
| [Schedules and occurrences](occurrences.md) | Which schedules are supported, and how are occurrences calculated from them? |
| [Behavior](behavior.md) | What happens when an app registers, completes or undoes a task? How do reminders, texts and accounts work? |
| [Studies](studies.md) | Which tasks does a study have, and what do all platforms have to do in the same way? |
| [Backends](backends.md) | What must a storage backend do, and what may it leave out? |
| [Migration](migration.md) | How does data move over from `GroveScheduler`? |
| [Comparison with `GroveScheduler`](comparison.md) | What can both do, and what is gone, different or new? |
| [Decisions and open questions](decisions.md) | Why was it designed this way, what was rejected, and what is still undecided? |
| [Decision log](decision-log.md) | Who was asked what, when, and what was chosen? |

## Terms

| Term | Meaning |
|---|---|
| **Task** | Something the user should do, once or repeatedly, such as "measure your blood pressure". It keeps its identity when its wording or schedule changes. Written as `Task` in code font, the word means the FHIR resource, which says what happened to an occurrence. |
| **Task identifier** | The system and value that identify a task across all its versions and all devices. |
| **Version** | One `ServiceRequest`. A task has a first version, and another one for every change. |
| **Active period** | The dates on which a version applies, stored in `boundsPeriod`. This is not the same as the status `active`, see [Status of a version](data-format.md#status-of-a-version). |
| **Start date** | The date from which a schedule counts, for example for "every 2 weeks". It is usually the same in all versions of a task. |
| **Occurrence** | One date, or one date and time, on which a task is due. |
| **Completion** | A stored `Task` with the status `completed`. A `Task` can also say that an occurrence was skipped or that a completion was undone. |
| **Task set** | The tasks that one part of an app registers together, for example all tasks of a study. An app can have several. |
| **Revision** | A whole number that an app increases whenever something in its task set changes. |
| **Run** | A number that counts how often a task set was started. It is 1, unless the set was ended and started again. |
| **Registration mark** | The note on a version that says which task set, in which run and revision, wrote it. |
| **Trigger** | Something that happened and that makes a task due. For now, this is another task that was done or skipped. |
| **Follow-up** | A task that is due a number of days after a trigger. |
| **Recorded event** | A stored note that something happened, which can be a trigger. Planned. |
| **Study component** | One part of a study that a participant gets as a task, such as a questionnaire or a walking test. |
| **Enrollment** | The time from the day on which a participant joins a study until they start over. It can have breaks, see [When a user takes part](studies.md#when-a-user-takes-part). |
| **Activation** | In study definitions, the day on which the study was set up on a device. The new scheduler treats it like the enrollment. |

## Rules that must not be broken

Data written by one app version is read by other versions, by other platforms and by servers, for years.
Breaking one of these rules damages data that is already stored, or makes devices disagree.
Refer to them by number in code comments and reviews.

| | Rule | What goes wrong otherwise |
|---|---|---|
| **R1** | Everything the scheduler stores is a FHIR R4 resource. There is no second, private model. | Android and servers can't read the data. |
| **R2** | Open occurrences are never stored. | Stored ones go out of date when a schedule changes or time passes. |
| **R3** | The content of a `ServiceRequest` never changes after it was written. A change creates a new version. Only [the fields that end a version](data-format.md#what-may-change-after-writing) may change, and only once. | The history shows tasks the user never saw. |
| **R4** | A stored `Task` never changes either, except that its status can become `entered-in-error`, with a new `lastModified`. It never changes back. | Two devices that sync in a different order end up with different states. |
| **R5** | Every completion is a `Task` with its own id. An occurrence is done if at least one of them is `completed`. | A completion that was made offline gets lost. |
| **R6** | An occurrence is identified by the task identifier plus the local date and the local time, if it has one. Never by a point in time, a time zone or a version's id. | Completed tasks show as open again after travelling or after an update. |
| **R7** | No change to a task deletes or hides a completion. | Users and studies lose data. |
| **R8** | The state is calculated from the stored resources, the current date and time, and the device's time zone only. Not from local notes about earlier runs, the device's language or its calendar settings. The only exception are [texts from a string catalog](behavior.md#texts-from-a-string-catalog). | Devices with the same data show different tasks. |
| **R9** | Dates are calculated exactly as described in [Schedules and occurrences](occurrences.md), whatever a platform's calendar library would return. | iOS and Android disagree about "every month on the 31st". |
| **R10** | A resource that the scheduler doesn't support is reported and left untouched. It is never skipped silently, guessed at, rewritten or deleted. | An older app misreads or destroys what a newer app or a server wrote. |
| **R11** | Tasks are registered only after the backend has caught up with the server. | An app that was just reinstalled treats an existing user as a new one. |
| **R12** | `Task.executionPeriod.end` keeps the UTC offset it was written with, and its exact text. | The local date on which something was done or skipped is lost, and [relative schedules](occurrences.md#relative-schedules) need it. |
| **R13** | No stored name contains the name of the Swift module. | Renaming the module needs a data migration. |

## Shared and platform-specific parts

| Same on every platform | Decided by each platform |
|---|---|
| all stored resources and their fields | names and shape of the programming interface |
| calculating occurrences, versions and states | how the user interface learns about changes |
| what registering, completing, skipping and undoing writes, except where it's [not guaranteed](behavior.md#what-happens-to-each-task) | how reminders are delivered, and how many at a time. The time for tasks that take the whole day has to be the same. |
| what a backend has to guarantee | which backends exist |
| | which of the stored translations is shown, see [Texts and translations](behavior.md#texts-and-translations), and how fixed texts are looked up in the app |

The Swift code in these documents shows the intent. Where a part is implemented, the module's own documentation is authoritative.

## Status labels

- **Planned** marks something that is part of the design, but not of the first iteration. The first iteration has to recognize it in stored data and report it as unsupported (R10).
- **Assumption** marks a detail that was filled in while writing, and that nobody has confirmed yet. All of them are numbered and listed in [Decisions and open questions](decisions.md#assumptions). There are none at the moment.
- Everything else is decided.

Numbers refer to these lists: **R** are the rules above, **B** the [guarantees of a backend](backends.md#what-every-backend-guarantees), and **D**, **A** and **Q** the [decisions, assumptions and open questions](decisions.md). **L** are the entries of the [decision log](decision-log.md).

There is a [draft](https://github.com/SchmiedmayerLab/grove-fhir/pull/129) of a FHIR implementation guide for the format. Where it will be published is an open question ([Q3](decisions.md#open-questions)).
Until it is published somewhere, all extension and code system URLs in these documents are proposals.
After that, the published format is authoritative, and these documents explain it.

## Keeping these documents up to date

1. **Change the documents and the code in the same pull request.** This applies to the data format, the calculation of occurrences, the backend guarantees and all rules above.
2. **Don't reuse or renumber rules and decisions.** Mark an outdated one as replaced and link to its successor.
3. **Record why.** A new decision gets an entry in [Decisions and open questions](decisions.md) with the reason and the rejected alternatives. Every decision of the maintainer also gets a row in the [decision log](decision-log.md), with the question and all options.
4. **Ask whether data already exists.** Until the first app ships with this scheduler, the format can change freely. After that, a change must keep every stored resource readable.
5. **Update the "planned" and "not implemented" notes** when something gets built.
