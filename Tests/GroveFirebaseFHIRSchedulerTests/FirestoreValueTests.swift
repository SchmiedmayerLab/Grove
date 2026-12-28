//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FirebaseFirestore
import Foundation
@testable import GroveFHIRContract
@testable import GroveFirebaseFHIRScheduler
import Testing


@Suite
struct FirestoreValueTests {
    /// What a document contains after it was written and read again.
    @Test(arguments: [
        (#"{"text": "ü 😀 \u0000", "empty": "", "yes": true, "no": false, "nothing": null}"#, nil),
        (#"{"zero": 0, "one": 1, "negative": -7, "large": 9223372036854775807}"#, nil),
        (#"{"decimal": 1.5, "tenth": 0.1, "small": 0.000001}"#, #"{"decimal": 1.5, "tenth": 0.1, "small": 1e-06}"#),
        // A number keeps its value, but not how it is written.
        (#"{"decimal": 1.50, "exponent": 1e3, "whole": 2.0}"#, #"{"decimal": 1.5, "exponent": 1000.0, "whole": 2.0}"#),
        (#"{"list": [null, {"a": [1, "x"]}], "empty": [], "object": {}}"#, nil)
    ] as [(String, String?)])
    func roundTrip(json: String, expected: String?) throws {
        let value = try LosslessJSONValue(parsing: Data(json.utf8))
        #expect(try LosslessJSONValue(firestoreValue: value.firestoreFields) == LosslessJSONValue(parsing: Data((expected ?? json).utf8)))
    }

    @Test(arguments: [
        #"{"a": [[1]]}"#, #"{"a": 1e999}"#, "[]", "1",
        // FHIR doesn't allow rounding, so a number that Firestore can't store exactly is an error too.
        #"{"a": 0.1234567890123456789}"#, #"{"a": 1.0000000000000001}"#, #"{"a": 2147483646.999999999}"#, #"{"a": 12345678901234567891}"#
    ])
    func resourceThatFirestoreCannotStoreIsAnError(json: String) throws {
        let value = try LosslessJSONValue(parsing: Data(json.utf8))
        #expect(throws: UnsupportedValue.self) {
            try value.firestoreFields
        }
    }

    /// The rest of a resource stays readable, so that the scheduler still knows to which task it belongs.
    @Test
    func valueThatJSONDoesNotHaveIsAnError() throws {
        for value in [Timestamp(), GeoPoint(latitude: 1, longitude: 2), Data(), Double.nan, Double.infinity] as [Any] {
            let fields: [String: Any] = ["id": "x", "list": [["a": value, "b": 1]]]
            #expect(throws: UnsupportedValue.self) {
                try LosslessJSONValue(firestoreValue: fields)
            }
            let readable = LosslessJSONValue(readableFirestoreValue: fields)
            #expect(try readable == LosslessJSONValue(parsing: Data(#"{"id": "x", "list": [{"a": null, "b": 1}]}"#.utf8)))
        }
    }

    /// Only the fields that are different are written.
    @Test
    func updates() throws {
        let before = #"{"status": "active", "repeat": {"period": {"start": "x"}, "frequency": 1.0}, "extension": [{"a": 1}], "other": [1]}"#
        let after = #"{"status": "revoked", "repeat": {"period": {"start": "x", "end": "y"}, "frequency": 1.0}, "extension": [{"a": 1}, {}], "other": [1], "new": {"a": 1}}"#
        let updates = try LosslessJSONValue(parsing: Data(before.utf8)).firestoreUpdates(to: LosslessJSONValue(parsing: Data(after.utf8)))
        #expect(Set(updates.keys) == [FieldPath(["status"]), FieldPath(["repeat", "period", "end"]), FieldPath(["extension"]), FieldPath(["new"])])
        #expect(updates[FieldPath(["repeat", "period", "end"])] as? String == "y")
        #expect((updates[FieldPath(["extension"])] as? [Any])?.count == 2)
    }
}
