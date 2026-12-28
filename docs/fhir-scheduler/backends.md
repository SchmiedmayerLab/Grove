<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Backends

A backend stores the scheduler's resources for one user and tells the scheduler when they change.
This document defines what every backend has to do, so that the scheduler behaves the same with all of them.
For the terms used here, see the [overview](README.md#terms).

## Who does what

| The scheduler | The backend |
|---|---|
| keeps the current resources in memory | keeps them permanently |
| calculates occurrences and states | doesn't know what an occurrence is |
| decides what to write | writes it, now or as soon as it can |
| knows nothing about networks or accounts | handles offline use, retries and the connection |

The interface is small on purpose. All of these types are nested in `FHIRScheduler`:

```swift
protocol Backend: Sendable {
    /// The exact text for `subject.reference` of this user.
    var subject: String { get }

    /// Connects to the stored data. Sends a snapshot at the beginning, and another one after every change and when a lost
    /// connection comes back. Every caller gets a stream of their own. The connection closes when the iteration ends.
    var updates: AsyncStream<BackendUpdate> { get }

    /// Stores changes that belong together. Returns when they can no longer get lost on this device,
    /// also if they turn out to have no effect. The returned snapshot contains them.
    func save(_ changes: [Change]) async throws -> Snapshot

    /// Asks the server for everything it has now, and returns a snapshot that contains it.
    /// Throws if the server can't be reached.
    func catchUp() async throws -> Snapshot
}

enum BackendUpdate: Sendable {
    case snapshot(Snapshot)
    /// A call to `save` had no effect. It is sent before the snapshot that shows what is really stored.
    case refused([Change], reason: String)
    /// The connection was lost, and the backend can't restore it by itself. The stream stays open.
    case disconnected(reason: String)
}

struct Snapshot: Sendable {
    /// Increases with every snapshot, so that the scheduler can tell which one is newer.
    let generation: Int
    let serviceRequests: [ServiceRequest]
    let tasks: [ModelsR4.Task]
    /// Stored resources that couldn't be decoded, as JSON and with the reason.
    let undecodable: [UndecodableResource]
    /// Whether the backend has received everything that the server had when it connected.
    /// Stays true until the backend is closed, also when the connection is lost.
    let isCaughtUp: Bool
    /// Resources with changes that the server hasn't confirmed yet, as `ServiceRequest/<id>` or `Task/<id>`.
    let unconfirmed: Set<String>
}

enum Change: Sendable {
    case create(ServiceRequest)
    case end(serviceRequest: String, lastDay: LocalDate, revision: TaskSetRevision, change: String)
    case void(serviceRequest: String, revision: TaskSetRevision, change: String)
    case complete(ModelsR4.Task)
    case undo(task: String, at: DateTime)
}
```

| Change | Meaning in the [data format](data-format.md#what-may-change-after-writing) |
|---|---|
| `create` | A new `ServiceRequest` is stored. |
| `end` | A version becomes `revoked` with this last day, and `grove-scheduler-ended-by` is added. |
| `void` | A version becomes `entered-in-error`, and `grove-scheduler-ended-by` is added. |
| `complete` | A new `Task` with the status `completed` is stored. |
| `undo` | A completion becomes `entered-in-error`, with this `lastModified`. |

There is no general "update" or "delete". `TaskSetRevision` is a task set with its run and, unless the whole run was ended, its revision. `ServiceRequest`, `Task` and `DateTime` are types from FHIRModels, the library that Grove uses for FHIR in Swift.
A backend belongs to one scheduler. Several devices share their state through the server that their backends use.

Only Grove can implement a backend for now ([L64](decision-log.md)). An app can use every backend, but it can't create a snapshot. A backend from outside would also need the code that decodes and changes stored resources, and the tests that check the guarantees below. Both are internal.

Deleting all data of a user isn't part of the interface. With a server, the server does it. The backend on the device offers its own function for it.

The planned [recorded events](occurrences.md#recorded-events) will be a third list in the snapshot and additional kinds of changes.

### After a lost connection

A backend restores a lost connection by itself if it can, and then sends a snapshot (B7). If it can't, for example because the server doesn't let the user read the data any more, it reports `disconnected`.
What it has sent before stays valid, and the stream stays open. The next call to `catchUp` or `save` connects again.

The scheduler keeps showing what it has. It calls `catchUp` after a while, and waits longer after every failure.

## What every backend guarantees

| | Guarantee |
|---|---|
| **B1** | **Nothing is lost on the device.** When `save` returns without an error, the changes survive a restart of the app. The in-memory backend is the exception. |
| **B2** | **Own changes are visible at once.** When `save` returns, the latest snapshot contains the changes, also when offline. |
| **B3** | **Catching up is reported honestly.** `isCaughtUp` is only `true`, and `catchUp` only returns, after the server has answered. Data from a local cache is never enough. A backend without a server is always caught up. |
| **B4** | **Creating never overwrites.** If a resource with the same id exists, the stored one stays. This is what lets two devices register the same revision (see [Ids](data-format.md#ids)). |
| **B5** | **A status changes only once.** `end` and `void` only have an effect on an `active` version, and `undo` only on a `completed` `Task`. Later changes have no effect at all, so they don't change the last day either. |
| **B6** | **Resources stay complete.** Fields and extensions that the backend or the scheduler doesn't know survive every write. Date and time values keep their exact text, including the UTC offset (R12). Numbers keep their value. |
| **B7** | **Everything arrives.** A resource that another device or a server has stored eventually appears in a snapshot, in any order. When a lost connection comes back, the backend sends a snapshot even if nothing has changed, because task sets can be waiting for it. |
| **B8** | **Users are separated.** A backend belongs to one user. A write that was started for one user never ends up with another one. |
| **B9** | **One call to `save` is one unit.** Its changes are stored together or not at all, on the device and on the server. If one of them has no effect because of B4 or B5, none of them has. |

**B9 protects a task from disappearing.** If only the end of the old version were stored, but not the new version, the task would be gone on all devices.
The scheduler therefore passes the ends of all old versions and the new version in one call. Everything else is passed on its own, one resource at a time, so that one change can't block another.
The only exception is the [migration](migration.md#steps), which passes up to 100 completions in one call.

**B6 can't be met by decoding and encoding.** FHIRModels drops fields that it doesn't know. To end a version or undo a completion, a backend changes only the listed fields in the stored JSON.

**A backend has to check the stored JSON when it reads it,** because some mistakes can't be seen any more after decoding: unknown fields in a schedule, and [URIs](data-format.md#uris) that need escaping. Such a resource is `undecodable`. All backends in Grove share this check. Backends outside of Grove can't use it yet; it becomes public together with the [helper for custom servers](#custom-server-planned).

**Calls without an effect.** A call can have no effect because another device was faster, or because the server refuses it.
The backend reports every such call as `refused`, with its changes and the reason. The next snapshot shows what is really stored.
It first has to know this itself: the change of another device that was faster can arrive after the refusal, and until then it looks as if nothing was stored.
Until the backend has reported the refusal, its snapshots still contain the changes and list them as `unconfirmed`. Otherwise, the user would see that a completion was taken back before the app knows why.

- **If the call came from [registering](behavior.md#before-anything-is-written) or from [ending a task set](behavior.md#ending-and-resuming-a-task-set),** the scheduler does this again, but not endlessly. It can only do so if the app has asked for it since it was started, which is why an app registers and ends its task sets at every start. This also covers a removal: another device may have replaced the version in the meantime, and the new one still has to end.
- **If everything the call wanted to store is already there,** for example because two devices undid the same completion, the scheduler ignores the report. A completion is there if a `Task` with its id exists, whatever its status is now: another device can have undone it already. The scheduler decides this when the resource isn't `unconfirmed` any more, because the undo of the same completion can be refused as well.
- **If only a part of it is already there,** the call came from the migration, which runs again and leaves that part out.
- **Otherwise,** it tells the app, because something that the user did wasn't stored.

Other devices may see changes from different calls in any order.
The scheduler can handle a completion whose version is still missing, and versions that overlap for a while.

All backends have to pass the same test suite, which runs the same user actions against each of them. In Grove, this is `BackendContract` in the target `GroveFHIRSchedulerTesting`.
It covers B1, B2, B4, B5, B8 and B9. It has no server and no second device, so a backend with a server needs its own tests for B3 and B7, and for fields that its FHIR library doesn't know (B6). The tests of the Firebase backend, `FirestoreSchedulerBackendTests`, are an example.

## In memory

Keeps everything in memory. For tests, previews and simulators.

## On the device

Keeps everything in files on the device, for apps without a server.
Reinstalling the app or changing the device loses the data. An app that needs to avoid this needs a backend with a server.

**Assumption (A23):** the form of the files.
Every user has one file, whose name is a hash of the user's reference. Every line is a FHIR `Bundle` with the resources that one call to `save` has changed, in their new form, and later lines replace the resources of earlier ones.
This has three advantages: a call is stored completely or not at all (B9), saving doesn't rewrite the whole file, and everything in the file is still FHIR (R1).

- A line without an end is from a call that was interrupted. It is ignored, because that call never returned, and removed before the next line is written.
- A file with a damaged line is reported and left as it is. It is never treated as empty, because that would overwrite the user's data. The same applies to a line that isn't a `Bundle`, which a newer version of the app may have written.
- A file that can't be opened, for example because the device is locked, is read later. Only if the system says that there is no file, it counts as empty.
- A resource changes at most once (B5), so the file never gets larger than twice of what it has to contain. It doesn't have to be cleaned up.

### Why not SQLite

> [!NOTE]
> It is decided that this backend will use SQLite before the first release ([L69](decision-log.md)). This section describes the file until then.

A database would work too. A file with lines fits better for now, because of how the scheduler uses it:

- **It reads everything once.** The scheduler keeps all resources in memory and calculates everything from them, so it would never use what a database is best at: finding a few rows without reading the others.
- **It only appends.** Resources are never deleted, and change at most once. A new line at the end is already stored completely or not at all, and doesn't need transactions and a journal.
- **There is only one writer.** The scheduler of the app is the only one that uses the file.
- **The file is plain FHIR (R1).** It can be read without a tool, there is no database schema that has to be migrated, and nothing has to be kept in agreement with the resources.

What a database wouldn't improve is the start of the app. With 20,000 completions, reading takes about 2 seconds on a Mac, and most of that is decoding JSON. The resources in a database would be the same JSON.

SQLite becomes the better choice if one of these changes: another process has to write, or users have so much data that the scheduler can't keep all of it in memory any more. Only this backend would have to change, and it would have to import the existing file once.

### If a widget has to write

A widget with a "Done" button runs in a process of its own. If it used this backend with the same file, completions would get lost:

1. The app and the widget have both read the file, and know how long it is.
2. The widget appends a completion.
3. The app appends something else. It first cuts the file to the length that it knows, because everything after that could be from an interrupted call. **This removes the widget's completion.**

Even without that, both would decide with outdated data. The rules B4 and B5 are checked against what a process has in memory, so both could change the same resource. The app also wouldn't show the widget's completion before its next start.

A widget that only reads is fine: it ignores an incomplete last line. The file has to be in a directory that the app shares with it, which `OnDiskSchedulerBackend(directory:)` allows.

With two writers, every write has to be one step for both processes: lock, read what the other one has written, check the rules, write, unlock. There are three ways:

| Way | What it means |
|---|---|
| **SQLite** | A transaction is exactly this step, and SQLite takes care of the locks and of processes that end in the middle of it. A widget can also read just the tasks of today instead of the whole file, which matters because the system gives widgets little memory. |
| **The same file with a lock** | The backend would have to do the step itself. This is possible, because reading what is new only means reading the lines after the known length. The widget would still have to read the whole file at first. |
| **Only the app writes** | The button of the widget runs its App Intent in the process of the app. From iOS 27 on, an intent can require this with `allowedExecutionTargets`. Nothing about the storage changes. This is the simplest way if it is enough for the app. |

Neither SQLite nor a lock tells the other process that something has changed. The app and the widget would have to notify each other in all of these cases, and the scheduler would need a way to read again. With SQLite or a lock in a shared directory, the process also has to finish before the system suspends it, because iOS ends apps that hold such a lock while they are suspended.

## Firebase

The module `GroveFirebaseFHIRScheduler` contains this backend.
It uses Firestore's own offline support: its local cache, its queue of unsent writes and its live updates.
The scheduler doesn't keep a second copy on the device.

- **Documents.** Every resource is one document, and every FHIR field is a Firestore field of the same name. The document's id is the resource's `id`. `ServiceRequest`s are in the collection `schedulerServiceRequests` and `Task`s in `schedulerTasks`, both below the user's document. All platforms and servers use these names (D26).
- **Subject.** `subject` is `Patient/` followed by the id of the user's document, such as `Patient/1234` for `users/1234`. All platforms and servers have to use the same text, because the ids of the versions depend on it. An app can choose another one if it does so everywhere.
- **Values.** FHIR's texts, numbers, booleans, lists, objects and the `null` that FHIR's JSON uses in lists have a counterpart in Firestore. A number is stored as an integer or a double, so `1.50` becomes `1.5`. A number is never rounded: `save` fails if the number has another value after it was converted to a double and written with as few digits as this double needs. Numbers with up to 15 digits always work, also `0.1`. A document with anything else, such as a `Timestamp`, isn't a FHIR resource and is `undecodable`. The same applies to a document whose name isn't the `id` of its resource.
- **`save`** writes one batch, because a batch is stored completely or not at all. It must not wait for the result of the write, which only arrives when the server has answered, so completing a task offline would never finish. Instead, it returns as soon as the backend's own listener shows the change. Firestore does everything in order, so when it has answered a question to its local cache, it has already stored the change on the device and told the listeners.
- **`isCaughtUp`** becomes `true` when both collections have delivered a result that doesn't come from the cache. The listeners have to include metadata changes. Otherwise, Firestore doesn't report that the cached data is up to date, and registering waits forever.
- **`unconfirmed`** contains the documents with pending writes.
- **`catchUp`** replaces the listeners first, and then asks for both collections from the server. Without the new listeners, Firestore wouldn't ask the server: while it listens to a query, it answers it with what it already knows, also if it's told to use the server. After some time in the background, this can be out of date. After a short interruption, the server only sends what has changed, see [Costs](#costs). For the same reason, nothing else in the app may listen to these two collections.
- **Repeated writes.** If the connection breaks before the server's answer arrives, Firestore sends the write again. The rules have to accept it, because it changes nothing. Otherwise, a stored change would be reported as refused.
- **Refused writes.** Firestore reports a refusal before it shows what other devices have stored. The backend asks the server for the resources of the call first, and then reports it.
- **Refused writes from earlier.** After a restart of the app, Firestore doesn't report that a write from an earlier start was refused. It can also send such a write before the backend has started to listen, and a refused write leaves no trace. The backend therefore keeps a list of its unconfirmed calls in files on the device, separately for every Firebase app, project, database and user, because each of them has its own queue of unsent writes. When both collections have delivered a result from the server, it compares the list with what is stored. A call that is no longer pending was refused if a resource that it created doesn't exist, or if a resource that it changed doesn't have the wanted status. A created resource can have another status by now, because another device can have changed it.
  Before the backend reports this, it asks the server for the resources. If another user is signed in to Firebase, this fails, and the call stays in the list: Firestore hides changes of other users that it hasn't sent yet, which looks as if they were refused. A call also stays in the list as long as nobody has received the report.

### Security rules

While a device is offline, it can't check whether a document exists, and Firestore lets the last write win.
The rules on the server therefore have to enforce B4 and B5:

1. A `ServiceRequest` or `Task` may be created if the document doesn't exist yet. Its `status` is `active` or `completed`, and its `id` is the document's name.
2. An `active` `ServiceRequest` may become `revoked` together with a `boundsPeriod.end`, or `entered-in-error` with an unchanged `boundsPeriod`. In both cases, `grove-scheduler-ended-by` may be added. Nothing else may change.
3. A `completed` `Task` may become `entered-in-error` with another `lastModified`, which has to be a text. Nothing else may change.
4. A write that changes nothing is allowed, because Firestore can send a write twice. This must not help a device that was too slow: if another device has already ended the version, all changes of the call have to be refused (B9), also if both wanted to end it on the same day. This is why `grove-scheduler-ended-by` contains an id that no other change has.
5. Clients may not delete anything.

Rule 2 can be written with Firestore's rules language. `diff().affectedKeys()` compares nested objects.
For the extensions, the backend adds `grove-scheduler-ended-by` at the end of the list, and the rule checks that the list is one longer and that everything before the new element is unchanged.

The [documentation of the module](../../Sources/GroveFirebaseFHIRScheduler/GroveFirebaseFHIRScheduler.docc/Security-Rules.md) contains the complete rules for apps to copy. Tests check all of them in the Firestore emulator, and that the documentation shows the tested ones.

Firestore allows a write if any matching rule allows it.
An app with a general rule for everything below the user's document, such as My Heart Counts, has to exclude the scheduler's collections from it. Otherwise the stricter rules have no effect.

### Costs

Firestore charges for every document that the server sends. A device gets all documents of the user when it connects for the first time, or after more than 30 minutes without a connection.
In between, it only gets what has changed. A refresh in the background usually happens after a longer time, so it gets all documents. If this becomes too expensive for users with thousands of completions, the backend could load older completions only when they're needed.

With 20,000 completions, the first snapshot takes about 3 seconds and catching up about 1 second, in a build without optimization on a Mac.

### Signing out

An app shouldn't clear the Firestore cache when a user signs out. It isn't needed to separate users, and it deletes all unsent changes on the device: those of other users, and those of other parts of the app, such as questionnaire answers.

There is no complete check for this. `waitForPendingWrites` only covers the user who is signed in, and the scheduler's `pendingChanges` only covers the scheduler until it is disconnected. Nobody knows whether changes of earlier users are left.
An app that clears the cache anyway should at least wait for the pending writes before it signs the user out, with a time limit because the wait doesn't end while the device is offline. If something is left, it should keep the cache or ask the user.

## Custom server (planned)

> [!NOTE]
> This isn't part of the first iteration.

A server without Firebase needs two operations, whatever its interface looks like:

- **Send changes.** The server applies the changes of one call together (B9), never overwrites an existing resource (B4) and only accepts the allowed status changes (B5). Sending the same call twice has no further effect.
- **Get all changes since a certain point**, without missing any.

Offline support is the same for every such server: resources in local files, a list of unsent changes, and retries.
Grove should offer this as a shared helper, so that a new backend only has to implement the two operations.

A FHIR server is one possible custom server. FHIR R4 doesn't require servers to offer everything this needs, in particular creating a resource with a client-defined id only if it doesn't exist, and a complete list of changes in a reliable order. This has to be checked for each server.

## Servers that write resources

A server can add tasks for a single user, change them or excuse the user from an occurrence, without involving the app.
It has to follow the same [rules](README.md#rules-that-must-not-be-broken) as the scheduler. In particular:

- To change a task, write a new version with its own `id`, set `replaces`, and end all versions of the task that have the status `active`. Do both together. Never edit a version (R3).
- A change can apply from today. The last day of the old version is then yesterday, or its existing end if that is earlier. If the old version only began today, it becomes `entered-in-error`.
- Don't end a version on a day in the future. An ended version can't be changed again, so nobody could end the task earlier. Write a change that is planned for later on that day.
- The new version has to begin on the day after the last day of the old one, so that no day is left out. This doesn't apply if the old schedule was already over.
- Leave out the registration mark and `grove-scheduler-ended-by`, unless the server registers a revision of the app's task set exactly as the app would.
- Use the same task identifier for a changed task, and a new one for an additional task.
- Only use [supported schedules](occurrences.md#supported-schedules), complete dates, and times in the form `09:00:00`. Apps report others, but can't show them.
- To excuse the user from an occurrence, write a `Task` with the status `cancelled`, all [required fields](data-format.md#a-completion-task), and a `statusReason` if there is one.
- Firestore's security rules don't apply to server libraries. Create documents with `create()` instead of `set()`, and check the current status in a transaction before you change it.
