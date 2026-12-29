# ``GroveFHIRStudy``

<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

Turns a study into tasks of the FHIR scheduler, in the same way on all devices of a user.

> Important: Don't use this module in an app that is released yet, because the format of the stored data can still change.

## Overview

A [`StudyBundle`](../../GroveStudyDefinition/GroveStudyDefinition.docc/GroveStudyDefinition.md) says what participants have to do and when. This module registers these tasks with [`FHIRScheduler`](../../GroveFHIRScheduler/GroveFHIRScheduler.docc/GroveFHIRScheduler.md), which shares them between the devices of a user.

### Remember when the user takes part

``StudyParticipation`` contains the days on which a user has joined and left the study. Your app stores it once per user, because all of their devices need the same one:

```swift
// The user has finished joining.
var participation = StudyParticipation(joinedOn: LocalDate(.now))

// The user leaves.
participation.leave(on: LocalDate(.now))

// The user joins again, and gets new tasks that count from today.
participation.rejoin(on: LocalDate(.now), .startOver)
```

When the user installs your app again or uses another device, load the participation from your server. If you don't change it, everything continues. If you want them to start from the beginning, call ``StudyParticipation/rejoin(on:_:)`` with ``StudyParticipation/RejoinBehavior/startOver``. This applies to all of their devices.

### Register the tasks

Register the study whenever the app starts, right after the user has joined, and whenever the study or the participation has changed. Do this also when the user has left the study, because this is what ends the tasks:

```swift
try await scheduler.connect(to: backend)
try await scheduler.register(study, for: participation)
```

If your app has used `StudyManager` before, call `register(_:for:)` of `SchedulerMigration` in the same way instead. What the user has done before then stays done. You can keep `StudyManager`, for example because it collects health data. When the user leaves the study, call its `unenroll(from:)` too.

The tasks count from the day on which the user has joined, also if a device registers them later. A task that the study gets later applies from the day on which it is added.

This includes tasks that start when the user has done something else, such as a walk test 14 days after the last one. If the user can't do a task, call `FHIRScheduler.skip(_:reason:)`, so that the next one still comes. The log says if a schedule is left out, for example because its component has no title.

### Show the tasks

The tasks appear in the scheduler like all others. The study says what the user has to do for one of them:

```swift
switch study.studyDefinition.component(for: occurrence, in: participation) {
case .questionnaire(let component):
    // Ask the questions.
case .informational(let component):
    // Show the article.
case .timedWalkingTest(let component):
    // Start the test.
case .customActiveTask(let component):
    // Start the active task.
case .healthDataCollection, nil:
    // There is nothing to do.
}
```

`StudyManager` stored this with each task, as `studyScheduledTaskAction`. The new scheduler doesn't store it, so it always comes from the current version of the study.

If there is no component, the user can't do the task on this device, because the study doesn't have it any more, because it belongs to an earlier enrollment, or because another device already has a newer version of the study. Don't show such an occurrence if it is still open.

This only applies to the tasks of the study. For all others, such as your app's own ones, ``StudyTaskOrigin`` is `nil`, and you can show them as usual. If your app has several studies, ask each of them.

The rules by which a study becomes tasks are described in the design document `docs/fhir-scheduler/studies.md` in the Grove repository. Read it before you change this module, because other platforms have to get the same tasks.

## Topics

### Taking part in a study

- ``StudyParticipation``
- ``StudyParticipation/Period``
- ``StudyParticipation/RejoinBehavior``
- ``StudyParticipation/InvalidPeriods``

### Tasks of a study

- ``StudyTaskOrigin``
