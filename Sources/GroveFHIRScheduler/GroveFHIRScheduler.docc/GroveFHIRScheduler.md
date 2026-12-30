# ``GroveFHIRScheduler``

<!--
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#
-->

Schedule tasks for a user, record when they were done, and share both between their devices as FHIR resources.

> Important: Don't use this module in an app that is released yet, because the format of the stored data can still change.

## Overview

A ``FHIRScheduler`` shows the tasks of one user. Add it to the configuration of your app:

```swift
import Grove
import GroveFHIRScheduler

class ExampleDelegate: GroveAppDelegate {
    override var configuration: Configuration {
        Configuration {
            FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", backend: OnDeviceSchedulerBackend())
        }
    }
}
```

Describe the tasks with ``TaskDefinition``, and set all of them whenever the app starts:

```swift
let bloodPressure = TaskDefinition(
    id: "bp",
    title: TaskDefinition.Text(localized: "Measure your blood pressure"),
    schedule: .weekly(every: 2, on: .monday, at: "09:00", lasting: .seconds(1800)),
    completionPolicy: .sameDay
)

try await scheduler.setTasks([bloodPressure], of: .main, revision: 1)
```

> Important: ``FHIRScheduler/setTasks(_:of:revision:run:)`` always replaces the whole list. To add a task, pass it together with all others, and increase the revision. A task that is missing from the list ends.

The title comes from the string catalog of your app, in all its languages. A text from somewhere else, for example from a server, brings its translations along, see ``TaskDefinition/Text``.

The scheduler calculates when the tasks are due. The view `TaskList` in the module `GroveFHIRSchedulerUI` shows them. You can also build your own: a SwiftUI view that asks for the occurrences updates when a task or a completion changes, also if that happened on another device:

```swift
struct MyTasksView: View {
    @Environment(FHIRScheduler.self) private var scheduler
    @State private var errorMessage: String?
    let date: LocalDate

    var body: some View {
        List(scheduler.occurrences(on: date)) { occurrence in
            Button(occurrence.title.localized()) {
                complete(occurrence)
            }
            .disabled(occurrence.state == .done || !occurrence.completionPolicy.allowsCompletion(of: occurrence))
        }
        if let errorMessage {
            Text(errorMessage)
        }
    }

    private func complete(_ occurrence: TaskOccurrence) {
        Task {
            do {
                try await scheduler.complete(occurrence)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
```

To link a result, such as the answers to a questionnaire, pass a FHIR reference as `result`. Import only this type with `import class ModelsR4.Reference`, because FHIR also has types called `Task` and `Observation`.

If the user can't do a task or doesn't want to, call ``FHIRScheduler/skip(_:reason:)``. The occurrence isn't open any more, and they aren't reminded of it.

### Tasks that follow other tasks

A task that is due once can start a number of days after another one was done or skipped. It is then due every time that this happens:

```swift
let survey = TaskDefinition(
    id: "survey",
    title: TaskDefinition.Text(localized: "How was your walk?"),
    schedule: .once(at: "09:00", starting: .after("walking-test", days: 1))
)
```

A task can also follow itself. This one is due 5 days after the first ECG, and then 5 days after each other one:

```swift
schedule: .once(at: "12:00", starting: .after([
    TaskSchedule.Trigger(task: "first-ecg", days: 5),
    TaskSchedule.Trigger(task: "ecg", days: 5)
]))
```

Use the completion policy ``TaskDefinition/CompletionPolicy/afterStart`` or ``TaskDefinition/CompletionPolicy/anytime`` for such a task. With the others, a missed day ends it, unless the user skips that occurrence.

### Changing tasks

Increase the revision whenever something in the set changes. The scheduler ends the stored version of a changed task and stores a new one, so that a completion always shows what the user saw at that time. Tasks that aren't part of the set any more end. Changes apply from the beginning of the current day.

You don't have to increase it if you only correct a text or a translation in your string catalog, see ``TaskDefinition/Text/init(localized:)``.

All devices that register the same revision have to pass the same tasks, whatever their language and their platform are. An older app that isn't updated yet recognizes a newer revision and changes nothing. If a task has changed but the revision hasn't, the change is ignored, and it is in ``FHIRScheduler/issues``.

### Attaching information

A task can have information that only your app understands, for example what it does when the user starts the task. Declare a property for it, with any type that is `Codable`:

```swift
extension TaskDefinition.UserInfo {
    @UserInfoEntry var device: Device?
    @UserInfoEntry var attempts: Int = 3
}

let task = TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .daily(), userInfo: .init { $0.device = .cuff })

let device = occurrence.version?.userInfo.device
```

It is a part of the task, so a change needs a new revision. ``TaskDefinition/UserInfo-swift.struct`` explains how the values are stored, and which ones other platforms and servers can read.

### Studies

The module `GroveFHIRStudy` registers the tasks of a study, so that they are the same on all devices and platforms.

### Local time

Tasks are due at local dates and times, which ``LocalDate`` and ``LocalTime`` represent. A task at 9:00 is due at 9:00 wherever the user is, and a completed occurrence stays completed when they travel.

The scheduler doesn't tell the app that a new day has begun. A view that shows today has to pass the new date when the app gets `NSCalendarDayChanged` or `NSSystemTimeZoneDidChange`. The same applies to ``TaskOccurrence/isMissed(at:in:)`` and ``TaskDefinition/CompletionPolicy/allowsCompletion(of:at:in:)``, which depend on the current time.

### Reminders

A task with a ``TaskDefinition/reminder`` reminds the user of every open occurrence. This needs no other code. Until the user has decided about notifications, reminders arrive quietly in the notification center. Ask for the permission when it makes sense in your app. ``TaskReminders`` explains why the authorization status isn't `notDetermined` any more then.

The settings, single exceptions, the refresh in the background and what happens when the user taps a reminder are described in ``TaskReminders``.

### Where the data is stored

A ``FHIRScheduler/Backend`` stores the data of one user. ``OnDeviceSchedulerBackend`` keeps it in a database on the device, or in memory for tests and previews. For Firebase, there is `FirestoreSchedulerBackend` in the module `GroveFirebaseFHIRScheduler`. An app with accounts creates the scheduler without a backend:

- When a user signs in, and when the app starts with a user who is still signed in, it calls ``FHIRScheduler/connect(to:)`` and then registers the tasks. The tasks of the user are there when it returns. If they sign out in the meantime, it throws an error, so that the app doesn't register their tasks for the next user.
- When the user signs out, it calls ``FHIRScheduler/disconnect()``. The scheduler then forgets which tasks were registered, because they can belong to the user.
- If nobody is signed in when the app starts, it calls ``FHIRScheduler/disconnect()`` too, so that no reminders are left.

``FHIRScheduler/loadingState-swift.property`` tells whether an empty list means that there is nothing to do. A device that is offline and has no data yet doesn't know the user's tasks, so an app with its own list has to show something else then. `TaskList` in the module `GroveFHIRSchedulerUI` does this already.

On Linux, building this module needs the SQLite of the system, for example from the package `libsqlite3-dev`.

Everything is stored as FHIR R4: a `ServiceRequest` for every version of a task, and a `Task` for everything that the user has done or skipped. The format, the calculation of occurrences and the reasons behind them are described in the design documents in the directory `docs/fhir-scheduler` of the Grove repository. Read them before you change this module, because data that is already stored has to stay readable, and other platforms have to get the same results.

## Topics

### Scheduling

- ``FHIRScheduler``
- ``FHIRScheduler/LoadingState-swift.enum``
- ``FHIRScheduler/Issue``
- ``FHIRScheduler/Issue/UnsupportedResource``

### Defining tasks

- ``TaskDefinition``
- ``TaskDefinition/Text``
- ``TaskDefinition/Category``
- ``TaskDefinition/UserInfo-swift.struct``
- ``UserInfoEntry(key:)``
- ``TaskDefinition/Value``
- ``TaskSchedule``
- ``TaskDefinition/CompletionPolicy``
- ``FHIRScheduler/InvalidTaskSet``

### Showing tasks

- ``TaskOccurrence``
- ``TaskOccurrence/Completion``
- ``TaskVersion``
- ``TaskIdentifier``

### Reminding the user

- ``TaskDefinition/Reminder``
- ``TaskReminders``
- ``TaskRemindersConstraint``

### Dates and times

- ``LocalDate``
- ``LocalTime``

### Storing data

- ``FHIRScheduler/Backend``
- ``OnDeviceSchedulerBackend``
- ``FHIRScheduler/Snapshot``
- ``FHIRScheduler/Change``
- ``FHIRScheduler/BackendUpdate``
- ``FHIRScheduler/TaskSetRevision``
