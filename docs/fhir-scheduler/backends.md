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
    case skip(ModelsR4.Task)
    case undo(task: String, at: DateTime)
}
```

| Change | Meaning in the [data format](data-format.md#what-may-change-after-writing) |
|---|---|
| `create` | A new `ServiceRequest` is stored. |
| `end` | A version becomes `revoked` with this last day, and `grove-scheduler-ended-by` is added. |
| `void` | A version becomes `entered-in-error`, and `grove-scheduler-ended-by` is added. |
| `complete` | A new `Task` with the status `completed` is stored. |
| `skip` | A new `Task` with the status `cancelled` is stored. |
| `undo` | A completion or a skip becomes `entered-in-error`, with this `lastModified`. |

There is no general "update" or "delete". `TaskSetRevision` is a task set with its run and, unless the whole run was ended, its revision. `ServiceRequest`, `Task` and `DateTime` are types from FHIRModels, the library that Grove uses for FHIR in Swift.
A backend belongs to one scheduler. Several devices share their state through the server that their backends use.

Only Grove can implement a backend for now ([L64](decision-log.md)). An app can use every backend, but it can't create a snapshot. A backend from outside would also need the code that decodes and changes stored resources, and the tests that check the guarantees below. Both are internal.

Deleting all data of a user isn't part of the interface. With a server, the server does it. The backend on the device offers its own function for it.

The planned [recorded events](occurrences.md#recorded-events-planned) will be a third list in the snapshot and additional kinds of changes.

### After a lost connection

A backend restores a lost connection by itself if it can, and then sends a snapshot (B7). If it can't, for example because the server doesn't let the user read the data any more, it reports `disconnected`.
What it has sent before stays valid, and the stream stays open. The next call to `catchUp` or `save` connects again.

The scheduler keeps showing what it has. It calls `catchUp` after a while, and waits longer after every failure.

## What every backend guarantees

| | Guarantee |
|---|---|
| **B1** | **Nothing is lost on the device.** When `save` returns without an error, the changes survive a restart of the app. The backend on the device is the exception if it is set to keep everything in memory. |
| **B2** | **Own changes are visible at once.** When `save` returns, the latest snapshot contains the changes, also when offline. |
| **B3** | **Catching up is reported honestly.** `isCaughtUp` is only `true`, and `catchUp` only returns, after the server has answered. Data from a local cache is never enough. A backend without a server is always caught up. An app can only tell "there are no tasks" from "the tasks couldn't be loaded" because of this, see [An empty list](behavior.md#an-empty-list). |
| **B4** | **Creating never overwrites.** If a resource with the same id exists, the stored one stays. This is what lets two devices register the same revision (see [Ids](data-format.md#ids)). |
| **B5** | **A status changes only once.** `end` and `void` only have an effect on an `active` version, and `undo` only on a `completed` or `cancelled` `Task`. Later changes have no effect at all, so they don't change the last day either. |
| **B6** | **Resources stay complete.** Fields and extensions that the backend or the scheduler doesn't know survive every write. Date and time values keep their exact text, including the UTC offset (R12). Numbers keep their value. |
| **B7** | **Everything arrives.** A resource that another device or a server has stored eventually appears in a snapshot, in any order. When a lost connection comes back, the backend sends a snapshot even if nothing has changed, because task sets can be waiting for it. |
| **B8** | **Users are separated.** A backend belongs to one user. A write that was started for one user never ends up with another one. |
| **B9** | **One call to `save` is one unit.** Its changes are stored together or not at all, on the device and on the server. If one of them has no effect because of B4 or B5, none of them has. |

**B9 protects a task from disappearing.** If only the end of the old version were stored, but not the new version, the task would be gone on all devices.
The scheduler therefore passes the ends of all old versions and the new version in one call. Everything else is passed on its own, one resource at a time, so that one change can't block another.
The only exception is the [migration](migration.md#steps), which passes up to 100 completions in one call.

**B6 can't be met by decoding and encoding.** FHIRModels drops fields that it doesn't know. To end a version or undo a completion, a backend changes only the listed fields in the stored JSON.

**A backend has to check the stored JSON when it reads it,** because some mistakes can't be seen any more after decoding: unknown fields in a schedule, and [URIs](data-format.md#uris) that need escaping. Such a resource is `undecodable`. All backends in Grove whose data can come from somebody else share this check. The one on the device doesn't need it. Backends outside of Grove can't use it yet; it becomes public together with the [helper for custom servers](#custom-server-planned).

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
A backend with a server also has to pass `SeveralDevices`. There, three devices of one user do things in a random order, lose their connection and restart, and have to show the same in the end.

## On the device

`OnDeviceSchedulerBackend` keeps everything on the device, for apps without a server.
Reinstalling the app or changing the device loses the data. An app that needs to avoid this needs a backend with a server.

With `persistence: .inMemory` it keeps the data only as long as the backend exists. This is for tests, previews and simulators, and runs the same code.

The backend itself only checks the rules. The resources are in a **store**, the module `GroveFHIRStore`, which is an SQLite database with a single table:

```sql
CREATE TABLE resource (
    change INTEGER PRIMARY KEY AUTOINCREMENT,
    type TEXT NOT NULL,
    id TEXT NOT NULL,
    json TEXT NOT NULL,
    UNIQUE (type, id)
);
```

- **`json` is the whole resource.** So everything that is stored is FHIR (R1). `type` and `id` are only there to find it.
- **`change` grows with everything that is stored**, and is never used twice. A resource that changes gets a new number. Whoever remembers the last number can ask for everything that is new.

The store takes and returns the types of FHIRModels, and never JSON:

```swift
let store = try FHIRStore(.file(url))
store.cacheInMemory(ServiceRequest.self)
store.cacheInMemory(Task.self)

let changed = try await store.update { transaction in
    let old = try transaction.resource(ServiceRequest.self, id: "…")
    // check the rules
    try transaction.save(definitions)
    try transaction.save(completions)
    return try transaction.resources(Task.self)
}
let completions = try await store.resources(Task.self)
```

**Everything in the store is valid FHIR R4** ([D61](decisions.md#d61-the-store-only-contains-valid-fhir)). So there are no unknown fields that could get lost (B6), and everything can be decoded again. The types alone don't guarantee this: FHIRModels also writes a status without a value or a quantity that isn't a number, but can't read them. So `save` reads every resource back before it is stored, and throws an error if this fails.

Every user has a database of their own ([D33](decisions.md#d33-the-data-on-the-device-is-in-an-sqlite-database)), whose name is a hash of the user's reference. Deleting the data of a user deletes the file.

What the store and the backend guarantee:

- **`save` is one transaction** (B9). In it, the backend reads the resources that change, checks the rules, and stores the new ones. The rules decide with what is in the database, and not with what the scheduler has in memory. If the app ends in the middle, nothing of the call is stored.
- **What can't be read is never treated as empty**, because that would overwrite the user's data. This applies to a file that can't be opened, for example because the device is locked, to a file that isn't a database, and to one from a newer version of the app. The backend reports it, leaves the contents as they are, and tries again later.
- **A resource that isn't valid is an error too**, for example if the file was damaged. It isn't left out, because the scheduler would think that it is missing. Nothing can be stored until it can be read again.
- **If the app deletes the file** without telling the backend, the backend starts again with an empty database. An app should use `deleteAllData()` instead, and never overwrite the file while the backend exists.
- **If the device loses power** right after `save` returned, the change should still be there. SQLite waits until everything is on the disk, but doesn't empty the drive's own cache.

The version of the table is in the file (`PRAGMA user_version`). Apps have such files, so a change to the table needs a new version, and code that changes the old table.

The store uses the library [GRDB](https://github.com/groue/GRDB.swift), which uses the SQLite of the system. **On Linux, the package `libsqlite3-dev` has to be installed** to build the scheduler. The makers of GRDB don't test Linux themselves.

### Why this form

**SQLite and not a file with a line for every change**, which is what the backend had at first. That was enough for a scheduler that reads everything once and is the only one that writes. With SQLite from the beginning, no app ever has to import an old file if one of the two changes, and the same store can be used for other resources.
It doesn't make the start of the app faster: most of that time is spent on decoding JSON.

**One table with JSON and not a column for every field.** Columns could be searched, for example by status or day. But every type of resource would need tables of its own, with further ones for all fields that repeat, and every new field would need a new version of the tables. Fields that an older app doesn't know would get lost.
If something has to be searched later, a single field can become an indexed column that SQLite calculates from the JSON. A store for all kinds of resources would get one table for each kind of value instead, such as codes, dates and references, and not for each type of resource. Both can be filled from the JSON that is already there. What can't be added later is what isn't stored now: earlier versions of a resource, and when it was stored.

**JSON as text and not in SQLite's binary form (JSONB).** SQLite's JSON functions work with text too. JSONB needs SQLite 3.45, which iOS 18 doesn't have. It would make searching inside the JSON faster, but reading whole resources slower, and that is what the scheduler does.

Some details that aren't obvious:

- The table must not become `WITHOUT ROWID`. SQLite doesn't report changes to such a table, so nobody could observe the store.
- The database uses SQLite's normal journal and not the mode WAL. Turning that on fails if another process opens the same file at that moment. What it is good for, reading while somebody writes, doesn't matter with writes this short.
- The tables are created in one transaction, and not with GRDB's `DatabaseMigrator`, which fails if two processes open a new file at the same time.
- A store must not be used any more after it was closed. This is an error on Apple platforms, but a crash on Linux.

### Why everything is also in memory

A snapshot contains all resources, and decoding them takes long. So the store also keeps the `ServiceRequest`s and `Task`s in memory, already decoded. The backend turns this on with `cacheInMemory(_:)` and has nothing else to do with it.

**A cache never changes what anybody gets.** Whoever reads gets what is stored at that moment, no matter who stored it: the store reads everything whose `change` is higher than the last one it has seen, and decodes only this.
With 5,000 completions, reading and decoding everything took 0.4 seconds, and a `save` 7 milliseconds, in a build without optimization on a Mac.

Three details are important:

- **What an update reads is only kept if the update succeeds.** It contains what the update itself has stored, and this is gone again if an error is thrown.
- **`save` reads everything in the transaction that stores the changes.** If this failed afterwards, `save` would report an error although everything is stored.
- **The definitions and the completions are read in one transaction.** Otherwise, another process could store something in between, and a snapshot could contain a completion of a version that isn't there.

A cache for only some resources of a type, for example with a filter, wouldn't help: whoever asks for all of them still needs the others. If something has to be found by its contents, an index in the database is better.

**Why a snapshot contains everything**, and not only the dates that somebody asks for:

- The same interface has to work for every backend. Firestore and other servers would need a query for each range of dates, which also has to work offline.
- The dates alone aren't enough. All versions of all tasks are always needed, and so is every completion that is a [trigger](occurrences.md#relative-schedules), however old it is.
- Views get their occurrences right away. Otherwise, they would have to wait for the database, or read from it on the main thread.
- The table has no column for the date. One could be added later and filled from the JSON.

Loading only some dates is worth it with tens of thousands of completions. Three tasks a day lead to about 1,000 a year.

### If an app passes in its own store

The backend creates its own store, and nobody else gets it. It would be good if an app could pass one in, for example to keep its other resources in the same database. Tests could then also look at what is stored in memory. So far, they open the file of the backend with a second store, which only works on disk.

Other resources in the same database are no problem: the backend only reads `ServiceRequest`s and `Task`s, and leaves the others as they are. This is still missing:

- **The store says when something has changed**, so that the backend asks. GRDB reports everything that is written through the same store, also if somebody else wrote it. This is easier than with [another process](#if-a-widget-has-to-write).
- **Deleted resources leave the caches too.** The store can't delete a single resource so far. A resource that is missing has no `change`, so a cache doesn't notice it by itself.
- **The backend only deletes and closes its own store.** `deleteAllData()` deletes the whole file, and after an error the backend closes the store.

### If a widget has to write

A widget with a "Done" button runs in a process of its own. The data is ready for that: several processes can use the same database, no completion gets lost, and B4 and B5 hold between them. This was tested with four processes that store the same resources at the same time.

What is missing is everything around it, so the backend must not be used in a widget or another extension yet:

- **Nobody says that something has changed.** SQLite only reports the changes of the own connection. The app can ask whether another process has stored something (`PRAGMA data_version`), but it has to know when to ask. The app would tell the widget with `WidgetCenter`, and the widget the app with a Darwin notification. The scheduler would then call `catchUp()`, which reads only what is new.
- **iOS ends an app that holds a lock on a shared file while it is suspended.** Every write would have to finish before that. GRDB has a [guide](https://swiftpackageindex.com/groue/GRDB.swift/documentation/grdb/databasesharing) for this, which also warns that sharing a database between processes is hard to get right.
- **A widget gets little memory.** It should read only the tasks of today and not everything, which the store can't do yet. Whatever is a [trigger](occurrences.md#relative-schedules) is needed too, however old it is.

It can also be avoided: the button of the widget can run its App Intent in the process of the app. From iOS 27 on, an intent can require this with `allowedExecutionTargets`. Then only the app writes. This is the simplest way if it is enough for the app.

## Firebase

The module `GroveFirebaseFHIRScheduler` contains this backend.
It uses Firestore's own offline support: its local cache, its queue of unsent writes and its live updates.
The scheduler doesn't keep a second copy on the device.

- **Documents.** Every resource is one document, and every FHIR field is a Firestore field of the same name. The document's id is the resource's `id`. `ServiceRequest`s are in the collection `schedulerServiceRequests` and `Task`s in `schedulerTasks`, both below the user's document. All platforms and servers use these names (D26).
- **Subject.** `subject` is `Patient/` followed by the id of the user's document, such as `Patient/1234` for `users/1234`. All platforms and servers have to use the same text, because the ids of the versions depend on it. An app can choose another one if it does so everywhere.
- **Values.** FHIR's texts, numbers, booleans, lists, objects and the `null` that FHIR's JSON uses in lists have a counterpart in Firestore. A number is stored as an integer or a double, so `1.50` becomes `1.5`. A number is never rounded: `save` fails if the number has another value after it was converted to a double and written with as few digits as this double needs. Numbers with up to 15 digits always work, also `0.1`. A document with anything else, such as a `Timestamp`, isn't a FHIR resource and is `undecodable`. The same applies to a document whose name isn't the `id` of its resource.
- **`save`** writes one batch, because a batch is stored completely or not at all. It must not wait for the result of the write, which only arrives when the server has answered, so completing a task offline would never finish. Instead, it returns as soon as the backend's own listener shows the change. Firestore does everything in order, so when it has answered a question to its local cache, it has already stored the change on the device and told the listeners.
- **`isCaughtUp`** becomes `true` when both collections have delivered a result that doesn't come from the cache. The listeners have to include metadata changes. Otherwise, Firestore doesn't report that the cached data is up to date, and registering waits forever.
- **Offline without a cache.** Firestore can take up to 10 seconds to notice that the device is offline. Until then, the backend reports nothing. Afterwards, Firestore delivers empty collections from its cache, so the snapshot is empty and `isCaughtUp` is `false`.
- **`unconfirmed`** contains the documents with pending writes.
- **`catchUp`** replaces the listeners first, and then asks for both collections from the server. Without the new listeners, Firestore wouldn't ask the server: while it listens to a query, it answers it with what it already knows, also if it's told to use the server. After some time in the background, this can be out of date. After a short interruption, the server only sends what has changed, see [Costs](#costs). For the same reason, nothing else in the app may listen to these two collections.
- **Repeated writes.** If the connection breaks before the server's answer arrives, Firestore sends the write again. The rules have to accept it, because it changes nothing. Otherwise, a stored change would be reported as refused. If a later change of the same resource is stored too, such as the undo of a completion, they do refuse it. The backend reports this, but the scheduler sees that the resource exists, so the user doesn't notice it.
- **Shutting down.** `Firestore.terminate()` stops the app if anything uses Firestore afterwards. The scheduler can still do this for a moment after `disconnect()`, if a call was running. An app that needs `terminate()` waits for its calls first.
- **Refused writes.** Firestore reports a refusal before it shows what other devices have stored. The backend asks the server for the resources of the call first, and then reports it.
- **Refused writes from earlier.** After a restart of the app, Firestore doesn't report that a write from an earlier start was refused. It can also send such a write before the backend has started to listen, and a refused write leaves no trace. The backend therefore keeps a list of its unconfirmed calls in files on the device, separately for every Firebase app, project, database and user, because each of them has its own queue of unsent writes. When both collections have delivered a result from the server, it compares the list with what is stored. A call that is no longer pending was refused if a resource that it created doesn't exist, or if a resource that it changed doesn't have the wanted status. A created resource can have another status by now, because another device can have changed it.
  Before the backend reports this, it asks the server for the resources. If another user is signed in to Firebase, this fails, and the call stays in the list: Firestore hides changes of other users that it hasn't sent yet, which looks as if they were refused. A call also stays in the list as long as nobody has received the report.

### Security rules

While a device is offline, it can't check whether a document exists, and Firestore lets the last write win.
The rules on the server therefore have to enforce B4 and B5:

1. A `ServiceRequest` or `Task` may be created if the document doesn't exist yet. The `status` of a `ServiceRequest` is `active`, the one of a `Task` is `completed` or `cancelled`, and the `id` is the document's name.
2. An `active` `ServiceRequest` may become `revoked` together with a `boundsPeriod.end`, or `entered-in-error` with an unchanged `boundsPeriod`. In both cases, `grove-scheduler-ended-by` may be added. Nothing else may change.
3. A `completed` or `cancelled` `Task` may become `entered-in-error` with another `lastModified`, which has to be a text. Nothing else may change.
4. A write that changes nothing is allowed, because Firestore can send a write twice. This must not help a device that was too slow: if another device has already ended the version, all changes of the call have to be refused (B9), also if both wanted to end it on the same day. This is why `grove-scheduler-ended-by` contains an id that no other change has.
5. Clients may not delete anything.

Rule 2 can be written with Firestore's rules language. `diff().affectedKeys()` compares nested objects.
For the extensions, the backend adds `grove-scheduler-ended-by` at the end of the list, and the rule checks that the list is one longer and that everything before the new element is unchanged.

The [documentation of the module](../../Sources/GroveFirebaseFHIRScheduler/GroveFirebaseFHIRScheduler.docc/Security-Rules.md) contains the complete rules for apps to copy. Tests check all of them in the Firestore emulator, and that the documentation shows the tested ones. In December 2026, the rules and the backend were also tested with a real Firebase project and two devices.

Firestore allows a write if any matching rule allows it.
An app with a general rule for everything below the user's document, such as My Heart Counts, has to exclude the scheduler's collections from it. Otherwise the stricter rules have no effect.

### Costs

Firestore charges for every document that the server sends. A device gets all documents of the user when it connects for the first time, or after more than 30 minutes without a connection.
In between, it only gets what has changed. A refresh in the background usually happens after a longer time, so it gets all documents. If this becomes too expensive for users with thousands of completions, the backend could load older completions only when they're needed. Those of a task that others follow are always needed, however old they are.

With 20,000 completions, the first snapshot takes about 3 seconds and catching up about 1 second, in a build without optimization on a Mac.

### Signing out

An app shouldn't clear the Firestore cache when a user signs out. It isn't needed to separate users, and it deletes all unsent changes on the device: those of other users, and those of other parts of the app, such as questionnaire answers.

There is no complete check for this. `waitForPendingWrites` only covers the user who is signed in, and the scheduler's `pendingChanges` only covers the scheduler until it is disconnected. Nobody knows whether changes of earlier users are left.
An app that clears the cache anyway should at least wait for the pending writes before it signs the user out, with a time limit because the wait doesn't end while the device is offline. If something is left, it should keep the cache or ask the user.

## Custom server (planned)

> [!NOTE]
> There is no backend for a custom server yet. It follows when the first app needs one. The tests have a small one, which shows that the design works: [`CustomServerBackend`](../../Sources/GroveFHIRSchedulerTesting/CustomServerBackend.swift) for the device, and [`TestServer`](../../Sources/GroveFHIRSchedulerTesting/TestServer.swift) as an example of a server. The two requests below aren't final.

A server without Firebase has to answer two requests, for one user each. It doesn't need to know what a task is.

**Store resources that belong together:** `POST /users/{user}/scheduler/changes`

```json
{ "changes": [
  { "resource": { "resourceType": "ServiceRequest", "id": "a1", "status": "revoked", … }, "expectedStatuses": ["active"] },
  { "resource": { "resourceType": "ServiceRequest", "id": "b2", "status": "active", … }, "expectedStatuses": [] }
] }
```

The server handles one such request after another for each user, each in one transaction:

1. If all resources are stored already, exactly like this, it answers `200` and does nothing. Only the status of this answer counts, not its content. The device repeats a request if the answer got lost.
2. If `expectedStatuses` is empty, there must not be a resource with this type and id yet (B4). Otherwise, the stored one must have one of these statuses (B5).
3. If this isn't true for one of the resources, it stores none of them (B9), and answers `409` with a `reason`.
4. Otherwise, it stores all of them as they are, including everything that it doesn't know (B6), and gives each one a new number that is higher than all earlier ones of this user.

**Get what is new:** `GET /users/{user}/scheduler/changes?after={cursor}`

```json
{ "resources": [ … ], "cursor": "…", "hasMore": false }
```

The answer contains the newest form of every resource whose number is higher than the one in the cursor, in the order of the numbers. Without a cursor, it begins with the lowest number.

- **Pages.** The server may return only the first of these resources. `hasMore` is `true` then, and the device asks again with the new cursor. It stores and shows all pages together. Otherwise, it could see that a version has ended, but not the one that replaces it, and the task would be gone (B9).
- **Order.** A device must never see a number before a lower one is stored, or it would miss the lower one. This is why the server handles the requests of a user one after another.
- **Cursors that aren't valid any more.** Only the server knows what a cursor means. It answers `410` if the numbers behind it don't count any more, and the device replaces its copy with everything that the server has. This is necessary after the server was restored from a backup, and after the data of the user was deleted: the answer can't say that a resource is gone, so the device would show it for ever. The number alone isn't enough to notice this, because it grows again. `TestServer` puts a random id into every cursor, and chooses a new one in these cases.

| Answer | What the device does |
|---|---|
| `200` | Adds the resources to its copy, and removes the call from its list. |
| `400`, `409`, `413`, `422` | Gets what is new first, then reports the call as refused, and removes it from its list. As long as nobody listens, the call stays there. |
| `401`, `403` | Keeps the list, and reports that it is disconnected. It tries again with the next call from the scheduler. |
| Everything else, or none | Tries again, and waits longer each time. When the server answers again, the device gets what is new first. |

A refusal can also mean that an earlier try has worked, but its answer got lost, and another device has changed one of the resources since then. The device can't always tell the two apart, so it reports every refusal. The scheduler [handles both](#what-every-backend-guarantees): it ignores the report if the completion is there, and otherwise plans again with what is stored.

The device sends the calls in the order in which they were made. The order must not depend on the clock, which can be set back.

Everything on the device is the same for all such servers: a copy of what the server has, together with the last cursor, a list of unsent calls in files, and trying again.
Grove should offer this as a shared helper, so that a new backend only has to send the two requests. The list of unsent calls is the one of the Firebase backend already. The copy in the tests is a single file, which is written completely after every change. The real one should be a database, as [on the device](#on-the-device).

A server doesn't have to send a push when something changes, but it should. Without one, a device only learns about it when the app asks, with `refresh()`.

The path contains the user, and the server compares it with the token. So the unsent calls of one user can't end up with another one (B8), even if the app sends the wrong token.

Better than comparing only the status is a server that allows only the changes in the [security rules](#security-rules), for which it has to compare the stored resource with the sent one. This protects it from a broken app. It also covers a rare case: two devices import the same completion from the old scheduler, and the slower one has already undone its own. Otherwise, its form of the completion would replace the stored one.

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
- To excuse the user from an occurrence, write a `Task` with the status `cancelled`, all [required fields](data-format.md#a-completion-task), and a `statusReason` if there is one. If you know when the user was excused where they are, write it into `executionPeriod.end` with their UTC offset. Tasks that follow the excused one are still due. Use the status `failed` if they shouldn't be. For a task that follows itself, this means that it never comes again.
- To add a task that [follows another one](occurrences.md#relative-schedules), name the other task exactly as it is stored. A trigger from before only counts if its follow-up is still to come. If the task follows itself, end it when the user leaves the study, because the app only ends the tasks of its own set.
- Firestore's security rules don't apply to server libraries. Create documents with `create()` instead of `set()`, and check the current status in a transaction before you change it.
