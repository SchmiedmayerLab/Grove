# ``GroveQuestionnaireFHIR``

<!--
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#
-->

Import, present, and export FHIR R4 questionnaires.

## Overview

`GroveQuestionnaireFHIR` connects Grove's questionnaire model with [FHIR R4 Questionnaire](https://hl7.org/fhir/R4/questionnaire.html) and [QuestionnaireResponse](https://hl7.org/fhir/R4/questionnaireresponse.html) resources.
Supported SDC branching, variables, initial and calculated expressions, item metadata, and nested groups survive an import/export round trip.
So do its `useContext` concepts, the codes on groups and questions, and the SDC observation-extraction markings and categories.
So does every language: the base `language` and each `translation` extension on the rendered text.

### Import a Questionnaire

Decode a resource and convert it; the questionnaire is ready to present:

```swift
import GroveQuestionnaireFHIR
import ModelsR4

let resource = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: data)
let questionnaire = try Questionnaire(resource, clock: .live(in: .current))
```

Time functions such as `today()` never read the device's clock, zone or calendar on their own; they read the clock the conversion is given.
While a participant answers, `QuestionnaireClock.live(in:)` reads the wall clock once per state of the answers, in the participant's zone.
A stored response is evaluated at the instant and offset it was authored in, so it yields the same values on any device:

```swift
let questionnaire = try Questionnaire(resource, clock: .authored(storedResponse))
```

A completed or amended response is exported with its calculated answers recomputed at `authored`, so that later evaluation agrees with what was stored.

Items can nest up to ``GroveQuestionnaire/Questionnaire/maximumItemNesting`` levels; a deeper questionnaire throws `itemNestedTooDeeply`.

Import keeps every `translation` extension on the questionnaire's text instead of resolving one language.
The renderer picks the language to show with `Questionnaire.renderingLanguage(for:)`.

### Export a Response

``ResourceBuilder`` publishes a completed questionnaire and its answers as a validated resource pair:

```swift
let pair = try ResourceBuilder().pair(
    from: responses,
    subject: Reference(reference: "Patient/example"),
    renderedIn: locale,
    authored: submittedAt,
    authoredTimeZone: .current
)
upload(pair.questionnaire, pair.response)
```

`renderedIn` is the locale the questionnaire was shown in; the language it selects becomes `QuestionnaireResponse.language`.
Items carry their question text, and coded answers their display, only in the questionnaire's base language, because both must equal the base text.
In a translation, a coded answer is identified by its system and code alone.

`pair(from:)` cross-validates the two resources against the published pair rules, so an inconsistent export fails locally instead of at the receiving system.
Use `response(from:)` instead when the receiver already holds the Questionnaire.
Publishing requires a canonical URL, a Semantic Versioning 2.0.0 version, a base language, and at least one item; the response points at the exact `url|version` and carries one complete business identifier.
`Questionnaire.id` and `QuestionnaireResponse.id` stay empty unless a repository already assigned one and the caller supplies a `RepositoryID`.

### Accept a Pair

Run ``PairValidator`` when accepting a pair from elsewhere:

```swift
let warnings = try PairValidator().validate(
    questionnaire: questionnaire,
    response: response,
    valueSets: resolvedValueSets
)
```

The offline preflight enforces identifiers, hierarchy, answer datatypes, enablement, ValueSet membership, bounds, units, and attachment limits.
It also requires both languages, rejects item text other than the questionnaire's base text and a response language the questionnaire does not offer, and rejects a text that translates into its base language or twice into one language.
Supply every ValueSet an answer or unit constraint references; unresolved terminology fails closed, and the validator never performs a network lookup.
Completed and amended responses that depend on an unevaluated error-severity `targetConstraint` or `enableWhenExpression` are rejected; warning-severity constraints surface in ``ResourcePair/warnings`` instead.

### Explain Enablement

``QuestionnaireEnablement`` says which items a set of answers enables, and why, without a complete response.
A questionnaire editor uses it to try answers on a draft:

```swift
let enablement = try QuestionnaireEnablement(questionnaire: data)
let evaluation = try enablement.evaluate(answers: responseItems)
let hidden = evaluation.occurrences.filter { $0.reason == .conditionsNotMet }.map { enablement[$0.itemID].path }
```

It reads the JSON of the Questionnaire and of the answers, so a draft that is not valid FHIR yet can be analyzed too.
Every condition that cannot be evaluated states its problems, `cycles` lists the items that depend on themselves, and `answerProblems` lists the problems met while reading the answers, such as items in the wrong place or values that are not valid FHIR.
Answers that place too many item instances, or that take too much work to evaluate, throw `tooManyOccurrences`.
Beside a condition that cannot be evaluated, another one still decides when it holds with `any` or does not hold with `all`; otherwise it is unknown whether the conditions together hold.
The rules are those of ``PairValidator``.
A quantity with a comparator states a bound, so a condition or an answer with one has no outcome.
Importing a Questionnaire throws `unevaluableCondition` for a condition that no answer can decide because of its operator, the answer it states or the item it asks about, such as a date compared with a code, a quantity with a comparator or with a unit code and no system, or a condition about a display.
It throws `missingEnableBehavior` for an item with several conditions and no `enableBehavior`.
A choice question takes the types its `answerOption` list uses, and a Coding when its options come from a ValueSet; an open choice also takes a string.
Answers and conditions follow the same rule.
Expressions are not evaluated, so an item with an `enableWhenExpression` has an unknown enablement unless an enclosing item disables it.

### Boundaries

Questionnaire answers remain QuestionnaireResponse answers: this package does not infer Observations from answers, which requires a separately governed extraction definition.
Custom question kinds participate by conforming to the protocols below; unsupported custom kinds fail export rather than being silently omitted.
A kind with encoding support states the FHIR item type its questions are written as, and the extensions that mark them as the kind, typically a `questionnaire-itemControl` code its decoding support recognizes: a consumer that doesn't know the kind asks a plain question of the item's type instead.

## Topics

### Conversion

- ``GroveQuestionnaire/Questionnaire/init(_:clock:using:)``
- ``GroveQuestionnaire/Questionnaire/maximumItemNesting``
- ``GroveQuestionnaire/QuestionnaireClock/authored(_:)``
- ``ModelsR4/Questionnaire/init(_:repositoryID:)``
- ``ModelsR4/QuestionnaireResponse/init(_:subject:author:source:status:identifier:repositoryID:renderedIn:authored:authoredTimeZone:)``
- ``ResourceBuilder``
- ``ResourcePair``
- ``PairValidator``
- ``QuestionnaireEnablement``
- ``GroveQuestionnaire/Questionnaire/withExpressionEngine(clock:launchContext:)``

### Custom Question Kinds

- ``QuestionKindDefinitionWithFHIRSupport``
- ``QuestionKindDefinitionWithFHIRDecodingSupport``
- ``QuestionKindDefinitionWithFHIREncodingSupport``
- ``GroveQuestionnaire/QuestionnaireResponses/CustomResponseValueProtocolWithFHIRSupport``
