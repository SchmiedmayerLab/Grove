# ``GroveFirebaseFHIRScheduler``

<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

Shares the tasks of the FHIR scheduler between all devices of a user, with Cloud Firestore.

## Overview

`GroveFHIRScheduler` stores tasks and completions as FHIR resources in a backend. This module contains the backend for apps that use Firebase.
If the user signs in on another device, or reinstalls the app, all tasks and completions are there again. Everything also works offline.

### Connect the scheduler when the user signs in

Add a `FHIRScheduler` without a backend to the configuration of your app. When a user signs in, connect it to their document, and register the tasks. Do the same when the app starts and the user is still signed in. Every user has their own document, such as `users/<user id>`.

```swift
import FirebaseFirestore
import GroveFHIRScheduler
import GroveFirebaseFHIRScheduler

@MainActor
func userDidSignIn(userID: String, scheduler: FHIRScheduler) async throws {
    let user = Firestore.firestore().collection("users").document(userID)
    try await scheduler.connect(to: FirestoreSchedulerBackend(user: user))
    try await scheduler.setTasks(
        [TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .daily(at: "09:00"), reminder: .atStart)],
        of: .main,
        revision: 1
    )
}
```

Call `disconnect()` on the scheduler when the user signs out, before you sign them out of Firebase. Also call it if nobody is signed in when the app starts.

- Important: Don't clear Firestore's local cache when a user signs out. It contains all changes that weren't sent yet, also those of other parts of the app. Don't call `Firestore.terminate()` either while a call of the scheduler is still running, because this would stop the app.
    Firestore keeps the changes of different users apart by itself.

### Protect the data on the server

The backend needs the <doc:Security-Rules>. Without them, a device that was offline can overwrite what another device has done in the meantime.

### Costs

Firestore charges for every document that the server sends. A device gets all of a user's documents when it connects for the first time, or if it wasn't connected for
more than 30 minutes. In between, it only gets the documents that have changed.

## Topics

### Backend

- ``FirestoreSchedulerBackend``

### Server

- <doc:Security-Rules>
