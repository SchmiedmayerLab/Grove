# Security Rules

<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

Let the server decide which device was faster.

## Overview

While a device is offline, it can't know what other devices do. In Firestore, the last write wins, so a device that comes back online would overwrite newer changes.
These rules only allow what the scheduler needs:

- A task or a completion can be created, but never overwritten or deleted.
- A task can be ended once.
- A completion can be undone once.

If a device was too slow, the server refuses its change. The scheduler notices this, and decides again with the current data.

### Add the rules

Copy the following into the `match /databases/{database}/documents` block of the project's `firestore.rules`. If the documents of your users are somewhere else than in
`users`, change the two paths.

```
function schedulerCreates(resourceType, status, id) {
  return request.resource.data.resourceType == resourceType
    && request.resource.data.id == id
    && request.resource.data.status == status;
}

// The user has done an occurrence, or has skipped it.
function schedulerCreatesTask(id) {
  return schedulerCreates('Task', 'completed', id) || schedulerCreates('Task', 'cancelled', id);
}

// Firestore sends a write again if the connection breaks before the answer arrives. The repeated write changes nothing.
function schedulerRepeatsWrite() {
  return request.resource.data == resource.data;
}

function schedulerChangesOnly(before, after, fields) {
  return after.diff(before).affectedKeys().hasOnly(fields);
}

function schedulerAddsEndedBy(before, after) {
  return after == before
    || (after.size() == before.size() + 1
      && (before.size() == 0 || after[0:before.size()] == before)
      && after[before.size()].url == 'https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-ended-by');
}

function schedulerChangesOnlyLastDay(before, after) {
  return schedulerChangesOnly(before, after, ['repeat'])
    && schedulerChangesOnly(before.repeat, after.repeat, ['boundsPeriod'])
    && schedulerChangesOnly(before.repeat.boundsPeriod, after.repeat.boundsPeriod, ['end'])
    && after.repeat.boundsPeriod.end is string;
}

function schedulerEndsVersion(before, after) {
  return before.status == 'active'
    && schedulerChangesOnly(before, after, ['status', 'occurrenceTiming', 'extension'])
    && schedulerAddsEndedBy(before.get('extension', []), after.get('extension', []))
    && (after.status == 'revoked' && schedulerChangesOnlyLastDay(before.occurrenceTiming, after.occurrenceTiming)
      || after.status == 'entered-in-error' && after.occurrenceTiming == before.occurrenceTiming);
}

function schedulerUndoesTask(before, after) {
  return before.status in ['completed', 'cancelled']
    && after.status == 'entered-in-error'
    && after.lastModified is string
    && schedulerChangesOnly(before, after, ['status', 'lastModified']);
}

match /users/{userId}/schedulerServiceRequests/{id} {
  allow read: if isUser(userId);
  allow create: if isUser(userId) && schedulerCreates('ServiceRequest', 'active', id);
  allow update: if isUser(userId) && (schedulerRepeatsWrite() || schedulerEndsVersion(resource.data, request.resource.data));
}

match /users/{userId}/schedulerTasks/{id} {
  allow read: if isUser(userId);
  allow create: if isUser(userId) && schedulerCreatesTask(id);
  allow update: if isUser(userId) && (schedulerRepeatsWrite() || schedulerUndoesTask(resource.data, request.resource.data));
}
```

`isUser` checks that a user only gets their own data:

```
function isUser(userId) {
  return request.auth != null && request.auth.uid == userId;
}
```

### Check your other rules

- Important: Firestore allows a write if **any** rule allows it. If a general rule gives users access to everything below their document, the stricter rules have no effect.

This also applies to a rule such as `match /users/{userId}/{document=**}`, which includes the user's document and everything below it. Replace a rule like that with these two. The first one is for the document of the user, and the second one for everything below it, except for the two collections:

```
match /users/{userId} {
  allow read, write: if isUser(userId);
}

match /users/{userId}/{collectionName}/{document=**} {
  allow read, write: if isUser(userId)
    && !(collectionName in ['schedulerServiceRequests', 'schedulerTasks']);
}
```

The file has to begin with `rules_version = '2';`.

The rules don't apply to servers that use Firebase's admin libraries. They have to follow the same rules by themselves.
