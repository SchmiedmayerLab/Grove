<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Data format

The scheduler stores two kinds of FHIR R4 resources: a `ServiceRequest` for every version of a task, and a `Task` for everything that happened to an occurrence, which is usually a completion.
This document lists the fields it uses and which of them may change.
For the terms used here, see the [overview](README.md#terms).

## A task: `ServiceRequest`

This task belongs to revision 4 of an app's task set. It asks the user to measure their blood pressure every other Monday at 9:00.

```json
{
  "resourceType": "ServiceRequest",
  "id": "f664c2e68b2f4e8268596cbe946dc371",
  "extension": [
    {
      "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-registration",
      "extension": [
        { "url": "set", "valueUri": "https://example.org/my-app/task-sets/main" },
        { "url": "run", "valuePositiveInt": 1 },
        { "url": "revision", "valueUnsignedInt": 4 },
        { "url": "version", "valueId": "f664c2e68b2f4e8268596cbe946dc371" }
      ]
    },
    {
      "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-completion-policy",
      "valueCode": "same-day"
    },
    {
      "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-reminder",
      "valueBoolean": true
    }
  ],
  "identifier": [
    { "system": "https://example.org/my-app/tasks", "value": "bp-weekly" }
  ],
  "status": "active",
  "intent": "order",
  "category": [
    {
      "coding": [
        {
          "system": "https://grovealliance.org/fhir/scheduler/CodeSystem/grove-scheduler-task-category",
          "code": "measurement"
        }
      ]
    }
  ],
  "code": {
    "text": "Measure your blood pressure",
    "_text": {
      "extension": [
        {
          "url": "http://hl7.org/fhir/StructureDefinition/translation",
          "extension": [
            { "url": "lang", "valueCode": "de" },
            { "url": "content", "valueString": "Blutdruck messen" }
          ]
        }
      ]
    }
  },
  "subject": { "reference": "Patient/example" },
  "occurrenceTiming": {
    "repeat": {
      "extension": [
        {
          "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-start",
          "valueDate": "2026-01-05"
        }
      ],
      "boundsPeriod": { "start": "2026-01-05" },
      "frequency": 1,
      "period": 2,
      "periodUnit": "wk",
      "dayOfWeek": ["mon"],
      "timeOfDay": ["09:00:00"]
    }
  },
  "authoredOn": "2026-01-05T08:12:40+01:00",
  "patientInstruction": "Sit down and rest for five minutes first."
}
```

| Field | Required | Meaning |
|---|---|---|
| `id` | yes | Identifies this version. See [Ids](#ids). |
| `extension` | see below | The registration mark, the completion policy, the reminder and the [values](#values-of-the-app) of the app. |
| `identifier` | exactly one | The task identifier. It has a `system` and a `value`, and is the same in all versions of a task. Both only contain ASCII characters without spaces, because platforms compare other characters differently. The `system` follows the [rule for URIs](#uris). |
| `status` | yes | See [Status of a version](#status-of-a-version). |
| `intent` | yes | Always `order`. |
| `code.text` | yes | The title. |
| `patientInstruction` | no | The instructions. |
| `category` | no | The kind of task, for example to choose an icon. The codes are `questionnaire`, `measurement`, `medication`, `article`, `walking-test` and `running-test`. An app uses its own code system for others. If there are several, the first one that has both a system and a code counts. |
| `subject` | yes | The user. FHIR requires it, so an app without accounts uses one fixed reference. |
| `occurrenceTiming` | yes | The schedule and the active period. See [Schedules and occurrences](occurrences.md). |
| `occurrenceTiming.repeat.boundsPeriod` | `start` yes, `end` if the version was ended | The active period. `end` is included. While the status is `active`, it is the end of the schedule, if there is one. A version with the status `revoked` or `completed` without an `end` is unsupported, because nobody can say until when it applied. |
| `replaces` | when there is one | The version that this one replaces. |
| `authoredOn` | yes | When this version was written, with a time and a UTC offset. |
| `instantiatesCanonical` | no | The [study component](studies.md#names-and-numbers) that the task comes from. |
| `language` | no | The language of the title and the instructions, without their translations. |

Dates are always complete (`2027-01-04`). Local times always have the form `09:00:00`, without fractions of a second, from `00:00:00` to `23:59:59`.
Points in time can have fractions of a second. The scheduler writes them with milliseconds. They are also compared in whole milliseconds, and further digits are cut off, so that all platforms agree on which of two is later.
A leap second, such as 23:59:60, is unsupported, because many platforms can't read it ([D57](decisions.md#d57-the-format-follows-the-guide)).
Revisions are whole numbers from 0 to 2,147,483,647, which is the limit of FHIR's `unsignedInt`.

### URIs

The `system` of a task identifier, the `system` of a category, the component of a study and the name of a task set only contain ASCII characters that need no escaping in a URI. Spaces, umlauts and curly brackets, for example, aren't allowed.
Some platforms escape such characters when they read them, and two devices would then see different identifiers.
A platform has to check the text as it was stored, before its FHIR library can change it. This only applies to these fields: a `Task` with an unknown `category`, for example, is still supported.

### Texts

Titles and instructions carry their translations in the standard [`translation`](https://hl7.org/fhir/R4/extension-translation.html) extension.
A text from an app's string catalog is stored in the same way, and nothing says that it comes from there. See [Texts from a string catalog](behavior.md#texts-from-a-string-catalog).
A text or a translation is never empty, because FHIR doesn't allow that, and every translation has a language.

### Status of a version

| `ServiceRequest.status` | Meaning | Written by |
|---|---|---|
| `active` | The version hasn't been ended. Its active period can be over or still in the future. | the scheduler and servers |
| `revoked` | The version was ended. It still applies on the dates in its active period. | the scheduler and servers |
| `completed` | The same as `revoked`. | servers |
| `entered-in-error` | The version was ended from its first day on or from an earlier one, so that it never applied. It creates no occurrences. | the scheduler and servers |

Any other status makes the version unsupported.

In these documents, a version **applies** on the dates in its active period. This is not the same as having the status `active`.

### Extensions

All URLs start with `https://grovealliance.org/fhir/scheduler/StructureDefinition/`.
A standard FHIR extension is used wherever there is a suitable one.
The names of the extensions, code systems and codes can still change until the first app ships with the scheduler ([D45](decisions.md#d45-the-names-in-the-data-format)).

| Extension | Where | Value | Without it |
|---|---|---|---|
| `grove-scheduler-start` | `occurrenceTiming.repeat` | `date`: the start date. A schedule with triggers never has one. | The active period's start is used, unless there are triggers. |
| `grove-scheduler-trigger` | `occurrenceTiming.repeat`, once for each [trigger](occurrences.md#relative-schedules) | `task` (`Identifier`) and `days` (`unsignedInt`): the task that this one follows, and the number of days in between | The task doesn't follow another one. |
| `grove-scheduler-registration` | `ServiceRequest` | `set` (`uri`), `run` (`positiveInt`), `revision` (`unsignedInt`) and `version` (`id`): the [registration mark](#registration-mark) | The version was written by someone else. |
| `grove-scheduler-ended-by` | `ServiceRequest` | `set` (`uri`), `run` (`positiveInt`), `revision` (`unsignedInt`, optional) and `change` (`id`): the task set, its run and the revision that ended this version, and an id of the change that did this. Without a revision, the [whole run was ended](behavior.md#ending-and-resuming-a-task-set). For a late version that is only cleaned up, it is the newer revision that made it late, see [What happens to each task](behavior.md#what-happens-to-each-task). | The version has the status `active`, or it was ended by someone else. |
| `grove-scheduler-completion-policy` | `ServiceRequest` | `code`: when the user may complete an occurrence, see [Completion policy](occurrences.md#completion-policy) | `anytime` |
| `grove-scheduler-reminder` | `ServiceRequest` | `boolean` `true`: remind when the occurrence starts. If it takes the whole day, remind at the time that the app has chosen for such tasks, which is 9:00 by default. `time`: remind at this local time on the day of the occurrence. | No reminder. |
| `grove-scheduler-value` | `ServiceRequest`, once for each value | `key` (`string`), and `value` (`string`, `integer`, `decimal` or `boolean`) or `json` (`string`): something that the app has [attached](#values-of-the-app) to the task | Nothing is attached. |
| `grove-scheduler-occurrence` | `Task` | `date` (`date`) and `time` (`time`, optional): the occurrence that this `Task` is about | The `Task` doesn't belong to the scheduler and is ignored. |
| `grove-scheduler-migrated-from` | `Task` | `task` (`string`), `effectiveFrom` (`dateTime`), `start` (`dateTime`) and `restored` (`boolean`): the id and version of the task in the old scheduler, the start of the old event, and whether the old scheduler had [deleted the completion](migration.md#tasks-that-follow-others) | The completion wasn't [migrated](migration.md). It is information for later, and keeps the migration from restoring something for the same event. Its content isn't checked. |

The extensions `grove-scheduler-start`, `grove-scheduler-trigger` and the standard `timing-dayOfMonth` (see [Supported schedules](occurrences.md#supported-schedules)) are the only ones that may appear inside `occurrenceTiming`.

### Values of the app

An app can attach values to a task, for example what it does when the user starts the task. Every value has a key, which only contains ASCII characters without spaces. Simple values are in the field `value`, and everything else is in `json`:

```json
[
  {
    "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-value",
    "extension": [
      { "url": "key", "valueString": "device" },
      { "url": "value", "valueString": "cuff" }
    ]
  },
  {
    "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-value",
    "extension": [
      { "url": "key", "valueString": "dosage-plan" },
      { "url": "json", "valueString": "{\"dose\":2.5,\"times\":[\"08:00\"]}" }
    ]
  }
]
```

- **Kinds:** a platform turns every value into JSON first, with what its language offers for this. On iOS, this is `Codable`. The result decides about the field, so that all platforms choose the same one:

  | The JSON is | Field |
  |---|---|
  | a text that FHIR allows as a `string`, so it isn't empty and contains no control characters except for tabs and new lines | `value` as `string` |
  | a whole number that fits into 32 bits, whether it is written as 3 or as 3.0 | `value` as `integer` |
  | another number with up to 15 digits, which is what Firestore can store | `value` as `decimal` |
  | `true` or `false` | `value` as `boolean` |
  | anything else, such as an object, a list, an empty text or a number with more digits | `json`: the JSON as a `string`, without spaces, and with the names of each object sorted by their UTF-8 bytes |

- **Comparing:** two values are the same if they mean the same. The order of the names in an object doesn't matter, and neither does how a number is written. Texts are compared character by character. Platforms write some things differently, so an app that exists on several ones has to choose one form. For example, Swift writes a UUID in uppercase, and Kotlin in lowercase.
- **Very large and very small numbers:** an app must not attach numbers beyond about 10^100, or closer to 0 than 10^-100, because platforms store them differently.
- **Dates** are texts in the form of ISO 8601 in UTC, such as `2027-01-05T08:00:00.125Z`, in the Gregorian calendar and within the years 1 to 9999.
- **Order:** the values are written after all other extensions, sorted by their keys, character by character. All devices have to write the same resource.
- **Changes:** the values are part of the version, like the title. Other values need a new revision of the task set, and lead to a new version. The version to which a completion points still has the old ones. Every version contains all values, so they should be small.
- **Reading:** a value of a kind that the app doesn't know, for example from a newer app, is left out. Content that isn't valid FHIR, such as a `valueInteger` with a text, makes the whole version unsupported, as in any other field. In all other cases, the version stays supported, because values never change when a task is due. If a key appears twice, the first one counts, also if it can't be read. If a value has both fields, `value` counts.
- Studies use the keys that begin with [`study.`](studies.md#names-and-numbers).

### What makes a resource unsupported

Every `ServiceRequest` that a backend delivers belongs to the scheduler. If a backend stores other ones too, such as lab orders on a FHIR server, it has to leave them out.
A `Task` belongs to the scheduler if it has the occurrence extension.

A resource that belongs to the scheduler is unsupported (R10) if

- it can't be decoded, or its FHIR library drops or changes something that this document forbids, such as an unknown field in the schedule,
- a required field is missing, or a field has a value that this document doesn't allow,
- one of the scheduler's own extensions is incomplete, has an unknown value, or appears twice, except for triggers and [values of the app](#values-of-the-app),
- it has a `modifierExtension` or `implicitRules` that the scheduler doesn't know, because FHIR uses these to change the meaning of a resource. This includes a `modifierExtension` on an `output`,
- a `ServiceRequest` has `doNotPerform: true` or any `asNeeded` value, or
- `occurrenceTiming` contains anything that isn't described in [Schedules and occurrences](occurrences.md), including unknown extensions on nested fields.

All other unknown fields and extensions are ignored when reading, and kept when writing.

FHIR libraries often drop fields that FHIR doesn't define. In `occurrenceTiming`, this could go unnoticed and show a task on wrong days, for example if a server writes `daysOfWeek` instead of `dayOfWeek`. A platform therefore has to compare the schedule that its library has read with the stored one.

An unsupported resource is reported, and nothing about it is changed.
A resource of another type that a backend delivers, such as an `Observation`, is reported too, because it doesn't belong there.
A resource with the status `entered-in-error` isn't checked and never reported, so that a server can take back a mistake.

- **An unsupported version** creates no occurrences, but still replaces older versions on the dates in its active period. The scheduler doesn't write new versions of its task. If a version can't be decoded, its identifier and its active period are read from the JSON as far as possible. Without a readable identifier, it affects no task. Without a readable active period, it replaces nothing.
- **An unsupported `Task`** doesn't change its occurrence.

### Registration mark

The registration mark says that the scheduler wrote this version on behalf of an app, and from which run and revision of which task set.
It is only valid if its `version` is the `id` of the resource that carries it. The mark never changes.
A server that copies a version, edits the copy and stores it under a new id therefore doesn't have a valid mark, even if it copied the extension.
In the same way, `grove-scheduler-ended-by` has no meaning on a version with the status `active`. If such a version ends, another one is added, and the last one counts.

The name of a task set is a URI that the app chooses. For the app's own tasks, the scheduler has a name that needs no choice: the `system` of the app's task identifiers, followed by `/task-sets/main`.

`change` is a new UUID for every change. Two devices that end the same version for the same revision therefore write something different.
A server needs this to tell a device that was too slow from a change that it receives twice, see [Security rules](backends.md#security-rules). Nothing else depends on it, so a reader accepts a version without it. All versions that one call ends can have the same one.

A version without a valid mark was written by someone else, for example a server that adapted the task for one participant.
[Registering tasks](behavior.md#registering-tasks) explains how the scheduler uses this.

### Replacing a version

On 27 December 2026, revision 5 of the task set changes the wording.
The new version applies right away, so the last day of the old one is the day before. These fields of the old version change or are added, and all others stay:

```json
{
  "extension": [
    {
      "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-ended-by",
      "extension": [
        { "url": "set", "valueUri": "https://example.org/my-app/task-sets/main" },
        { "url": "run", "valuePositiveInt": 1 },
        { "url": "revision", "valueUnsignedInt": 5 },
        { "url": "change", "valueId": "0b9f4b1e-6a52-4c0d-9e57-3f1d2c8a7b64" }
      ]
    }
  ],
  "status": "revoked",
  "occurrenceTiming": {
    "repeat": { "boundsPeriod": { "start": "2026-01-05", "end": "2026-12-26" } }
  }
}
```

This is the new version. To keep this example short, it leaves out the completion policy, the reminder, the category, the translation and the instructions, which the scheduler writes again:

```json
{
  "resourceType": "ServiceRequest",
  "id": "83d93513611660dfa83da9af535c0cbd",
  "extension": [
    {
      "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-registration",
      "extension": [
        { "url": "set", "valueUri": "https://example.org/my-app/task-sets/main" },
        { "url": "run", "valuePositiveInt": 1 },
        { "url": "revision", "valueUnsignedInt": 5 },
        { "url": "version", "valueId": "83d93513611660dfa83da9af535c0cbd" }
      ]
    }
  ],
  "identifier": [
    { "system": "https://example.org/my-app/tasks", "value": "bp-weekly" }
  ],
  "replaces": [
    { "reference": "ServiceRequest/f664c2e68b2f4e8268596cbe946dc371" }
  ],
  "status": "active",
  "intent": "order",
  "code": { "text": "Measure your blood pressure twice" },
  "subject": { "reference": "Patient/example" },
  "occurrenceTiming": {
    "repeat": {
      "extension": [
        {
          "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-start",
          "valueDate": "2026-01-05"
        }
      ],
      "boundsPeriod": { "start": "2026-12-27" },
      "frequency": 1,
      "period": 2,
      "periodUnit": "wk",
      "dayOfWeek": ["mon"],
      "timeOfDay": ["09:00:00"]
    }
  },
  "authoredOn": "2026-12-27T17:30:00+01:00"
}
```

The start date is still 5 January 2026, so the task keeps its rhythm: the last occurrence of the old version is on 21 December 2026, and the first one of the new version is on 4 January 2027.

## A completion: `Task`

This is the completion of the occurrence on 4 January 2027. Skipped and failed occurrences have the same fields, except for `output`.

```json
{
  "resourceType": "Task",
  "id": "5f0c7a52-3c0e-4b0e-9d59-0a4b1f6f7f11",
  "extension": [
    {
      "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-occurrence",
      "extension": [
        { "url": "date", "valueDate": "2027-01-04" },
        { "url": "time", "valueTime": "09:00:00" }
      ]
    }
  ],
  "status": "completed",
  "intent": "order",
  "focus": {
    "reference": "ServiceRequest/83d93513611660dfa83da9af535c0cbd",
    "identifier": { "system": "https://example.org/my-app/tasks", "value": "bp-weekly" }
  },
  "for": { "reference": "Patient/example" },
  "executionPeriod": { "end": "2027-01-04T09:12:05+01:00" },
  "authoredOn": "2027-01-04T09:12:05+01:00",
  "lastModified": "2027-01-04T09:12:05+01:00",
  "output": [
    {
      "type": { "text": "Result" },
      "valueReference": { "reference": "Observation/example-blood-pressure" }
    }
  ]
}
```

| Field | Required | Meaning |
|---|---|---|
| `id` | yes | Identifies this `Task`. See [Ids](#ids). |
| occurrence extension | yes | The local date, and the local time if the occurrence has one. |
| `focus` | yes | `reference` is the version that the user completed. The scheduler writes `ServiceRequest/<id>`. A server can add its address and `/_history/<version>`, and any other form makes the `Task` unsupported. `identifier` is the task identifier. It alone decides which task this `Task` belongs to, so this works even if the version is missing or unsupported. |
| `status` | yes | See the table below. |
| `statusReason` | no | Why an occurrence was skipped, for example because a study excused the participant. An app that has to understand it later should use a code, because a text is only stored in one language. |
| `intent` | yes | Always `order`. |
| `for` | yes | The user, the same as `ServiceRequest.subject`. |
| `executionPeriod.end` | yes, if `completed` | When the user completed or skipped the occurrence, with the UTC offset of their device at that moment (R12). The scheduler also writes it for a skipped one. A server that doesn't know it leaves it out, and `authoredOn` counts instead. With a value that has no time or no UTC offset, the `Task` is unsupported. |
| `authoredOn` | yes | When the resource was written, with a time and a UTC offset. |
| `lastModified` | yes | When the resource last changed. FHIR doesn't allow it to be before `authoredOn`. If the device's clock says so, it is set to `authoredOn`. |
| `output` | no | References to the results, such as questionnaire answers. FHIR requires a `type` for each. The scheduler writes the text `Result` and ignores it when reading. Outputs that aren't references are ignored too. |

The occurrence needs its own extension because a FHIR `dateTime` with a time must also have a time zone, and an occurrence has none (R6).

### Status

| `Task.status` | The occurrence is | Written by |
|---|---|---|
| `completed` | done | the scheduler |
| `cancelled` | skipped by the user, or by a study that excused the participant | the scheduler and servers |
| `failed` | closed without being done | servers |
| `entered-in-error` | as if this `Task` didn't exist | the scheduler, when a completion or a skip is undone, or servers |

A `Task` with any other status is unsupported ([D23](decisions.md#d23-a-server-can-close-an-occurrence)).
If an occurrence has several `Task`s, `completed` counts before `cancelled`, and `cancelled` before `failed`.
Which of them counts as a trigger for other tasks is decided [differently](occurrences.md#when-a-trigger-happens).
If several of them have the status that counts, `statusReason` comes from the one with the earliest `authoredOn`, and if these are equal, from the one whose `id` comes first when compared character by character.

## What may change after writing

Everything that isn't listed here stays as it was written (R3, R4).
When the scheduler changes one of these fields, it keeps all other fields, including the ones it doesn't know.

| Resource | Change | When |
|---|---|---|
| `ServiceRequest` | `status` from `active` to `revoked`, and `boundsPeriod.end` is set to the last day on which the version applies | The version is replaced, its task is removed, or its task set ends. |
| `ServiceRequest` | `status` from `active` to `entered-in-error` | The same, if the version would end before its first day. When a task set ends, this can happen long after that day, because the user may have left the study earlier. |
| `ServiceRequest` | `grove-scheduler-ended-by` is added, together with one of the changes above | The scheduler ends the version. |
| `Task` | `status` from `completed` or `cancelled` to `entered-in-error`, with a new `lastModified` | The completion or the skip is undone. |
| `Task` | `status` from `failed` to `entered-in-error`, with a new `lastModified` | A server takes it back. |

Each status changes at most once. After that, the resource never changes again.

Nothing is ever deleted, except when all data of a user is deleted.

The user can still complete occurrences of a `revoked` version, as long as the completion policy allows it.

An `entered-in-error` version creates no occurrences. It still provides the title for a completion that points to it, which happens if the user completes something before the version is replaced on the same day.
FHIR recommends `revoked` for this case. It can't be used here, because the active period would end before it starts, which FHIR doesn't allow.

## Ids

- **A version written by the scheduler** has a derived id, so that two devices that register the same revision write the same resource instead of two ([D43](decisions.md#d43-the-id-of-a-version-is-calculated)).
  It is made from these five values, joined with line feeds and encoded in UTF-8: `subject.reference`, the identifier's system, the identifier's value, and the run and the revision as decimal numbers.
  The id is the first 32 characters of the lowercase hexadecimal SHA-256 hash.
- **A version written by a server** can have any valid FHIR id.
- **A completion or a skip written by the scheduler** has a random UUID in lowercase. A [migrated](migration.md) one has the id it had in the old scheduler, in lowercase. If the old scheduler had [deleted it](migration.md#tasks-that-follow-others), it still has this id if the migration has seen the completion before, on a screen that was open while the task moved. Otherwise, the id is derived from `subject.reference`, the old task id, and the point in time at which the first old version with this event was created, as a number of milliseconds since 1970.
- **A `Task` written by a server** can have any valid FHIR id.

The user is part of the derived id because FHIR ids have to be unique per resource type on a whole server. All devices therefore have to use exactly the same text in `subject.reference`.

A `ServiceRequest` and a `Task` can have the same id. Ids are only compared, never taken apart.

## What other FHIR software sees

The resources are standard FHIR, so other software can read them. It misunderstands them in some places if it doesn't know this design:

- **Without the start date**, it counts from the start of the active period and gets the wrong weeks. In the example above, it would probably expect 28 December 2026 instead of 4 January 2027.
- **Without the occurrence extension**, it can't tell which occurrence a `Task` is about. The time of completion isn't enough.
- **Without the triggers**, a [task that follows others](occurrences.md#relative-schedules) looks as if it were due once at any time in its active period. In reality, it is due after every trigger, and not at all without one.
- **`revoked`** means "no further activity" in FHIR. Here, the user can still complete earlier occurrences of that version.

Software that calculates due dates from these resources has to follow [Schedules and occurrences](occurrences.md).

## Relation to the Grove study guide

The [Grove Study Exchange](https://grovealliance.org/fhir/study/) guide also uses `Task` for one occurrence of a study component.
It doesn't define when or how often occurrences are due, which is what this design adds.
The two don't fit together yet:

| | Study guide | This design |
|---|---|---|
| Context | Every `Task` names an enrollment, a protocol and an exact component version. | Works in apps without a study. The `ServiceRequest` can name the component. |
| Open occurrences | Stored as `ready`. | Never stored (R2). |
| Identity | Every occurrence has its own identifier. | The task identifier with the local date and time (R6). |
| Time | A period with UTC offsets in which the occurrence may be done. | A local date and time. |
| Completions | One `Task` per occurrence, and `completed` is final. | One `Task` per completion, and it can be undone (R4, R5). |
| Undone completions | Not possible: `entered-in-error` isn't allowed, and only a `completed` `Task` may have an output. | `entered-in-error`, and the output stays. |
| Result | Names an exact version of the result. | A plain reference, because Firestore has no resource versions. |
| Participant | Named by an identifier. | Named by a reference. |

Whether the study guide changes or the scheduler converts its data for the exchange is an open question ([Q2](decisions.md#open-questions)).
