//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract


/// The form in which resources are kept in files on the device: a FHIR `Bundle` in one line.
@available(iOS 18, macOS 15, watchOS 11, *)
enum ResourceBundle {
    /// The data isn't a `Bundle` with resources.
    struct Damaged: Error {
        /// Why it isn't JSON.
        var reason: (any Error)?
    }

    static func encode(_ resources: [LosslessJSONValue]) -> Data {
        let bundle: LosslessJSONValue = .object([
            "resourceType": .string("Bundle"),
            "type": .string("collection"),
            "entry": .array(resources.map { .object(["resource": $0]) })
        ])
        // The JSON contains no line breaks, because they are escaped in strings.
        return bundle.canonicalBytes()
    }

    static func decode(_ data: Data) throws(Damaged) -> [ResourceStore.Entry] {
        let bundle: LosslessJSONValue
        do {
            bundle = try LosslessJSONValue(parsing: data)
        } catch {
            throw Damaged(reason: error)
        }
        guard bundle["resourceType"]?.text == "Bundle", case .array(let entries) = bundle["entry"] else {
            throw Damaged()
        }
        var resources: [ResourceStore.Entry] = []
        for entry in entries {
            guard let resource = entry["resource"].flatMap(ResourceStore.Entry.init(_:)) else {
                throw Damaged()
            }
            resources.append(resource)
        }
        return resources
    }
}
