//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FirebaseFirestore
import Foundation
import Testing


/// The security rules that the documentation gives to apps, which have to enforce B4 and B5 on the server.
@Suite(.enabled(if: FirestoreEmulator.isRunning, "These tests need the Firestore emulator."), .timeLimit(.minutes(1)))
struct SecurityRulesTests {
    /// The attempts run one after the other. A refused write interrupts the connection, and Firestore then sends all writes again that are on their way.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func rules() async throws {
        let device = try Device()
        for attempt in Self.attempts {
            let user = device.firestore.document("testUsers/\(UUID().uuidString)")
            let version = user.collection("schedulerServiceRequests").document("a")
            let completion = user.collection("schedulerTasks").document("c")
            try await version.setData(Self.version())
            try await completion.setData(Self.completion())
            do {
                try await attempt.write(version, completion)
                #expect(attempt.isAllowed, "\(attempt.name)")
            } catch {
                #expect(!attempt.isAllowed, "\(attempt.name): \(error)")
            }
        }
    }

    /// Only the owner can change tasks that are already stored, and only as the scheduler does. The documentation has these rules for the path of a user.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func usersOnlyChangeTheirOwnTasks() async throws {
        let owner = "owner-\(UUID().uuidString)"
        func version(status: String, title: String = "Title", end: String = "") -> String {
            #"""
            {
                "resourceType": {"stringValue": "ServiceRequest"}, "id": {"stringValue": "a"}, "status": {"stringValue": "\#(status)"},
                "code": {"mapValue": {"fields": {"text": {"stringValue": "\#(title)"}}}},
                "occurrenceTiming": {"mapValue": {"fields": {"repeat": {"mapValue": {"fields": {"boundsPeriod": {"mapValue": {"fields": {
                    "start": {"stringValue": "2027-01-04"}\#(end)
                }}}}}}}}}
            }
            """#
        }
        func completion(status: String, time: String = "2027-01-05T09:00:00Z") -> String {
            #"""
            {
                "resourceType": {"stringValue": "Task"}, "id": {"stringValue": "c"}, "status": {"stringValue": "\#(status)"},
                "lastModified": {"stringValue": "\#(time)"}
            }
            """#
        }
        let end = #", "end": {"stringValue": "2027-02-01"}"#
        // What is stored, what nobody may do, and what only the owner may do.
        let documents = [
            (
                path: "schedulerServiceRequests/a",
                stored: version(status: "active"),
                forbidden: version(status: "active", title: "Other"),
                allowed: version(status: "revoked", end: end)
            ),
            (
                path: "schedulerTasks/c",
                stored: completion(status: "completed"),
                forbidden: completion(status: "cancelled"),
                allowed: completion(status: "entered-in-error", time: "2027-01-06T09:00:00Z")
            )
        ]
        for document in documents {
            let path = "users/\(owner)/\(document.path)"
            try #require(try await FirestoreEmulator.send("PATCH", fields: document.stored, to: path, as: owner) == 200)
            for user in [nil, "stranger", owner] {
                let name = user == owner ? "the owner" : user ?? "nobody"
                let forbidden = try await FirestoreEmulator.send("PATCH", fields: document.forbidden, to: path, as: user)
                #expect(forbidden == 403, "\(name) changes something else in \(document.path)")
                let allowed = try await FirestoreEmulator.send("PATCH", fields: document.allowed, to: path, as: user)
                #expect(allowed == (user == owner ? 200 : 403), "\(name) changes \(document.path)")
            }
            // Firestore can send a write twice, but only for its own user.
            for user in [nil, "stranger", owner] {
                let repeated = try await FirestoreEmulator.send("PATCH", fields: document.allowed, to: path, as: user)
                #expect(repeated == (user == owner ? 200 : 403), "\(user ?? "nobody") changes \(document.path) again")
            }
        }
    }

    /// Only the owner of a document can read and write the tasks. The other tests use a path that needs no account.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func usersOnlyHaveAccessToTheirOwnTasks() async throws {
        let owner = "owner-\(UUID().uuidString)"
        let documents = [
            "schedulerServiceRequests/a": #"{"resourceType": {"stringValue": "ServiceRequest"}, "id": {"stringValue": "a"}, "status": {"stringValue": "active"}}"#,
            "schedulerTasks/c": #"{"resourceType": {"stringValue": "Task"}, "id": {"stringValue": "c"}, "status": {"stringValue": "completed"}}"#
        ]
        for (path, fields) in documents {
            for user in [nil, "stranger", owner] {
                let isOwner = user == owner
                let write = try await FirestoreEmulator.send("PATCH", fields: fields, to: "users/\(owner)/\(path)", as: user)
                #expect(write == (isOwner ? 200 : 403), "\(user ?? "nobody") writes \(path)")
                let read = try await FirestoreEmulator.send("GET", to: "users/\(owner)/\(path)", as: user)
                #expect(read == (isOwner ? 200 : 403), "\(user ?? "nobody") reads \(path)")
            }
            // The general rule for the user's documents must not allow what the scheduler's rules forbid.
            #expect(try await FirestoreEmulator.send("DELETE", to: "users/\(owner)/\(path)", as: owner) == 403)
        }
        for path in ["", "/answers/1", "/health/1/samples/2"] {
            for user in [nil, "stranger", owner] {
                let write = try await FirestoreEmulator.send("PATCH", fields: #"{"a": {"integerValue": "1"}}"#, to: "users/\(owner)\(path)", as: user)
                #expect(write == (user == owner ? 200 : 403), "\(user ?? "nobody") writes \(path)")
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension SecurityRulesTests {
    /// A write that a device could try.
    struct Attempt: Sendable {
        let name: String
        let isAllowed: Bool
        let write: @Sendable (_ version: DocumentReference, _ completion: DocumentReference) async throws -> Void

        init(_ name: String, isAllowed: Bool, write: @escaping @Sendable (DocumentReference, DocumentReference) async throws -> Void) {
            self.name = name
            self.isAllowed = isAllowed
            self.write = write
        }
    }

    private static let lastDay = "occurrenceTiming.repeat.boundsPeriod.end"
    private static let endedByURL = "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-ended-by"

    /// Every attempt starts with an active version `a` and a completion `c`.
    static let attempts: [Attempt] = [
        // Ending
        Attempt("End a version", isAllowed: true) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "extension": extensions(mark())])
        },
        Attempt("End a version without a mark", isAllowed: true) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01"])
        },
        Attempt("Void a version", isAllowed: true) { version, _ in
            try await version.updateData(["status": "entered-in-error", "extension": extensions(mark())])
        },
        Attempt("End a version without a last day", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked"])
        },
        Attempt("Void a version with a last day", isAllowed: false) { version, _ in
            try await version.updateData(["status": "entered-in-error", lastDay: "2027-02-01"])
        },
        Attempt("Change the last day of an active version", isAllowed: false) { version, _ in
            try await version.updateData([lastDay: "2027-02-01"])
        },
        Attempt("Add only a mark", isAllowed: false) { version, _ in
            try await version.updateData(["extension": extensions(mark())])
        },
        Attempt("End a version twice", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01"])
            try await version.updateData(["status": "revoked", lastDay: "2027-03-01"])
        },
        Attempt("Void a version that has ended", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01"])
            try await version.updateData(["status": "entered-in-error"])
        },
        Attempt("Make a version active again", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01"])
            try await version.updateData(["status": "active"])
        },
        Attempt("Use another status", isAllowed: false) { version, _ in
            try await version.updateData(["status": "completed", lastDay: "2027-02-01"])
        },
        Attempt("Change the title while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "code.text": "Other"])
        },
        Attempt("Change the first day while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "occurrenceTiming.repeat.boundsPeriod.start": "2027-01-05"])
        },
        Attempt("Change the frequency while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "occurrenceTiming.repeat.frequency": 2])
        },
        Attempt("Add something else to the schedule while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "occurrenceTiming.code": "x"])
        },
        Attempt("Remove an extension while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "extension": [mark()]])
        },
        Attempt("Change an extension while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "extension": [mark("https://example.org/y"), mark()]])
        },
        Attempt("Add another extension while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "extension": extensions(mark("https://example.org/y"))])
        },
        Attempt("Add two marks while ending", isAllowed: false) { version, _ in
            try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "extension": extensions(mark(), mark())])
        },
        // Undoing
        Attempt("Undo a completion", isAllowed: true) { _, completion in
            try await completion.updateData(["status": "entered-in-error", "lastModified": "2027-01-05T09:00:00+01:00"])
        },
        Attempt("Undo a completion without a time", isAllowed: false) { _, completion in
            try await completion.updateData(["status": "entered-in-error", "lastModified": FieldValue.delete()])
        },
        Attempt("Undo a completion with a time that isn't FHIR", isAllowed: false) { _, completion in
            try await completion.updateData(["status": "entered-in-error", "lastModified": FieldValue.serverTimestamp()])
        },
        Attempt("Undo a completion twice", isAllowed: false) { _, completion in
            try await completion.updateData(["status": "entered-in-error", "lastModified": "2027-01-05T09:00:00+01:00"])
            try await completion.updateData(["status": "entered-in-error", "lastModified": "2027-01-06T09:00:00+01:00"])
        },
        Attempt("Change the result of a completion", isAllowed: false) { _, completion in
            try await completion.updateData(["output": []])
        },
        Attempt("Change the result while undoing", isAllowed: false) { _, completion in
            try await completion.updateData(["status": "entered-in-error", "output": []])
        },
        Attempt("Cancel a completion", isAllowed: false) { _, completion in
            try await completion.updateData(["status": "cancelled"])
        },
        // Skipping
        Attempt("Skip an occurrence", isAllowed: true) { _, completion in
            try await completion.parent.document("d").setData(Self.completion("d", status: "cancelled"))
        },
        Attempt("Undo skipping an occurrence", isAllowed: true) { _, completion in
            try await completion.parent.document("d").setData(Self.completion("d", status: "cancelled"))
            try await completion.parent.document("d").updateData(["status": "entered-in-error", "lastModified": "2027-01-05T09:00:00+01:00"])
        },
        Attempt("Complete an occurrence by changing that it was skipped", isAllowed: false) { _, completion in
            try await completion.parent.document("d").setData(Self.completion("d", status: "cancelled"))
            try await completion.parent.document("d").updateData(["status": "completed"])
        },
        Attempt("Close an occurrence as failed", isAllowed: false) { _, completion in
            try await completion.parent.document("d").setData(Self.completion("d", status: "failed"))
        },
        // Creating and deleting
        Attempt("Create a version", isAllowed: true) { version, _ in
            try await version.parent.document("b").setData(Self.version("b"))
        },
        Attempt("Create a completion", isAllowed: true) { _, completion in
            try await completion.parent.document("d").setData(Self.completion("d"))
        },
        Attempt("Overwrite a version", isAllowed: false) { version, _ in
            try await version.setData(Self.version().merging(["code": ["text": "Other"]]) { $1 })
        },
        // Firestore sends a write again if the connection breaks before the answer arrives.
        Attempt("Create the same version again", isAllowed: true) { version, _ in
            try await version.setData(Self.version())
        },
        Attempt("End a version again in the same way", isAllowed: true) { version, _ in
            for _ in 0..<2 {
                try await version.updateData(["status": "revoked", lastDay: "2027-02-01", "extension": extensions(mark())])
            }
        },
        Attempt("Replace a version again in the same way", isAllowed: true) { version, _ in
            for _ in 0..<2 {
                try await end(version, change: "x", replacingWith: "b")
            }
        },
        // The other device has ended the task on the same day and for the same revision, but without a new version (B9).
        Attempt("Replace a version that another device has only ended", isAllowed: false) { version, _ in
            try await end(version, change: "y")
            try await end(version, change: "x", replacingWith: "b")
        },
        Attempt("Create the same completion again", isAllowed: true) { _, completion in
            try await completion.setData(Self.completion())
        },
        Attempt("Undo a completion again in the same way", isAllowed: true) { _, completion in
            for _ in 0..<2 {
                try await completion.updateData(["status": "entered-in-error", "lastModified": "2027-01-05T09:00:00+01:00"])
            }
        },
        Attempt("Overwrite a completion", isAllowed: false) { _, completion in
            try await completion.setData(Self.completion().merging(["output": []]) { $1 })
        },
        Attempt("Create a version that has ended", isAllowed: false) { version, _ in
            try await version.parent.document("b").setData(Self.version("b", status: "revoked"))
        },
        Attempt("Create a completion that was undone", isAllowed: false) { _, completion in
            try await completion.parent.document("d").setData(Self.completion("d", status: "entered-in-error"))
        },
        Attempt("Create a version with another id", isAllowed: false) { version, _ in
            try await version.parent.document("b").setData(Self.version("x"))
        },
        Attempt("Create a completion among the versions", isAllowed: false) { version, _ in
            try await version.parent.document("d").setData(Self.completion("d"))
        },
        Attempt("Delete a version", isAllowed: false) { version, _ in
            try await version.delete()
        },
        Attempt("Delete a completion", isAllowed: false) { _, completion in
            try await completion.delete()
        }
    ]

    private static func mark(_ url: String = endedByURL, change: String = "x") -> [String: Any] {
        ["url": url, "extension": [["url": "run", "valuePositiveInt": 1], ["url": "change", "valueId": change]]]
    }

    /// Ends the version, and replaces it with a new one if there is an id.
    private static func end(_ version: DocumentReference, change: String, replacingWith id: String? = nil) async throws {
        let batch = version.firestore.batch()
        batch.updateData(["status": "revoked", lastDay: "2027-02-01", "extension": extensions(mark(change: change))], forDocument: version)
        if let id {
            batch.setData(Self.version(id), forDocument: version.parent.document(id))
        }
        try await batch.commit()
    }

    private static func extensions(_ added: [String: Any]...) -> [[String: Any]] {
        [["url": "https://example.org/x", "valueDecimal": 1.5]] + added
    }

    private static func version(_ id: String = "a", status: String = "active") -> [String: Any] {
        [
            "resourceType": "ServiceRequest", "id": id, "status": status, "extension": extensions(), "code": ["text": "Title"],
            "occurrenceTiming": ["repeat": ["boundsPeriod": ["start": "2027-01-04"], "frequency": 1, "period": 1, "periodUnit": "d"]]
        ]
    }

    private static func completion(_ id: String = "c", status: String = "completed") -> [String: Any] {
        ["resourceType": "Task", "id": id, "status": status, "lastModified": "2027-01-04T09:00:00+01:00", "output": [["valueReference": ["reference": "x"]]]]
    }
}
