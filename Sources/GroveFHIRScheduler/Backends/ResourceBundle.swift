//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract


/// The form in which several resources are kept in one file: a FHIR `Bundle`.
@available(iOS 18, macOS 15, watchOS 11, *)
enum ResourceBundle {
    static func encode(_ resources: [LosslessJSONValue]) -> Data {
        let bundle: LosslessJSONValue = .object([
            "resourceType": .string("Bundle"),
            "type": .string("collection"),
            "entry": .array(resources.map { .object(["resource": $0]) })
        ])
        return bundle.canonicalBytes()
    }

    /// - Throws: An error if the data isn't a `Bundle` with resources.
    static func decode(_ data: Data) throws -> [ResourceStore.Entry] {
        let bundle = try LosslessJSONValue(parsing: data)
        guard bundle["resourceType"]?.text == "Bundle", case .array(let entries) = bundle["entry"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try entries.map { entry in
            guard let resource = entry["resource"].flatMap(ResourceStore.Entry.init(_:)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return resource
        }
    }
}
