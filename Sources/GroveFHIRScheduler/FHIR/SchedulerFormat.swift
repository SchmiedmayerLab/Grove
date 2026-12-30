//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import ModelsR4


/// The URLs of the extensions and code systems from `docs/fhir-scheduler/data-format.md`.
///
/// None of them contains the name of this module (R13).
@available(iOS 18, macOS 15, watchOS 11, *)
enum SchedulerFormat {
    /// An extension on a `ServiceRequest` or a `Task`.
    enum Extension {
        static let start = url("StructureDefinition/grove-scheduler-start")
        static let trigger = url("StructureDefinition/grove-scheduler-trigger")
        static let registration = url("StructureDefinition/grove-scheduler-registration")
        static let endedBy = url("StructureDefinition/grove-scheduler-ended-by")
        static let completionPolicy = url("StructureDefinition/grove-scheduler-completion-policy")
        static let reminder = url("StructureDefinition/grove-scheduler-reminder")
        static let value = url("StructureDefinition/grove-scheduler-value")
        static let occurrence = url("StructureDefinition/grove-scheduler-occurrence")
        static let migratedFrom = url("StructureDefinition/grove-scheduler-migrated-from")
        /// The standard extension for the day of the month in a `Timing`.
        static let dayOfMonth: FHIRPrimitive<FHIRURI> = "http://hl7.org/fhir/StructureDefinition/timing-dayOfMonth"
        /// The standard extension for the translation of a text.
        static let translation: FHIRPrimitive<FHIRURI> = "http://hl7.org/fhir/StructureDefinition/translation"
    }

    /// An extension inside one of the extensions above.
    enum Part {
        static let set: FHIRPrimitive<FHIRURI> = "set"
        static let run: FHIRPrimitive<FHIRURI> = "run"
        static let revision: FHIRPrimitive<FHIRURI> = "revision"
        static let version: FHIRPrimitive<FHIRURI> = "version"
        static let date: FHIRPrimitive<FHIRURI> = "date"
        static let time: FHIRPrimitive<FHIRURI> = "time"
        static let change: FHIRPrimitive<FHIRURI> = "change"
        static let language: FHIRPrimitive<FHIRURI> = "lang"
        static let content: FHIRPrimitive<FHIRURI> = "content"
        static let task: FHIRPrimitive<FHIRURI> = "task"
        static let days: FHIRPrimitive<FHIRURI> = "days"
        static let effectiveFrom: FHIRPrimitive<FHIRURI> = "effectiveFrom"
        static let start: FHIRPrimitive<FHIRURI> = "start"
        static let restored: FHIRPrimitive<FHIRURI> = "restored"
        static let key: FHIRPrimitive<FHIRURI> = "key"
        static let value: FHIRPrimitive<FHIRURI> = "value"
        static let json: FHIRPrimitive<FHIRURI> = "json"
    }

    static let root = "https://grovealliance.org/fhir/scheduler/"
    /// The URLs of the extensions that name a task set.
    static let taskSetURLs: Set<String?> = [
        root + "StructureDefinition/grove-scheduler-registration",
        root + "StructureDefinition/grove-scheduler-ended-by"
    ]
    /// The URLs of the parts of these extensions.
    static let taskSetParts: Set<String?> = ["set", "run", "revision", "version"]
    static let occurrenceURL = root + "StructureDefinition/grove-scheduler-occurrence"
    static let categorySystem = root + "CodeSystem/grove-scheduler-task-category"

    private static func url(_ path: String) -> FHIRPrimitive<FHIRURI> {
        FHIRPrimitive(FHIRURI(stringLiteral: root + path))
    }
}
