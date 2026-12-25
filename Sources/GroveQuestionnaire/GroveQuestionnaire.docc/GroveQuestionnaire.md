# ``GroveQuestionnaire``

<!--
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2023 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#
-->

Declare questionnaires in Swift, present them, and collect FHIR-conformant responses.

## Overview

A questionnaire your app defines is written in Swift: the questions, their branching, and
their scoring are ordinary declarations the compiler checks. Questionnaires published by
someone else arrive as [FHIR R4 Questionnaires](https://hl7.org/fhir/R4/questionnaire.html)
and are imported instead.

Both paths produce the same ``Questionnaire`` and export the same conformant FHIR
`Questionnaire` and `QuestionnaireResponse`.

This module is the instrument and the answers collected for it — no user interface. It builds
anywhere Swift does, so a questionnaire can be read, converted, scored, and stored on a server
exactly as it is on a device.

> Tip: To put a questionnaire on screen, add `GroveQuestionnaireUI` and present its
`QuestionnaireSheet`. Everything here describes the instrument that module renders.


## Setup

Add the Grove Questionnaire Swift package to
[your app in Xcode](https://developer.apple.com/documentation/xcode/adding-package-dependencies-to-your-app) or
[Swift package](https://developer.apple.com/documentation/xcode/creating-a-standalone-swift-package-with-xcode#Add-a-dependency-on-another-Swift-package).

> Important: If your application is not yet configured to use Grove, follow the [Grove setup article](../../Grove/Grove.docc/Initial-Setup.md) and set up the core Grove infrastructure.


## Authoring in Swift

An instrument is an enum holding its questions and the questionnaire that places them.
Here is the PHQ-2, scored and with a follow-up that only appears when it needs to:

```swift
import GroveQuestionnaire


enum Frequency: String, ScoredOption {
    case notAtAll = "not-at-all"
    case severalDays = "several-days"
    case moreThanHalf = "more-than-half"
    case nearlyEveryDay = "nearly-every-day"

    static let system = URL(string: "https://example.org/fhir/CodeSystem/phq-scale")

    var title: String {
        switch self {
        case .notAtAll: "Not at all"
        case .severalDays: "Several days"
        case .moreThanHalf: "More than half the days"
        case .nearlyEveryDay: "Nearly every day"
        }
    }

    var score: Decimal {
        switch self {
        case .notAtAll: 0
        case .severalDays: 1
        case .moreThanHalf: 2
        case .nearlyEveryDay: 3
        }
    }
}


@Instrument
enum PHQ2 {
    static let interest = ChoiceQuestion<Frequency>("phq2-1", "Little interest or pleasure in doing things")
        .prefix("1.")
    static let mood = ChoiceQuestion<Frequency>("phq2-2", "Feeling down, depressed, or hopeless")
        .prefix("2.")
    static let total = NumberQuestion("phq2-total", "Score")
        .calculated(.sumOfWeights(of: interest, mood))
        .readOnly()
        .hidden()
        .optional()
    static let followUp = TextQuestion("phq2-follow-up", "What has been troubling you?")
        .enabledWhen(mood.selected(.nearlyEveryDay) || interest.selected(.nearlyEveryDay))
        .optional()

    static let questionnaire = Questionnaire(
        url: URL(string: "https://example.org/fhir/Questionnaire/phq2")!,
        version: "1.0.0",
        language: "en",
        title: "PHQ-2"
    ) {
        Section("phq2", title: "Over the last two weeks") {
            Instruction("phq2-intro", "How often have you been bothered by the following problems?")
            interest
            mood
            total
            followUp
        }
    }
}
```

Read the answers back through the same declarations that made them:

```swift
import GroveQuestionnaireFHIR


let responses = QuestionnaireResponses(
    questionnaire: try PHQ2.questionnaire.withExpressionEngine(clock: .live(in: .current)),
    resuming: draft
)

let score = responses[PHQ2.total]        // Double?
let mood = responses[PHQ2.mood]          // Frequency?
```

`responses[PHQ2.mood]` is a `Frequency?`, not a string looked up by linkId, and
`.selected(.nearlyEveryDay)` cannot name an option the scale does not have.
<doc:AuthoringQuestionnaires> covers the full vocabulary: question kinds, groups,
conditions, scoring, and what `@Instrument` rejects at build time.


## Importing FHIR

Import a FHIR questionnaire when the instrument is not yours to define: a licensed
instrument distributed as a FHIR resource, or one a study server hands the app at runtime.

```swift
import GroveQuestionnaireFHIR
import ModelsR4

let resource = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: data)
let questionnaire = try Questionnaire(resource, clock: .live(in: .current))
```

FHIR import enables supported SDC conditions, initial values, and calculated FHIRPath
expressions.
Their time functions never read the device on their own: `now()` and `today()` read the clock the questionnaire is given.
While a participant answers, that is `.live(in:)` their zone, read once per state of the answers.
A stored response is evaluated at `.authored(_:)`, the instant and offset it was authored in, so it reads the same on any device.

The result is an ordinary ``Questionnaire``, so it behaves the same way, and the collected
answers export as a `QuestionnaireResponse`:

```swift
func export(_ responses: QuestionnaireResponses) {
    do {
        let fhirResponse = try ModelsR4.QuestionnaireResponse(
            responses,
            subject: participant,
            renderedIn: locale,
            authored: submittedAt,
            authoredTimeZone: .current
        )
        // ... upload the response
    } catch {
        // ... report the failure
    }
}
```

`renderedIn` is the locale the questionnaire was shown in, which names the response's language.

If the app was written against a specific instrument, declare it in Swift anyway and check
the imported resource against it once, before typed handles read from it. A questionnaire
that drifted from the declaration otherwise surfaces as answers that are quietly always
`nil`:

```swift
try questionnaire.checkDeclaration(of: PHQ2.self)
```


## Languages

A questionnaire is one instrument in every language it offers.
Its base strings are written in ``Questionnaire/Metadata/language``, and each text the participant sees is a ``Questionnaire/LocalizedText`` carrying its translations, keyed by BCP 47 tag.
Importing a FHIR questionnaire keeps every `translation` extension, and exporting one writes them all back, the `purpose` and each `rendering-markdown` equivalent included.

A renderer picks one language for the whole questionnaire with ``Questionnaire/renderingLanguage(for:)``: an exact tag match first (`es-US`), then the locale's primary language (`es`), preferably in its script (`zh-Hant` rather than `zh-Hans` for `zh_TW`), then the base language.
Every text then resolves in that language with ``Questionnaire/LocalizedText/resolved(in:)``.

A response states that language in `QuestionnaireResponse.language`.
Its items carry the question text only when the base language was shown, since that text must equal the questionnaire's base text.
Likewise, a coded answer carries its base display only in the base language; in a translation, its system and code alone identify it.

## Topics

### Authoring
- <doc:AuthoringQuestionnaires>
- ``Instrument()``
- ``Questionnaire``
- <doc:QuestionKinds>

### Languages
- ``Questionnaire/LocalizedText``
- ``Questionnaire/languages``
- ``Questionnaire/renderingLanguage(for:)``

### Responses
- ``QuestionnaireResponses``

### Expressions
- ``QuestionnaireExpressionEngine``
- ``QuestionnaireClock``
