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
        let identifiers = (self["identifier"]?.elements ?? []) + [self["focus"]?["identifier"]].compactMap(\.self)
        for system in identifiers.compactMap({ $0["system"]?.text }) where !system.isCanonicalURI {
            throw UnsupportedFormat("The system '\(system)' of an identifier isn't a URI without spaces and special characters.")
        }
        for coding in (self["category"]?.elements ?? []).flatMap({ $0["coding"]?.elements ?? [] }) {
            if let system = coding["system"]?.text, !system.isCanonicalURI {
                throw UnsupportedFormat("The system '\(system)' of a category isn't a URI without spaces and special characters.")
            }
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
}
