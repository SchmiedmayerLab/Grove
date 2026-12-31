<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Decision log

This document lists every decision that the maintainer of the scheduler has made about it, in the order in which they were made.
[Decisions and open questions](decisions.md) explains the design and its reasons. This log records what was asked, which options there were, and what was chosen.
For the terms used here, see the [overview](README.md#terms).

How to read it:

- **L** numbers count the entries of this log. They are never reused. **D**, **A**, **Q** and **R** numbers are explained in the [overview](README.md#status-labels).
- "Recommended" marks the option that the author of the design suggested. The choice isn't always the same.
- A dash in "Options" means that nobody asked. The requirement or the idea came from the maintainer.
- An entry that a later one has replaced or narrowed says so. It stays in the log.

Details that aren't in this log were filled in while writing or building. If one still has to be confirmed, it is listed as an [assumption](decisions.md#assumptions).

## 10 December 2026: requirements

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L1** | Storage | – | It has to be exchangeable instead of being tied to SwiftData. Today, a user who reinstalls an app keeps everything on the server but loses the scheduler's state. | [Why a new scheduler](README.md#why-a-new-scheduler), [D6](decisions.md#d6-each-backend-owns-its-storage) |
| **L2** | Several devices | – | All devices of a user show the same state. A task that is completed on one of them is completed on all. | [Why a new scheduler](README.md#why-a-new-scheduler) |
| **L3** | Platforms | – | iOS first, and Android later with the same data. | [Shared and platform-specific parts](README.md#shared-and-platform-specific-parts) |
| **L4** | Kinds of storage | – | In memory and on the device stay possible. Firebase is added, and a custom server that doesn't depend on Firebase. | [Backends](backends.md). The custom server is [planned](backends.md#custom-server-planned). |
| **L5** | Existing users | – | Their data moves from the old scheduler to the new one, once per user. | [Migration](migration.md) |
| **L6** | Compatibility with `GroveScheduler` | – | Neither all of its features nor the same programming interface are needed. | [Comparison with `GroveScheduler`](comparison.md) |
| **L7** | Known problems | – | The redesign should fix them. The first one is that titles of tasks that are created from data are hard to translate. | [Texts and translations](behavior.md#texts-and-translations) |
| **L8** | Old and new scheduler | – | Both exist next to each other for a while, so that an app can try the new one, or parts of it. This started as an idea. | [D14](decisions.md#d14-a-new-module-next-to-the-old-one), L48 |
| **L9** | Format of schedules | – | Types of a platform, such as Apple's `Calendar.RecurrenceRule`, aren't stored any more. The scheduler gets its own format, and the same applies to other types. Whether dates are calculated with its own code or with the platform's calendar was left open. | **Replaced by L13:** the format is FHIR's `Timing`. How dates are calculated was decided in L107. |
| **L10** | The existing Kotlin scheduler | – | It isn't a basis for the design. The new design will probably be ported to Android. | [D14](decisions.md#d14-a-new-module-next-to-the-old-one) |

## 17 December 2026: FHIR

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L11** | Data model | – | The whole scheduler is built on the FHIR R4 resource `Task`. | **Refined by L12 to L14:** `Task` stands for completions, and `ServiceRequest` for definitions. [D2](decisions.md#d2-tasks-are-defined-by-servicerequest-and-task-only-stands-for-completions) |

## 27 December 2026: the model

| | Question or topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L12** | Are open occurrences stored? | – | No. They are created in memory when they're needed. | [R2](README.md#rules-that-must-not-be-broken) |
| **L13** | What has to be FHIR? | Only completions · Every stored record, including definitions | Everything. The scheduler also works with FHIR types internally. | [D1](decisions.md#d1-all-stored-data-is-fhir-r4), [R1](README.md#rules-that-must-not-be-broken) |
| **L14** | How does an app define a task? | A Grove interface that produces the `ServiceRequest` (recommended) · The app builds the `ServiceRequest` itself | The Grove interface. This also settled that definitions are `ServiceRequest`s. | [D2](decisions.md#d2-tasks-are-defined-by-servicerequest-and-task-only-stands-for-completions), refined by L31 |
| **L15** | What is the new scheduler? | – | A FHIR scheduler for iOS, not a new scheduler that also supports FHIR. Keeping the patterns of the old one matters less. | [D1](decisions.md#d1-all-stored-data-is-fhir-r4) |
| **L16** | Which schedules are supported at first? | – | Those of today's scheduler are enough. Later it can be more, maybe everything that `Timing` can express. | [D15](decisions.md#d15-the-common-schedules-of-todays-scheduler-are-enough-at-first), narrowed by L51 |
| **L17** | What do apps and views work with? | – | Small Swift types on top of FHIR. There will still be support for SwiftUI, and views never have to deal with FHIR's many optional fields. | [D13](decisions.md#d13-apps-use-small-grove-types-not-fhir-resources). The user interface isn't built yet. |
| **L18** | What happens to old definitions? | – | They have to stay, because the history needs them. A completion should belong to the version that applied at that time. How versions work was left open. | [D3](decisions.md#d3-every-change-creates-a-new-version), settled by L42 |
| **L19** | Can a server change tasks? | – | Yes. A server has to be able to add or change tasks for a single participant without the app. | [D5](decisions.md#d5-servers-can-add-and-change-tasks-without-the-app), [Servers that write resources](backends.md#servers-that-write-resources) |
| **L20** | Who decides how a definition is updated? | – | Rather the scheduler than the backend. | [Who does what](backends.md#who-does-what) |
| **L21** | Where does the start date of a schedule go? | – | Into an extension of its own, as today's scheduler has a separate start date too. This started as an idea. | [D4](decisions.md#d4-the-start-date-is-separate-from-the-active-period) |
| **L22** | Does a new version keep the old start date, unless the app sets a certain one? | Keep it (recommended) · The app always sets it | Keep it. | [D4](decisions.md#d4-the-start-date-is-separate-from-the-active-period), [The start date](behavior.md#the-start-date) |
| **L23** | Where is the format defined formally? | – | An idea, not a decision: the existing Grove implementation guide for FHIR could contain it. | Open question [Q3](decisions.md#open-questions) |

## 27 December 2026: servers and storage

| | Question or topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L24** | A server has adapted a task for one participant. Does its version survive a later update of the study? | The server's version stays (recommended) · The study's update wins | The server's version stays. | **Narrowed by L25** |
| **L25** | Who wins if a server and an app both change a task? | – | This stays undefined for now. The implementation may let the server win, but nobody should rely on it. | [D5](decisions.md#d5-servers-can-add-and-change-tasks-without-the-app), [What happens to each task](behavior.md#what-happens-to-each-task) |
| **L26** | Does the scheduler keep its own copy of the data, and sync it through a small backend? | Own copy and sync (recommended) · Each backend stores the data | Own copy and sync. The maintainer had doubts about it right away. | **Replaced by L27** |
| **L27** | Does each backend own its storage, with a shared helper for custom servers? | Each backend owns its storage (recommended) · Own copy and sync | Each backend owns its storage. | [D6](decisions.md#d6-each-backend-owns-its-storage) |
| **L28** | What happens to changes that haven't been sent when the user deletes the app? | – | They are lost, and that is accepted. | [Accounts](behavior.md#accounts) |

## 27 December 2026: behavior

| | Question or topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L29** | Does each task store its title in all languages? | All languages (recommended) · Only a key into the app's texts | Neither yet, localization isn't fully decided. Two things are fixed: tasks from data get a dictionary of translations, and an app with a fixed set of tasks should be able to use its string catalog, which is looked up while the app runs. | Both are implemented. The catalog is read when the app registers its tasks, see L80 and [Texts and translations](behavior.md#texts-and-translations) |
| **L30** | Does 9:00 mean 9:00 wherever the user is? | Follow local time (recommended) · A fixed time zone | Follow local time. | [D7](decisions.md#d7-occurrences-follow-local-time), [R6](README.md#rules-that-must-not-be-broken) |
| **L31** | What does the Swift interface return? | – | A small Grove type. The `ServiceRequest` has to be available, but it isn't what apps mainly work with. | [D13](decisions.md#d13-apps-use-small-grove-types-not-fhir-resources) |
| **L32** | Can an app undo a completion in the first version? | Not in the first version (recommended) · Yes | Yes. | [D8](decisions.md#d8-completions-can-be-undone-and-each-one-has-its-own-id), [Undoing a completion](behavior.md#undoing) |
| **L33** | What happens to the result of an undone completion? | Left to the app (recommended) · The scheduler marks it | Left to the app. This has to be written down, so that it can be changed later. | [D9](decisions.md#d9-the-app-decides-what-happens-to-the-result-of-an-undone-completion) |
| **L34** | Is it acceptable that a second device sometimes reminds the user of a finished task? | Yes, at first (recommended) · No, a server push is needed | A server push should be recommended and made attractive, but not required. | **Narrowed by L35** |
| **L35** | Should Grove offer a ready-made cloud function for these pushes? | A ready-made function (recommended) · Only documentation | Neither. The case is ignored for now, because devices can pick up changes when they run in the background. | [D10](decisions.md#d10-reminders-are-scheduled-by-each-device-without-a-server-push), [Refreshing in the background](behavior.md#refreshing-in-the-background) |
| **L36** | Is it enough to migrate completions and start dates, without old versions? | That's enough (recommended) · Import everything | That's enough. | [D11](decisions.md#d11-the-migration-imports-completions-and-start-dates-but-no-old-versions) |
| **L37** | Old versions of tasks | – | A mode that imports everything may be added later. **Narrowed by L93.** | [Possible later changes](decisions.md#possible-later-changes) |
| **L38** | Is the rule for a task that follows another one part of its definition? | Part of the definition (recommended) · The app creates the task | Part of the definition. Apps can still create tasks themselves in special cases. | [D12](decisions.md#d12-relative-schedules-belong-to-the-tasks-definition) |
| **L39** | Does the switch from SwiftData to FHIR need more feedback? | – | No, it is settled. Two other questions wait for an answer in [Grove#83](https://github.com/SchmiedmayerLab/Grove/issues/83): whether a server has to accept a completion first, and how this fits the study guide. | [D1](decisions.md#d1-all-stored-data-is-fhir-r4), open questions [Q1 and Q2](decisions.md#open-questions) |
| **L40** | Where is the design written down? | – | In the repository, as documents that are kept up to date. They should prepare the Android version, protect the rules when someone changes the iOS module, and help people and agents to understand the design. | [Overview](README.md) |
| **L41** | Tasks that depend on another task, and events of an app as triggers | – | Both are needed at some point, but not in the first iteration. The documents have to describe them as planned. Events have to be stored for this. | [D12](decisions.md#d12-relative-schedules-belong-to-the-tasks-definition), [Relative schedules](occurrences.md#relative-schedules), [Recorded events](occurrences.md#recorded-events-planned). **Narrowed by L83** |

## 27 December 2026: confirming the main assumptions

The first draft of these documents contained 20 assumptions. The five most important ones, and one open question, were decided one by one.

| | Question | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L42** | Does every change to a task write a new `ServiceRequest`? | Always a new one (recommended) · Texts are edited in the existing one | Always a new one. | [D3](decisions.md#d3-every-change-creates-a-new-version), [R3](README.md#rules-that-must-not-be-broken) |
| **L43** | Does every completion get its own id? | Its own id (recommended) · One per occurrence | Its own id. | [D8](decisions.md#d8-completions-can-be-undone-and-each-one-has-its-own-id), [R5](README.md#rules-that-must-not-be-broken) |
| **L44** | When does a changed task apply? | From the next day (recommended) · Right away | Right away. "From the next day" has to be noted as a possible later change. | [D16](decisions.md#d16-changes-apply-right-away) |
| **L45** | Do iOS and Android share one revision number per task set? | One shared number (recommended) · One per platform | One shared number. | [D17](decisions.md#d17-one-revision-number-for-all-platforms) |
| **L46** | A study moves a task to another day. Who gets the new day? | Only new participants (recommended) · Everyone | Everyone. "Only new participants" has to be noted as a possible later change. | [D18](decisions.md#d18-when-a-study-moves-a-task-it-moves-for-everyone) |
| **L47** | Does a participant who joins a study again start over? | Start over (recommended) · Continue | Both are supported, and the app decides, for example with an enum. This is a question for the app or for `GroveStudy`, not for the scheduler. | [D19](decisions.md#d19-the-app-decides-what-happens-when-a-participant-joins-a-study-again) |

## 27 December 2026: before the core was built

| | Question | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L48** | What is the new module called? | `GroveFHIRScheduler` (recommended) · `GroveScheduler2` | `GroveFHIRScheduler`. | [D14](decisions.md#d14-a-new-module-next-to-the-old-one) |
| **L49** | A task is due every month on the 31st. What happens in shorter months? | It is due on the last day (recommended) · The month is skipped | It is due on the last day. Skipping has to be noted as a possible later change. | [D20](decisions.md#d20-in-a-short-month-a-task-is-due-on-the-last-day) |
| **L50** | On which day does a week start for "every 2 weeks"? | Always Monday (recommended) · Stored with each task | Always Monday. | [D21](decisions.md#d21-weeks-start-on-monday) |
| **L51** | Can the first iteration leave out rare schedules, such as the third Wednesday of a month? | Leave them out for now (recommended) · Include them | Leave them out for now. | [D15](decisions.md#d15-the-common-schedules-of-todays-scheduler-are-enough-at-first), [Planned schedules](occurrences.md#planned-schedules) |
| **L52** | A task starts on 1 January, but the app registers it on 10 January. What does the user see for the days before? | Nothing (recommended) · Missed occurrences | Nothing. **Narrowed by L91.** | [D24](decisions.md#d24-a-new-task-has-no-occurrences-in-the-past) |
| **L53** | What happens to a second result for an occurrence that is already done? | Both are stored (recommended) · Only the first one | Both are stored. | [D25](decisions.md#d25-a-second-result-is-stored-too) |
| **L54** | How is "ends after 10 times" stored? | As an end date (recommended) · Left out for now | As an end date. Missed occurrences count too. | [D22](decisions.md#d22-ends-after-n-times-is-stored-as-an-end-date) |
| **L55** | If a server closes an occurrence, does `cancelled` mean skipped, and `failed` closed without being done? | Yes, both (recommended) · Only `cancelled` is supported | Yes, both. A completion counts before them. | [D23](decisions.md#d23-a-server-can-close-an-occurrence) |

## 28 December 2026: before Firebase and reminders were built

| | Question | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L56** | What are the two Firestore collections called? | `schedulerServiceRequests` and `schedulerTasks` (recommended) · `ServiceRequest` and `Task` · `groveServiceRequests` and `groveTasks` | `schedulerServiceRequests` and `schedulerTasks`. | [D26](decisions.md#d26-the-firestore-collections-are-called-schedulerservicerequests-and-schedulertasks) |
| **L57** | When is the reminder for a task that takes the whole day and has no time of its own? | At 9:00 (recommended) · At 9:00, and the app can change it | At 9:00, and the app can change it. | [D27](decisions.md#d27-tasks-that-take-the-whole-day-remind-at-900-and-an-app-can-change-this) |
| **L58** | How are reminders grouped? | One group per task (recommended) · One group for all · Each task decides | One group per task. | [D28](decisions.md#d28-reminders-are-grouped-by-task) |
| **L59** | What happens as long as the app hasn't asked for the permission to send notifications? | They are delivered quietly (recommended) · There are no reminders | They are delivered quietly. An app can turn this off. | [D29](decisions.md#d29-reminders-start-quietly) |

## 28 December 2026: before the migration was built

| | Question | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L60** | Which missed tasks do users still see from the time before the update? | Only certain ones (recommended) · All since the start, calculated with the current schedule · None | Only certain ones. They go back to the last time the task's schedule changed, so nothing that the user did shows up as missed. One-time tasks that are still open stay open. | [D30](decisions.md#d30-missed-occurrences-go-back-to-the-last-change-of-a-schedule), [The first day](migration.md#the-first-day) |
| **L61** | Does an old completion that doesn't fit the new schedule exactly count for the same day? | Yes (recommended) · No, it stays separate | Yes. If there are several times on that day, the nearest free one counts. A one-time task that was done also counts if it has moved to another day that is already over. | [D31](decisions.md#d31-an-old-completion-counts-for-the-same-day), [Converting a completion](migration.md#converting-a-completion) |
| **L62** | Who makes sure that the old scheduler doesn't show a moved task or remind about it? | `GroveScheduler` itself, with a small addition (recommended) · Each app | `GroveScheduler` itself. The addition has no effect in apps that don't migrate. | [D32](decisions.md#d32-the-old-scheduler-hides-moved-tasks-itself), [Stopping the old scheduler](migration.md#stopping-the-old-scheduler) |

## 28 December 2026: the Swift API

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L63** | What should the Swift API look like? | – | It has few top-level types: a type that belongs to another one is nested in it. Nothing is public unless an app needs it, and nothing can be changed without a reason. | The [documentation of the module](../../Sources/GroveFHIRScheduler/GroveFHIRScheduler.docc/GroveFHIRScheduler.md) |
| **L64** | Can apps write their own backends? | Only Grove for now (recommended) · Apps too | Only Grove for now. The [custom server](backends.md#custom-server-planned) gets its own helper later. | [Backends](backends.md#who-does-what) |
| **L65** | Does connecting wait until the tasks of the user are there? | – | Yes. The recommendation not to wait for the server was accepted. | [Accounts](behavior.md#accounts) |
| **L66** | Is `updates` of a backend a function or a property? | A function, because every call opens a connection (recommended) · A computed property | A computed property. | [Backends](backends.md#who-does-what) |
| **L67** | What is the backend called that keeps the data in a file? | – | `OnDiskSchedulerBackend` instead of `OnDeviceSchedulerBackend`. L72 went back to the first name. | – |

## 28 December 2026: the user interface

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L68** | What should the views for the new scheduler look like? | – | They are kept simple, and don't have to be the same as those in `GroveSchedulerUI`. The specific aspects are decided later. | [Possible later changes](decisions.md#possible-later-changes) |

## 28 December 2026: the data on the device

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L69** | Should the backend on the device use SQLite instead of a file with lines? | A file for now, and SQLite if another process has to write (recommended) · SQLite from the beginning | SQLite from the beginning. It is ready for later needs, and no app ever has to import an old file. It is built after the user interface. | [Why this form](backends.md#why-this-form) |
| **L70** | Does the backend on the device use SQLite directly? | – | It uses a general store for FHIR resources on top of SQLite, which can be useful for other things too. The store starts with only what the scheduler needs, gives resources back exactly as they were written (until L129), and never merges resources unless that is turned on. This can change later. | [On the device](backends.md#on-the-device) |
| **L71** | Where does the store live, and where does it keep its data? | – | In a target of its own, `GroveFHIRStore`, which isn't a product of the package for now. It supports a file and a database in memory. | [On the device](backends.md#on-the-device) |
| **L72** | Is a separate backend in memory still needed? | – | No. There will be one `OnDeviceSchedulerBackend`, which uses the store and is configured to keep the data on disk or in memory. It replaces `InMemorySchedulerBackend` and `OnDiskSchedulerBackend`. | [On the device](backends.md#on-the-device) |
| **L73** | Which library does the store use for SQLite? | GRDB (recommended) · SQLite.swift | GRDB. Every write is a transaction there, it reports changes within the app, and it has a guide for databases that are shared with extensions. SQLite.swift is only used by one file of the old scheduler. | [On the device](backends.md#on-the-device) |
| **L74** | Does the store work on Linux? | GRDB on Linux too, where SQLite has to be installed (recommended) · Only on Apple platforms | On Linux too, in memory and on disk. Building the scheduler there needs the package `libsqlite3-dev`. The makers of GRDB don't test Linux themselves, but a trial of what the store needs passed there. | [On the device](backends.md#on-the-device) |
| **L75** | What goes in and out of the store? | JSON text, and a helper that decodes it (recommended) | As recommended. Only this gives a resource back exactly as it was written. Replaced by L129. | [On the device](backends.md#on-the-device) |
| **L76** | Do all users share a database? | One database for each user (recommended) | As recommended. | [D33](decisions.md#d33-the-data-on-the-device-is-in-an-sqlite-database) |
| **L77** | How does an app choose where the data is kept? | A parameter `persistence`, as in the old scheduler (recommended) | As recommended. Data in memory lasts as long as the backend. | [On the device](backends.md#on-the-device) |
| **L78** | What happens with a database that can't be read? | It is an error, and never treated as empty (recommended) | As recommended, also for a database from a newer version of the app. | [On the device](backends.md#on-the-device) |
| **L79** | Does the store keep one table with JSON text, or does it get tables for searching now? | One table, and search tables when something needs them (recommended) · Search tables now | One table. Nothing needs to be searched yet. | [Why this form](backends.md#why-this-form) |

## 28 December 2026: texts from the string catalog

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L80** | A text in an app's string catalog changes. Does the app have to increase the revision? | Yes, like for any other change (recommended) · No, the app shows the new text by itself | No. This would be too easy to miss. | [D34](decisions.md#d34-texts-from-a-string-catalog-change-without-a-new-revision) |

## 28 December 2026: the tasks of a study

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L81** | Who stores the days on which a user joined and left a study? | The app (recommended) · Grove, as a FHIR `ResearchSubject` next to the tasks | The app. | [D35](decisions.md#d35-the-app-stores-when-a-user-takes-part-in-a-study) |
| **L82** | A participant installs the app again, or signs in on a second device. Do they get the one-time tasks of the study again? | No, everything continues (recommended) · Yes, every installation starts them again | The app decides, as in L47. | [D19](decisions.md#d19-the-app-decides-what-happens-when-a-participant-joins-a-study-again) |

## 28 December 2026: tasks that follow another task

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L83** | Are tasks that follow another task built now? | Now (recommended) · Later | Now. L41 had left them for later. | [Relative schedules](occurrences.md#relative-schedules) |
| **L84** | A user skips a task that others follow. Do the others still come? | Skipping counts like completing (recommended) · Each task says so itself · Only completed tasks count | Skipping counts. The app gets a way to skip a task. | [D36](decisions.md#d36-every-trigger-leads-to-a-follow-up) |
| **L85** | A task follows another one that the user does several times. How often does it come? | Every time, and unanswered ones stay as missed (recommended) · Every time, but a new one replaces an unanswered one · Each task says whether it is every time or only the first time | Every time. | [D36](decisions.md#d36-every-trigger-leads-to-a-follow-up) |
| **L86** | The old scheduler has deleted some completions, and it isn't known whether the user did or skipped these tasks. How are they imported? | As done, and marked (recommended) · As skipped | Left open by the decision, as long as it makes sense. Done and marked was chosen, because skipping is the exception. | [D37](decisions.md#d37-a-completion-that-the-old-scheduler-has-deleted-is-imported-as-done) |
| **L87** | What comes next: a trial in My Heart Counts, the backend for an own server, or the open assumptions? | The trial | The trial, on a branch of the app that isn't released. | [Before My Heart Counts can switch](migration.md#before-my-heart-counts-can-switch) |
| **L88** | The trial has shown what every app with a study has to write itself: storing when a user takes part, lists of today's, missed and completed tasks, a more flexible tile, and whether the tasks are known yet. Should Grove do this? | Yes, beginning with the first one (recommended) · Another piece first | Left to the app in the first version, which leaves more freedom. It might move into Grove later. **Narrowed by L96.** | [D35](decisions.md#d35-the-app-stores-when-a-user-takes-part-in-a-study), [Possible later changes](decisions.md#possible-later-changes) |

## 29 December 2026: confirming the assumptions

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L89** | A user skips a task before its day. From which day does a follow-up count? | From the planned day (recommended) · From the day of skipping | From the planned day. | [Relative schedules](occurrences.md#relative-schedules) |
| **L90** | A follow-up would be due while the user has a break from the study. What happens? | It comes on the first day back (recommended) · The days are counted again after the break · It is dropped | It comes on the first day back. | [Relative schedules](occurrences.md#relative-schedules) |
| **L91** | Someone joins a study, and their tasks are only set up later. From which day do the tasks count? | 7 days after joining at most (assumption A27) · 1 day at most | From the day of the enrollment as a whole day, whenever they are set up. In an app without a study, a task counts from the day on which it is registered, unless the app says otherwise. | [D38](decisions.md#d38-the-tasks-of-a-study-count-from-the-day-on-which-the-user-has-joined) |
| **L92** | How much does the scheduler itself do for devices that are offline? | – | Nothing special for now. That is up to each backend. A backend has to be able to say that it couldn't load the tasks, so that the app doesn't claim that there are none. | [D40](decisions.md#d40-each-backend-decides-what-works-offline) |
| **L93** | What happens to the data in the old scheduler after it has moved? | – | It is deleted as soon as it is certain that everything has arrived. Several people who share a device aren't supported, so nothing records whose data it is. This narrows L37 and replaces assumption A26. | [D39](decisions.md#d39-the-old-scheduler-deletes-what-has-moved) |
| **L94** | A study adds a task when a user has already taken part for months. From which day does it apply? | From the day on which it is added (recommended) | From the day on which it is added. | [D38](decisions.md#d38-the-tasks-of-a-study-count-from-the-day-on-which-the-user-has-joined) |
| **L95** | What happens to old tasks that haven't moved, and to completions that couldn't be imported? | They stay until the app deletes them (recommended) | They stay. | [D39](decisions.md#d39-the-old-scheduler-deletes-what-has-moved) |
| **L96** | Several properties together say whether the tasks couldn't be loaded. Should the scheduler offer one for this? | Yes (recommended) | Yes. This narrows L88, which left it to the app. | [D40](decisions.md#d40-each-backend-decides-what-works-offline) |
| **L97** | The old scheduler let apps attach any value to a task, which studies use for what happens when the user does it. How does this work now? | It comes from the study component (recommended) | It comes from the study component, and Grove has a function for it. **Narrowed by L99.** | [D41](decisions.md#d41-the-id-of-a-study-task-only-contains-its-schedule) |
| **L98** | The ids of study tasks contain three UUIDs. Is this still needed? | Only the schedule (recommended) · Keep the long ids | Only the schedule, together with the number of the enrollment. | [D41](decisions.md#d41-the-id-of-a-study-task-only-contains-its-schedule) |
| **L99** | Can an app still attach something to a task? | – | Yes, simple pairs of a key and a value, in a FHIR extension. Studies use them for the study, the enrollment and the schedule. **Extended by L112.** | [D42](decisions.md#d42-an-app-can-attach-values-to-a-task) |

The other 12 assumptions were confirmed together, as they were written.

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L100** | What happens after a server has marked an occurrence as failed? | As written (assumption A9, recommended) | No follow-up comes. A server that wants the next one to come marks it as skipped. | [D36](decisions.md#d36-every-trigger-leads-to-a-follow-up) |
| **L101** | What happens to a task at a local time that doesn't exist, or exists twice, because the clocks change? | As written (assumption A13, recommended) | It moves forward by the length of the gap. Of two, the first one counts. | [D46](decisions.md#d46-every-platform-calculates-dates-itself) |
| **L102** | What does the scheduler do with the registered tasks when a user signs out? | As written (assumption A22, recommended) | It forgets them, and the app registers them again after the next sign-in. Nothing is deleted on the server. | [D49](decisions.md#d49-signing-out-makes-the-scheduler-forget-the-task-sets) |
| **L103** | How does the scheduler tell apart the times that a user takes part in a study? | As written (assumption A21, recommended) | They are counted, and the number counts before the revision of the study. | [D48](decisions.md#d48-a-task-set-that-is-resumed-has-a-new-run) |
| **L104** | By which rules does a study become tasks? | As written (assumption A28, recommended) | By those in [Studies](studies.md), on every platform. | [D50](decisions.md#d50-a-study-becomes-the-same-tasks-on-every-platform) |
| **L105** | Are the ids of versions random? | As written (assumption A3, recommended) | No. They are calculated, so that two devices write the same resource. | [D43](decisions.md#d43-the-id-of-a-version-is-calculated) |
| **L106** | Which names does the data format use? | As written (assumption A11, recommended) | Those in [Data format](data-format.md). They can still change until the first app ships with the scheduler. | [D45](decisions.md#d45-the-names-in-the-data-format) |
| **L107** | Do the platforms use their calendar libraries to calculate dates? | As written (assumption A12, recommended) | No. Each one implements the same rules. This answers what L9 left open. | [D46](decisions.md#d46-every-platform-calculates-dates-itself) |
| **L108** | Two devices have different old start dates for the same task. Which one counts? | As written (assumption A14, recommended) | The first one that is stored. A different one is never a change. | [D47](decisions.md#d47-a-start-date-from-the-old-scheduler-is-never-compared) |
| **L109** | Can stored names contain the name of the Swift module? | As written (assumption A19, recommended) | No. | R13, [D45](decisions.md#d45-the-names-in-the-data-format) |
| **L110** | How does a server tell a change that it receives twice from one of a slower device? | As written (assumption A24, recommended) | Every change that ends versions has an id of its own. | [D44](decisions.md#d44-every-change-that-ends-versions-has-an-id) |
| **L111** | Does a completion point to its task with `focus` or with `basedOn`? | As written (assumption A25, recommended) | With `focus`. | [D2](decisions.md#d2-tasks-are-defined-by-servicerequest-and-task-only-stands-for-completions) |

## 29 December 2026: what an app attaches to a task

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L112** | Can an app attach its own types to a task, and have properties for them as in the old scheduler? | – | Yes. The values become `userInfo`, which works like a dictionary, and has properties that a macro creates. | [D42](decisions.md#d42-an-app-can-attach-values-to-a-task) |
| **L113** | How are types stored that aren't simple values? | A new kind of value for raw data · A protocol for everything that can be stored · What their `Codable` code produces (recommended) | What their `Codable` code produces: simple values as FHIR values, everything else as JSON. | [Values of the app](data-format.md#values-of-the-app) |
| **L114** | Is the JSON stored as text, as `base64Binary`, or as nested FHIR extensions? | As text (recommended) · As `base64Binary` · As nested extensions | As text. Nested extensions would be too much work for what they offer. | [Values of the app](data-format.md#values-of-the-app) |

## 29 December 2026: the last small questions

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L115** | Can an app attach its own data to a completion, or a result as a value? | Later, when an app needs it (recommended) · Now, like for tasks. For results: only references (recommended) · Values too | Only references to results. Other data can be added later. | [D51](decisions.md#d51-a-completion-refers-to-its-result) |
| **L116** | What happens to tasks from before the user signs in? | They stay behind (recommended) · The scheduler moves them into the account | The scheduler doesn't care about accounts. The app connects the right backend, and registers nothing before that. | [D52](decisions.md#d52-the-scheduler-knows-backends-but-no-accounts) |
| **L117** | How does an app search and filter tasks? | With its own code (recommended) · With small helpers · With a type for queries | With its own code. | [D53](decisions.md#d53-apps-filter-occurrences-with-their-own-code) |
| **L118** | Which system versions does the new scheduler support? | iOS 18 (recommended) · Older ones too | iOS 18, macOS 15 and watchOS 11. | [D54](decisions.md#d54-the-new-scheduler-needs-ios-18-macos-15-and-watchos-11) |
| **L119** | How does a device choose a translation if none fits exactly? | By the rules of its platform (recommended) · By the same rules everywhere | By the rules of its platform. | [D55](decisions.md#d55-every-platform-chooses-translations-in-its-own-way) |
| **L120** | Does Grove get a backend for a custom server now? | A finished one · A small one for the tests (recommended) | Only a small one for the tests, as a proof of concept. The finished one follows when an app needs it. | [D56](decisions.md#d56-the-backend-for-a-custom-server-waits-for-the-first-app-that-needs-one) |
| **L121** | Is the FHIR guide for the scheduler written before the questions about the study guide are answered? | Draft it now (recommended) · Wait for the answers | Draft it now, in `grove-fhir`. | [Q3](decisions.md#open-questions) |
| **L122** | The draft of the guide has shown that the format of the start extension isn't allowed. Is it changed here right away? | Now · After the guide has been reviewed | Now. | [D57](decisions.md#d57-the-format-follows-the-guide) |
| **L123** | How does an app name a task set? | As a text · With a type of its own (recommended) | With a type of its own. A ready name for the app's own tasks would be good, but not every app has a domain. It now comes from the system of the app's identifiers. | [D58](decisions.md#d58-task-sets-have-a-type-of-their-own) |
| **L124** | `register` sounds as if it added tasks, but it replaces all tasks of a set. What is it called? | `setTasks` (recommended) · Keep `register` | It has to change, and the documentation has to say this very clearly. The final name is `setTasks`. | [D59](decisions.md#d59-the-function-that-takes-all-tasks-is-called-settasks) |
| **L125** | Does an app learn that a schedule of a study was left out by mistake? | It is reported as an issue (recommended) · Only the log says so | It is reported. What is left out on purpose isn't. | [Studies](studies.md#which-schedules-become-tasks) |

## 30 and 31 December 2026: the store on the device

| | Topic | Options | Decision | Where it is now |
|---|---|---|---|---|
| **L126** | Does the backend on the device keep a decoded copy of its database? | Keep it (recommended) · Read everything for every snapshot · Send only changes · Load only the dates that are shown | Keep it, and write down why. | [D60](decisions.md#d60-a-backend-delivers-all-resources-and-the-store-keeps-them-in-memory) |
| **L127** | Can an app pass its own store to the backend on the device? | – | Not yet, but it would be good, also for tests. The copy must not get out of date then. | [If an app passes in its own store](backends.md#if-an-app-passes-in-its-own-store) |
| **L128** | Who keeps the decoded copy up to date? | The backend, next to the store · The store itself, for the types that it is told (recommended) | The store. Two properties that have to be kept in sync are easy to get wrong. | [Why everything is also in memory](backends.md#why-everything-is-also-in-memory) |
| **L129** | What goes in and out of the store? This replaces L75. | JSON · Only the types of FHIRModels (recommended) | Only the types of FHIRModels, so everything in the store is valid FHIR. For now, this means R4. A way to handle resources that can't be decoded can be added later. | [D61](decisions.md#d61-the-store-only-contains-valid-fhir) |
| **L130** | How does somebody tell the store what to keep in memory? | A function that decodes the resources · `cacheInMemory(_:)` for all resources of a type (recommended) · The same with a filter | `cacheInMemory(_:)`, and not `keepInMemory`, because the resources are also stored. There is no filter. | [Why everything is also in memory](backends.md#why-everything-is-also-in-memory) |

## Left open on purpose

| Topic | State |
|---|---|
| A server and an app both change a task | Undefined (L25). |
| The result of an undone completion | Left to the app (L33). |
| Joining a study again, or installing the app again | Left to the app (L47, L82). |
| Whether a server has to accept a completion, and how the format fits the study guide | Waits for an answer in [Grove#83](https://github.com/SchmiedmayerLab/Grove/issues/83) (L39). |

## Possible later changes

The maintainer said that these may change or be added later. The reasons are in [Decisions and open questions](decisions.md#possible-later-changes).

- More schedules, maybe everything that `Timing` can express (L16), and the rare ones (L51).
- Another rule for tasks that a server and an app both change (L25).
- The scheduler does something with the result of an undone completion (L33).
- Servers send a push after a completion (L34, L35).
- The migration imports everything (L37), for users whose tasks haven't moved yet (L93).
- Events of an app as triggers, and repeating follow-ups (L41, L83).
- An app passes its own store to the backend on the device (L127).
- Only the dates that are shown are loaded (L126).
- Changes apply from the next day (L44).
- A study moves a task only for new participants (L46).
- Months without the wanted day are skipped (L49).
