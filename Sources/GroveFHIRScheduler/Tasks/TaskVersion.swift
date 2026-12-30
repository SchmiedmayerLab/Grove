//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
import GroveFHIRContract
public import ModelsR4


/// One version of a task, as it is stored.
///
/// A task has a first version, and another one for every change. A version never changes, except that it can end.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskVersion: Identifiable, Hashable, Sendable {
    /// The id of the ``serviceRequest``.
    public let id: String
    /// The task that this is a version of.
    public let task: TaskIdentifier
    /// The title as it is stored. Use ``TaskOccurrence/title`` to show it.
    public let title: TaskDefinition.Text
    /// The instructions as they are stored. Use ``TaskOccurrence/instructions`` to show them.
    public let instructions: TaskDefinition.Text?
    /// The kind of task.
    public let category: TaskDefinition.Category?
    /// When the user may complete an occurrence.
    public let completionPolicy: TaskDefinition.CompletionPolicy
    /// Whether and when a device reminds the user.
    public let reminder: TaskDefinition.Reminder?
    /// The canonical URL of the study component that the task comes from.
    public let component: String?
    /// What the app has attached to the task.
    public let userInfo: TaskDefinition.UserInfo

    let storedSchedule: StoredSchedule
    private let shared: SharedResource<ServiceRequest>

    /// The FHIR resource in which this version is stored.
    public var serviceRequest: ServiceRequest {
        shared.resource
    }

    /// When the task is due in this version.
    public var schedule: TaskSchedule {
        let start: TaskSchedule.Start = if let startDate = storedSchedule.startDate {
            .on(startDate)
        } else {
            .after(storedSchedule.triggers.map { TaskSchedule.Trigger(task: $0.task.value, system: $0.task.system, days: Int($0.days)) })
        }
        let isDueOnDate = storedSchedule.rhythm == .once && storedSchedule.triggers.isEmpty
        return TaskSchedule(
            rhythm: storedSchedule.rhythm,
            times: storedSchedule.times,
            duration: storedSchedule.duration,
            start: start,
            end: isDueOnDate ? .never : storedSchedule.period.lastDay.map { .on($0) } ?? .never
        )
    }

    /// The first day on which this version applies.
    public var firstDay: LocalDate {
        storedSchedule.period.firstDay
    }

    /// The last day on which this version applies, or `nil` if there is no end.
    public var lastDay: LocalDate? {
        storedSchedule.period.lastDay
    }
}


// MARK: Reading

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskVersion {
    /// Reads a version, and checks everything that "Data format" requires, except for its status.
    init(_ serviceRequest: ServiceRequest) throws(UnsupportedFormat) {
        guard let id = serviceRequest.id?.value?.string, id.isFHIRID else {
            throw UnsupportedFormat("The id is missing or not valid.")
        }
        guard serviceRequest.modifierExtension == nil, serviceRequest.implicitRules == nil else {
            throw UnsupportedFormat("The resource has a modifier extension or implicit rules, which can change its meaning.")
        }
        guard serviceRequest.doNotPerform?.value?.bool != true, serviceRequest.asNeeded == nil else {
            throw UnsupportedFormat("Tasks that must not be done, or only when needed, aren't supported.")
        }
        guard serviceRequest.intent.value == .order else {
            throw UnsupportedFormat("The intent isn't 'order'.")
        }
        guard let identifiers = serviceRequest.identifier, identifiers.count == 1, let task = TaskIdentifier(identifiers[0]) else {
            throw UnsupportedFormat("There isn't exactly one identifier with a system and a value.")
        }
        try task.checkCharacters()
        guard let title = TaskDefinition.Text(titleOf: serviceRequest) else {
            throw UnsupportedFormat("There is no title.")
        }
        try serviceRequest.code?.text?.checkTexts()
        try serviceRequest.patientInstruction?.checkTexts()
        guard serviceRequest.subject.reference?.value != nil else {
            throw UnsupportedFormat("There is no subject.")
        }
        guard serviceRequest.authoredOn?.value?.pointInTime != nil else {
            throw UnsupportedFormat("The authoring date has no time or no UTC offset, or is a leap second.")
        }
        guard case .timing(let timing) = serviceRequest.occurrence else {
            throw UnsupportedFormat("There is no schedule.")
        }
        // Both have to be readable, even if this version doesn't need them.
        _ = try FHIRScheduler.TaskSetRevision.registration(of: serviceRequest)
        _ = try FHIRScheduler.TaskSetRevision.end(of: serviceRequest)
        self.id = id
        self.task = task
        self.title = title
        self.instructions = TaskDefinition.Text(instructionsOf: serviceRequest)
        self.category = TaskDefinition.Category(serviceRequest)
        self.completionPolicy = try TaskDefinition.CompletionPolicy(serviceRequest)
        self.reminder = try TaskDefinition.Reminder(serviceRequest)
        self.component = serviceRequest.instantiatesCanonical?.first?.value?.description
        self.userInfo = TaskDefinition.UserInfo(serviceRequest)
        self.storedSchedule = try StoredSchedule(timing)
        guard !storedSchedule.triggers.contains(where: { $0.task == task && $0.days == 0 }) else {
            throw UnsupportedFormat("The task follows itself on the same day.")
        }
        self.shared = SharedResource(serviceRequest)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler.TaskSetRevision {
    private init?(_ mark: ModelsR4.Extension) throws(UnsupportedFormat) {
        guard case .uri(let set) = try mark.onlyExtension(SchedulerFormat.Part.set)?.value, let set = set.value?.description,
              case .positiveInt(let run) = try mark.onlyExtension(SchedulerFormat.Part.run)?.value, let run = run.value?.integer else {
            return nil
        }
        guard let revision = try mark.onlyExtension(SchedulerFormat.Part.revision) else {
            self.init(set: set, run: Int(run), revision: nil)
            return
        }
        guard case .unsignedInt(let revision) = revision.value, let revision = revision.value?.integer else {
            return nil
        }
        self.init(set: set, run: Int(run), revision: Int(revision))
    }

    /// The revision that wrote a version, if its registration mark is valid.
    static func registration(of serviceRequest: ServiceRequest) throws(UnsupportedFormat) -> FHIRScheduler.TaskSetRevision? {
        guard let mark = try serviceRequest.onlyExtension(SchedulerFormat.Extension.registration) else {
            return nil
        }
        guard let registration = try FHIRScheduler.TaskSetRevision(mark), registration.revision != nil,
              case .id(let version) = try mark.onlyExtension(SchedulerFormat.Part.version)?.value, let version = version.value?.string else {
            throw UnsupportedFormat("The registration mark isn't complete.")
        }
        // A server that copies a version also copies the mark, which then still names the original (see "Registration mark").
        return version == serviceRequest.id?.value?.string ? registration : nil
    }

    /// The revision that ended a version, if it was ended by a task set.
    static func end(of serviceRequest: ServiceRequest) throws(UnsupportedFormat) -> FHIRScheduler.TaskSetRevision? {
        // A version that a server copied can already contain one. The last one says who ended this version.
        guard let endedBy = serviceRequest.extensions(named: SchedulerFormat.Extension.endedBy).last else {
            return nil
        }
        guard let revision = try FHIRScheduler.TaskSetRevision(endedBy) else {
            throw UnsupportedFormat("The task set that ended the version isn't complete.")
        }
        return revision
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text {
    init?(titleOf serviceRequest: ServiceRequest) {
        self.init(serviceRequest.code?.text, language: serviceRequest.language?.value?.string)
    }

    init?(instructionsOf serviceRequest: ServiceRequest) {
        self.init(serviceRequest.patientInstruction, language: serviceRequest.language?.value?.string)
    }

    init?(_ text: FHIRPrimitive<FHIRString>?, language: String?) {
        guard let text, let value = text.value?.string, !value.isEmpty else {
            return nil
        }
        var translations: [String: String] = [:]
        for translation in text.extensions(named: SchedulerFormat.Extension.translation) {
            guard case .code(let language) = translation.extensions(named: SchedulerFormat.Part.language).first?.value,
                  let language = language.value?.string,
                  let content = translation.extensions(named: SchedulerFormat.Part.content).first?.value?.stringValue?.value?.string else {
                continue
            }
            translations[language] = translations[language] ?? content
        }
        self.init(value, language: language, translations: translations)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPrimitive where PrimitiveType == FHIRString {
    /// Checks that neither the text nor one of its translations is empty or incomplete.
    fileprivate func checkTexts() throws(UnsupportedFormat) {
        guard value?.string.isEmpty == false else {
            throw UnsupportedFormat("The title or the instructions are empty.")
        }
        for translation in extensions(named: SchedulerFormat.Extension.translation) {
            guard case .code(let language) = try translation.onlyExtension(SchedulerFormat.Part.language)?.value,
                  language.value?.string.isEmpty == false,
                  let content = try translation.onlyExtension(SchedulerFormat.Part.content)?.value?.stringValue,
                  content.value?.string.isEmpty == false else {
                throw UnsupportedFormat("A translation is empty, or has no language.")
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Category {
    fileprivate init?(_ serviceRequest: ServiceRequest) {
        let codings = serviceRequest.category?.lazy.flatMap { $0.coding ?? [] } ?? []
        guard let coding = codings.first(where: { $0.system?.value != nil && $0.code?.value != nil }),
              let system = coding.system?.value?.description,
              let code = coding.code?.value?.string else {
            return nil
        }
        self.init(system: system, code: code)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.CompletionPolicy {
    fileprivate init(_ serviceRequest: ServiceRequest) throws(UnsupportedFormat) {
        guard let policy = try serviceRequest.onlyExtension(SchedulerFormat.Extension.completionPolicy) else {
            self = .anytime
            return
        }
        guard case .code(let code) = policy.value, let policy = (code.value?.string).flatMap(TaskDefinition.CompletionPolicy.init(rawValue:)) else {
            throw UnsupportedFormat("The completion policy isn't known.")
        }
        self = policy
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Reminder {
    fileprivate init?(_ serviceRequest: ServiceRequest) throws(UnsupportedFormat) {
        guard let reminder = try serviceRequest.onlyExtension(SchedulerFormat.Extension.reminder) else {
            return nil
        }
        switch reminder.value {
        case .boolean(let isEnabled) where isEnabled.value?.bool == true:
            self = .atStart
        case .time(let time):
            guard let time = time.value.flatMap(LocalTime.init(_:)) else {
                throw UnsupportedFormat("The time of the reminder isn't in the form 09:00:00.")
            }
            self = .at(time)
        default:
            throw UnsupportedFormat("The reminder is neither 'true' nor a time.")
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value {
    private init?(_ value: ModelsR4.Extension.ValueX?) {
        switch value {
        case .string(let value):
            guard let value = value.value?.string else {
                return nil
            }
            self = .string(value)
        case .integer(let value):
            guard let value = value.value?.integer else {
                return nil
            }
            self = .integer(Int(value))
        case .decimal(let value):
            guard let value = value.value?.decimal else {
                return nil
            }
            self = .decimal(value)
        case .boolean(let value):
            guard let value = value.value?.bool else {
                return nil
            }
            self = .boolean(value)
        default:
            return nil
        }
    }

    /// - Parameter pair: The extension that contains the key and the value.
    fileprivate init?(in pair: ModelsR4.Extension) {
        if let value = pair.extensions(named: SchedulerFormat.Part.value).first?.value {
            self.init(value)
        } else if let text = pair.extensions(named: SchedulerFormat.Part.json).first?.value?.stringValue?.value?.string,
                  let meaning = Self.json(text).meaning {
            self.init(meaning)
        } else {
            return nil
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.UserInfo {
    /// Reads all values. One that this version of the app doesn't know is left out, because values never change when a task is due.
    fileprivate init(_ serviceRequest: ServiceRequest) {
        self.init()
        var keys: Set<String> = []
        for pair in serviceRequest.extensions(named: SchedulerFormat.Extension.value) {
            // If a key appears twice, the first one counts, also if it can't be read.
            if let key = pair.extensions(named: SchedulerFormat.Part.key).first?.value?.stringValue?.value?.string, keys.insert(key).inserted {
                self[key] = TaskDefinition.Value(in: pair)
            }
        }
    }
}


// MARK: Writing

@available(iOS 18, macOS 15, watchOS 11, *)
extension ServiceRequest {
    /// Creates the resource for a version that the scheduler writes.
    ///
    /// - Parameters:
    ///   - definition: What the app registers.
    ///   - id: The id of the version.
    ///   - task: The task's identifier.
    ///   - subject: The exact text for the user's reference.
    ///   - registration: The revision that writes the version.
    ///   - schedule: The definition's schedule with its start date and active period.
    ///   - replaced: The id of the version that this one replaces.
    ///   - authoredOn: When the version is written.
    init(
        _ definition: TaskDefinition,
        id: String,
        task: TaskIdentifier,
        subject: String,
        registration: FHIRScheduler.TaskSetRevision,
        schedule: StoredSchedule,
        replacing replaced: String?,
        authoredOn: DateTime
    ) {
        self.init(
            code: CodeableConcept(text: definition.title.fhirString),
            intent: FHIRPrimitive(.order),
            status: FHIRPrimitive(.active),
            subject: Reference(reference: FHIRPrimitive(FHIRString(subject)))
        )
        self.id = FHIRPrimitive(FHIRString(id))
        self.identifier = [task.fhirIdentifier]
        self.authoredOn = FHIRPrimitive(authoredOn)
        self.occurrence = .timing(Timing(schedule))
        self.patientInstruction = definition.instructions?.fhirString
        self.language = definition.title.language.map { FHIRPrimitive(FHIRString($0)) }
        self.replaces = replaced.map { [Reference(reference: FHIRPrimitive(FHIRString("ServiceRequest/\($0)")))] }
        self.instantiatesCanonical = definition.component.map { [FHIRPrimitive(Canonical(stringLiteral: $0))] }
        self.category = definition.category.map { category in
            let coding = Coding(code: FHIRPrimitive(FHIRString(category.code)), system: FHIRPrimitive(FHIRURI(stringLiteral: category.system)))
            return [CodeableConcept(coding: [coding])]
        }
        var extensions = [registration.fhirExtension(SchedulerFormat.Extension.registration, version: id)]
        if definition.completionPolicy != .anytime {
            let code = FHIRPrimitive(FHIRString(definition.completionPolicy.rawValue))
            extensions.append(Extension(url: SchedulerFormat.Extension.completionPolicy, value: .code(code)))
        }
        if let reminder = definition.reminder {
            let value: ModelsR4.Extension.ValueX = switch reminder {
            case .atStart: .boolean(FHIRPrimitive(true))
            case .at(let time): .time(FHIRPrimitive(FHIRTime(time)))
            }
            extensions.append(Extension(url: SchedulerFormat.Extension.reminder, value: value))
        }
        // All devices have to write the same resource, so the order matters.
        extensions += definition.userInfo.map { key, value in
            Extension(
                extension: [Extension(url: SchedulerFormat.Part.key, value: .string(FHIRPrimitive(FHIRString(key)))), value.fhirExtension],
                url: SchedulerFormat.Extension.value
            )
        }
        self.extension = extensions
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler.TaskSetRevision {
    /// The extension that names this revision.
    ///
    /// - Parameters:
    ///   - url: The URL of the extension.
    ///   - version: The id of the version that the extension belongs to, for a registration mark.
    ///   - change: The id of the change that ends the version, for the mark that says who ended it.
    func fhirExtension(_ url: FHIRPrimitive<FHIRURI>, version: String? = nil, change: String? = nil) -> ModelsR4.Extension {
        var parts = [
            Extension(url: SchedulerFormat.Part.set, value: .uri(FHIRPrimitive(FHIRURI(stringLiteral: set)))),
            Extension(url: SchedulerFormat.Part.run, value: .positiveInt(FHIRPrimitive(FHIRPositiveInteger(Int32(clamping: run)))))
        ]
        if let revision {
            let value = FHIRPrimitive(FHIRUnsignedInteger(Int32(clamping: revision)))
            parts.append(Extension(url: SchedulerFormat.Part.revision, value: .unsignedInt(value)))
        }
        if let version {
            parts.append(Extension(url: SchedulerFormat.Part.version, value: .id(FHIRPrimitive(FHIRString(version)))))
        }
        if let change {
            parts.append(Extension(url: SchedulerFormat.Part.change, value: .id(FHIRPrimitive(FHIRString(change)))))
        }
        return Extension(extension: parts, url: url)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value {
    /// The extension that contains the value. It is JSON if FHIR has no simple value for it, such as for an object, an empty text or a very large number.
    ///
    /// Values with the same meaning are always written in the same way, except for the numbers within JSON.
    fileprivate var fhirExtension: ModelsR4.Extension {
        let simplest = meaning.map(Self.init(_:))
        let value: ModelsR4.Extension.ValueX? = if let text = simplest?.string, text.isFHIRString {
            .string(FHIRPrimitive(FHIRString(text)))
        } else if let boolean = simplest?.boolean {
            .boolean(FHIRPrimitive(FHIRBool(boolean)))
        } else if let number = simplest?.decimal {
            // An `Int` has another size on some watches, so it must not matter whether the number is an `integer` or a `decimal` here.
            if let integer = Int32(number.description) {
                .integer(FHIRPrimitive(FHIRInteger(integer)))
            } else if number.numberOfDigits <= 15 {
                // Firestore stores a double, which keeps 15 digits.
                .decimal(FHIRPrimitive(FHIRDecimal(number)))
            } else {
                nil
            }
        } else {
            nil
        }
        if let value {
            return Extension(url: SchedulerFormat.Part.value, value: value)
        }
        let text = String(decoding: meaning?.canonicalBytes() ?? Data(), as: UTF8.self)
        return Extension(url: SchedulerFormat.Part.json, value: .string(FHIRPrimitive(FHIRString(text))))
    }
}


extension String {
    /// FHIR doesn't allow empty strings, and no control characters except for tabs and new lines.
    fileprivate var isFHIRString: Bool {
        !isEmpty && unicodeScalars.allSatisfy { $0.value >= 0x20 || ["\t", "\n", "\r"].contains($0) }
    }
}


extension Decimal {
    /// The number of digits without zeros at the beginning and at the end.
    fileprivate var numberOfDigits: Int {
        let digits = significand.description.filter(\.isNumber)
        return digits.reversed().drop { $0 == "0" }.count
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskIdentifier {
    var fhirIdentifier: Identifier {
        Identifier(system: FHIRPrimitive(FHIRURI(stringLiteral: system)), value: FHIRPrimitive(FHIRString(value)))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text {
    fileprivate var fhirString: FHIRPrimitive<FHIRString> {
        let translations = translations.sorted { $0.key.isOrderedBefore($1.key) }.map { language, content in
            ModelsR4.Extension(
                extension: [
                    Extension(url: SchedulerFormat.Part.language, value: .code(FHIRPrimitive(FHIRString(language)))),
                    Extension(url: SchedulerFormat.Part.content, value: .string(FHIRPrimitive(FHIRString(content))))
                ],
                url: SchedulerFormat.Extension.translation
            )
        }
        return FHIRPrimitive(FHIRString(text), extension: translations.isEmpty ? nil : translations)
    }
}
