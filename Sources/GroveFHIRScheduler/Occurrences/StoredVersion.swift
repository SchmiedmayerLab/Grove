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
import ModelsR4


/// Everything that is known about a stored `ServiceRequest`, also if the scheduler doesn't support it.
///
/// An unsupported version still replaces older ones (see "What makes a resource unsupported" in `docs/fhir-scheduler/data-format.md`).
@available(iOS 18, macOS 15, watchOS 11, *)
struct StoredVersion: Sendable {
    enum Status: Sendable {
        /// The version hasn't been ended.
        case active
        /// The version was ended, and still applies in its active period.
        case ended
        /// The version is `entered-in-error`. It creates no occurrences.
        case void
    }

    enum Content: Sendable {
        case supported(TaskVersion)
        /// The scheduler doesn't support the version, for this reason.
        case unsupported(String)
    }

    let id: String
    let task: TaskIdentifier
    private(set) var status: Status
    /// The dates on which the version applies, or `nil` if they can't be read.
    private(set) var period: ActivePeriod?
    /// When the version was written, or `nil` if that can't be read. It then counts as later than all others.
    let authoredOn: PointInTime?
    /// The revision that wrote the version, or `nil` if someone else did.
    let registration: FHIRScheduler.TaskSetRevision?
    /// The revision that ended the version, or `nil` if it is active or someone else ended it.
    let endedBy: FHIRScheduler.TaskSetRevision?
    /// The date from which the schedule counts, if it has one and it can be read.
    let startDate: LocalDate?
    let title: TaskDefinition.Text?
    let instructions: TaskDefinition.Text?
    let content: Content

    /// The version, if the scheduler supports it.
    var supported: TaskVersion? {
        if case .supported(let version) = content { version } else { nil }
    }

    /// Whether the version has to be reported. A resource that is `entered-in-error` never is, so that a server can take back a mistake.
    var isReported: Bool {
        status != .void && supported == nil
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension StoredVersion {
    /// Reads a version, or returns `nil` if it isn't known which task it belongs to.
    init?(_ serviceRequest: ServiceRequest) {
        guard let identifiers = serviceRequest.identifier, identifiers.count == 1, let task = TaskIdentifier(identifiers[0]) else {
            return nil
        }
        let timing: Timing? = if case .timing(let timing) = serviceRequest.occurrence { timing } else { nil }
        let period: Period? = if case .period(let period) = timing?.repeat?.bounds { period } else { nil }
        self.id = serviceRequest.id?.value?.string ?? ""
        self.task = task
        self.period = period.flatMap(ActivePeriod.init(_:))
        self.authoredOn = serviceRequest.authoredOn?.value?.pointInTime
        self.registration = try? FHIRScheduler.TaskSetRevision.registration(of: serviceRequest)
        self.startDate = timing?.repeat?.startDate
        // A server can have copied it from a version that was ended.
        self.endedBy = serviceRequest.status.value == .active ? nil : try? FHIRScheduler.TaskSetRevision.end(of: serviceRequest)
        self.title = TaskDefinition.Text(titleOf: serviceRequest)
        self.instructions = TaskDefinition.Text(instructionsOf: serviceRequest)
        switch serviceRequest.status.value {
        case .active:
            self.status = .active
        case .revoked, .completed:
            self.status = .ended
        case .enteredInError:
            self.status = .void
        default:
            self.status = .active
            self.content = .unsupported("The status '\(serviceRequest.status.value?.rawValue ?? "")' isn't supported.")
            return
        }
        guard status != .ended || self.period?.lastDay != nil else {
            self.content = .unsupported("The version was ended, but has no last day.")
            return
        }
        do throws(UnsupportedFormat) {
            self.content = .supported(try TaskVersion(serviceRequest))
        } catch {
            self.content = .unsupported(error.reason)
        }
    }

    /// Reads as much as possible of a `ServiceRequest` that can't be decoded, or returns `nil` if it isn't known which task it belongs to.
    init?(undecodable json: LosslessJSONValue, reason: String) {
        guard let identifiers = json["identifier"]?.elements, identifiers.count == 1,
              let system = identifiers[0]["system"]?.text, let value = identifiers[0]["value"]?.text else {
            return nil
        }
        self.id = json["id"]?.text ?? ""
        self.task = TaskIdentifier(system: system, value: value)
        self.status = json["status"]?.text == RequestStatus.enteredInError.rawValue ? .void : .active
        self.period = json["occurrenceTiming"]?["repeat"]?["boundsPeriod"].flatMap(ActivePeriod.init(undecodable:))
        self.authoredOn = json["authoredOn"]?.text.flatMap { try? DateTime($0) }?.pointInTime
        let marks = ServiceRequest(id: self.id, marksOf: json)
        self.registration = try? FHIRScheduler.TaskSetRevision.registration(of: marks)
        self.endedBy = status == .active ? nil : try? FHIRScheduler.TaskSetRevision.end(of: marks)
        self.startDate = json["occurrenceTiming"].flatMap { try? JSONDecoder().decode(Timing.self, from: $0.canonicalBytes()) }?.repeat?.startDate
        let language = json["language"]?.text
        self.title = TaskDefinition.Text(json["code"], "text", language: language)
        self.instructions = TaskDefinition.Text(json, "patientInstruction", language: language)
        self.content = .unsupported(reason)
    }

    /// The version after it was ended with a last day, as "Ending a version" in `docs/fhir-scheduler/behavior.md` describes it.
    ///
    /// It keeps an earlier end. If it would end before it begins, it is void and has no period.
    func ended(on lastDay: LocalDate) -> StoredVersion {
        var version = self
        if let period, period.firstDay <= lastDay {
            version.status = .ended
            version.period = ActivePeriod(firstDay: period.firstDay, lastDay: min(lastDay, period.lastDay ?? lastDay))
        } else {
            version.status = .void
            version.period = nil
        }
        return version
    }

    /// Whether this version has priority over another one on dates that lie in the active periods of both.
    ///
    /// The one whose active period starts last has priority, then the one that was written last, then the one whose id comes last.
    func hasPriority(over other: StoredVersion) -> Bool {
        if let firstDay = period?.firstDay, let otherFirstDay = other.period?.firstDay, firstDay != otherFirstDay {
            return firstDay > otherFirstDay
        }
        return wasWritten(after: other)
    }

    /// Whether this version was written after another one. If both were written at the same time, their ids decide.
    func wasWritten(after other: StoredVersion) -> Bool {
        switch (authoredOn, other.authoredOn) {
        case let (authoredOn?, otherAuthoredOn?) where authoredOn != otherAuthoredOn: authoredOn > otherAuthoredOn
        case (nil, _?): true
        case (_?, nil): false
        default: other.id.isOrderedBefore(id)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ActivePeriod {
    fileprivate init?(undecodable json: LosslessJSONValue) {
        guard let firstDay = json["start"]?.text.flatMap(LocalDate.init(_:)) else {
            return nil
        }
        guard let end = json["end"] else {
            self.init(firstDay: firstDay, lastDay: nil)
            return
        }
        guard let lastDay = end.text.flatMap(LocalDate.init(_:)), lastDay >= firstDay else {
            return nil
        }
        self.init(firstDay: firstDay, lastDay: lastDay)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text {
    /// Reads a text with its translations from a resource that can't be decoded as a whole.
    fileprivate init?(_ json: LosslessJSONValue?, _ name: String, language: String?) {
        // `CodeableConcept` has a text with the same form.
        var concept = LosslessJSONValue.object([:])
        concept["text"] = json?[name]
        concept["_text"] = json?["_" + name]
        guard let concept = try? JSONDecoder().decode(CodeableConcept.self, from: concept.canonicalBytes()) else {
            return nil
        }
        self.init(concept.text, language: language)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TimingRepeat {
    /// The date from which the schedule counts, also if the scheduler doesn't support the rest of it.
    fileprivate var startDate: LocalDate? {
        guard extensions(named: SchedulerFormat.Extension.trigger).isEmpty else {
            return nil
        }
        let starts = extensions(named: SchedulerFormat.Extension.start)
        if starts.isEmpty, case .period(let period) = bounds {
            return period.start?.value.flatMap(LocalDate.init(_:))
        }
        guard starts.count == 1, case .date(let date) = starts[0].value else {
            return nil
        }
        return date.value.flatMap(LocalDate.init(_:))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ServiceRequest {
    /// Reads only the marks of a resource that can't be decoded as a whole. Another extension, or an unknown part of a mark, can be the reason for that.
    fileprivate init(id: String, marksOf json: LosslessJSONValue) {
        let marks = (json["extension"]?.elements ?? []).filter { SchedulerFormat.taskSetURLs.contains($0["url"]?.text) }
        self.init(
            extension: marks.map { mark in
                var mark = mark
                mark["extension"] = .array((mark["extension"]?.elements ?? []).filter { SchedulerFormat.taskSetParts.contains($0["url"]?.text) })
                // A mark that can't be read stays as an empty one, so that an earlier one doesn't count instead.
                return (try? JSONDecoder().decode(ModelsR4.Extension.self, from: mark.canonicalBytes()))
                    ?? Extension(url: FHIRPrimitive(FHIRURI(stringLiteral: mark["url"]?.text ?? "")))
            },
            id: FHIRPrimitive(FHIRString(id)),
            intent: FHIRPrimitive(.order),
            status: FHIRPrimitive(.active),
            subject: Reference()
        )
    }
}
