//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension LosslessJSONValue {
    /// Checks what can't be seen any more after FHIRModels has decoded a resource.
    ///
    /// FHIRModels drops fields that FHIR doesn't define, and escapes characters in URIs. Both would change the meaning of a resource without a trace:
    /// a schedule with a misspelled `dayOfWeek` would be due on other days, and two different identifiers could become one.
    func checkWhatFHIRModelsHides() throws {
        // A resource that is `entered-in-error` isn't checked, so that a server can take back a mistake.
        guard self["status"]?.text != TaskStatus.enteredInError.rawValue else {
            return
        }
        // The fields of the other resource type don't belong to the format, so they are ignored like all others that the scheduler doesn't know.
        guard self["resourceType"]?.text == "ServiceRequest" else {
            try self["focus"]?["identifier"]?.checkSystem("an identifier")
            return
        }
        for identifier in self["identifier"]?.elements ?? [] {
            try identifier.checkSystem("an identifier")
        }
        for coding in (self["category"]?.elements ?? []).flatMap({ $0["coding"]?.elements ?? [] }) {
            try coding.checkSystem("a category")
        }
        for mark in self["extension"]?.elements ?? [] where SchedulerFormat.taskSetURLs.contains(mark["url"]?.text) {
            for part in mark["extension"]?.elements ?? [] {
                if let set = part["valueUri"]?.text, !set.isCanonicalURI {
                    throw UnsupportedFormat("The task set '\(set)' isn't a URI without spaces and special characters.")
                }
            }
        }
        if let timing = self["occurrenceTiming"] {
            let decoded = try JSONDecoder().decode(Timing.self, from: timing.canonicalBytes())
            guard timing.isKept(as: try LosslessJSONValue(encoding: decoded)) else {
                throw UnsupportedFormat("The schedule contains something that FHIR R4 doesn't define.")
            }
        }
    }

    private func checkSystem(_ name: String) throws {
        if let system = self["system"]?.text, !system.isCanonicalURI {
            throw UnsupportedFormat("The system '\(system)' of \(name) isn't a URI without spaces and special characters.")
        }
    }
}
