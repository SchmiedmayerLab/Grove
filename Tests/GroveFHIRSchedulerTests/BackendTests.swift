//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveFHIRScheduler
import ModelsR4
import Testing


/// Checks the guarantees B1 to B9 of `docs/fhir-scheduler/backends.md` for every backend that keeps its data on the device.
@Suite(.timeLimit(.minutes(1)))
struct BackendTests {
    enum Kind: CaseIterable {
        case inMemory
        case onDevice
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private struct Fixture: ~Copyable {
        let kind: Kind
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let subject = "Patient/x"

        /// The only file in the directory.
        var file: URL {
            get throws {
                let files = try FileManager.default.contents(of: directory)
                #expect(files.count == 1)
                return try #require(files.first)
            }
        }

        func makeBackend(subject: String = "Patient/x") -> any SchedulerBackend {
            switch kind {
            case .inMemory: InMemorySchedulerBackend(subject: subject)
            case .onDevice: OnDeviceSchedulerBackend(subject: subject, directory: directory)
            }
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let revision = TaskSetRevision(set: "https://example.org/set", run: 1, revision: 2)

    /// A version with a field and an extension that the scheduler doesn't know.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func version(_ id: String, title: String = "Title") throws -> ServiceRequest {
        let json = #"""
        {
            "resourceType": "ServiceRequest", "id": "\#(id)", "status": "active", "intent": "order", "priority": "urgent", "code": {"text": "\#(title)"},
            "extension": [{"url": "https://example.org/unknown", "valueDecimal": 1.5}],
            "identifier": [{"system": "https://example.org/tasks", "value": "x"}], "subject": {"reference": "Patient/x"},
            "occurrenceTiming": {"repeat": {"boundsPeriod": {"start": "2027-01-04"}, "frequency": 1, "period": 1, "periodUnit": "d"}},
            "authoredOn": "2027-01-04T08:00:00.120+05:30"
        }
        """#
        return try JSONDecoder().decode(ServiceRequest.self, from: Data(json.utf8))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func completion(_ id: String) -> ModelsR4.Task {
        ModelsR4.Task(
            completing: TaskOccurrence.ID(task: TaskIdentifier(system: "https://example.org/tasks", value: "x"), date: "2027-01-04", time: nil),
            id: id,
            versionID: "a",
            subject: "Patient/x",
            at: "2027-01-04T09:12:05+01:00",
            result: nil
        )
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func summary(_ snapshot: SchedulerSnapshot) -> [String] {
        let versions = snapshot.serviceRequests.map { "\($0.id?.value?.string ?? "") \($0.status.value?.rawValue ?? "")" }
        let tasks = snapshot.tasks.map { "\($0.id?.value?.string ?? "") \($0.status.value?.rawValue ?? "")" }
        return (versions + tasks).sorted()
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func changesAreVisibleAtOnce(kind: Kind) async throws {
        let fixture = Fixture(kind: kind)
        let backend = fixture.makeBackend()
        #expect(Self.summary(try await backend.catchUp()).isEmpty)
        #expect(Self.summary(try await backend.save([.create(try Self.version("a"))])) == ["a active"])
        #expect(Self.summary(try await backend.save([.complete(Self.completion("c"))])) == ["a active", "c completed"])
        let snapshot = try await backend.save([
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: Self.revision),
            .create(try Self.version("b"))
        ])
        #expect(Self.summary(snapshot) == ["a revoked", "b active", "c completed"])
        #expect(Self.summary(try await backend.catchUp()) == Self.summary(snapshot))
        #expect(Self.summary(try await backend.save([.void(serviceRequest: "b", revision: Self.revision)])) == ["a revoked", "b entered-in-error", "c completed"])
        let undone = try await backend.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00+01:00"))])
        #expect(Self.summary(undone) == ["a revoked", "b entered-in-error", "c entered-in-error"])
        #expect(undone.isCaughtUp)
        #expect(undone.unconfirmed.isEmpty)
    }

    /// Changes that must have no effect, because the resource exists or its status has changed already (B4 and B5).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func refusedChangesHaveNoEffectAndAreReported(kind: Kind) async throws {
        let fixture = Fixture(kind: kind)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try Self.version("a"))])
        try await backend.save([.create(try Self.version("b"))])
        try await backend.save([.end(serviceRequest: "a", lastDay: "2027-02-01", revision: Self.revision)])
        try await backend.save([.complete(Self.completion("c"))])
        try await backend.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00+01:00"))])
        let before = try await backend.catchUp()
        let time: DateTime = "2027-01-06T10:00:00+01:00"
        let refused: [[SchedulerChange]] = [
            [.create(try Self.version("a", title: "Other"))],
            [.complete(Self.completion("c"))],
            [.end(serviceRequest: "a", lastDay: "2027-01-10", revision: Self.revision)],
            [.void(serviceRequest: "a", revision: Self.revision)],
            [.undo(task: "c", at: time)],
            [.end(serviceRequest: "missing", lastDay: "2027-01-10", revision: Self.revision)],
            [.undo(task: "missing", at: time)],
            // A resource without an id could never be found again.
            [.create(try Self.version(""))],
            // One change without an effect keeps the others from being stored (B9).
            [.create(try Self.version("new")), .end(serviceRequest: "a", lastDay: "2027-01-10", revision: Self.revision)],
            [.end(serviceRequest: "b", lastDay: "2027-01-10", revision: Self.revision), .create(try Self.version("a"))]
        ]
        var updates = backend.updates().makeAsyncIterator()
        for changes in refused {
            let snapshot = try await backend.save(changes)
            #expect(Set(snapshot.serviceRequests) == Set(before.serviceRequests))
            #expect(Set(snapshot.tasks) == Set(before.tasks))
            while true {
                if case .problem(.refused(let reported, _)) = await updates.next() {
                    #expect(reported == changes)
                    break
                }
            }
        }
    }

    /// Only the listed fields change, and nothing that the scheduler doesn't know gets lost (B6).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unknownFieldsAreKept() throws {
        var store = ResourceStore()
        let version = #"""
        {
            "resourceType": "ServiceRequest", "id": "a", "status": "active", "unknownField": {"value": 1.50},
            "extension": [{"url": "https://example.org/unknown", "valueDecimal": 1.50, "future": true}],
            "occurrenceTiming": {"unknown": [1], "repeat": {"boundsPeriod": {"start": "2027-01-04", "_start": {"id": "x"}}}},
            "authoredOn": "2027-01-04T08:00:00.120+05:30"
        }
        """#
        let completion = #"{"resourceType": "Task", "id": "c", "status": "completed", "lastModified": "2027-01-04T08:00:00.10+05:30", "future": [null]}"#
        for json in [version, completion] {
            store.load(try LosslessJSONValue(parsing: Data(json.utf8)))
        }
        try store.apply([.end(serviceRequest: "a", lastDay: "2027-02-01", revision: Self.revision)])
        try store.apply([.undo(task: "c", at: DateTime("2027-01-05T10:00:00.5-03:30"))])
        let expectedVersion = #"""
        {
            "resourceType": "ServiceRequest", "id": "a", "status": "revoked", "unknownField": {"value": 1.50},
            "extension": [
                {"url": "https://example.org/unknown", "valueDecimal": 1.50, "future": true},
                {"url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-ended-by", "extension": [
                    {"url": "set", "valueUri": "https://example.org/set"}, {"url": "run", "valuePositiveInt": 1}, {"url": "revision", "valueUnsignedInt": 2}
                ]}
            ],
            "occurrenceTiming": {"unknown": [1], "repeat": {"boundsPeriod": {"start": "2027-01-04", "_start": {"id": "x"}, "end": "2027-02-01"}}},
            "authoredOn": "2027-01-04T08:00:00.120+05:30"
        }
        """#
        let expectedCompletion = completion
            .replacing("completed", with: "entered-in-error")
            .replacing("2027-01-04T08:00:00.10+05:30", with: "2027-01-05T10:00:00.5-03:30")
        #expect(store.json(of: "ServiceRequest/a") == (try LosslessJSONValue(parsing: Data(expectedVersion.utf8))))
        #expect(store.json(of: "Task/c") == (try LosslessJSONValue(parsing: Data(expectedCompletion.utf8))))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func everySubscriberGetsASnapshotAtFirstAndAfterEveryChange(kind: Kind) async throws {
        let fixture = Fixture(kind: kind)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try Self.version("a"))])
        // The first stream stays open while the second one is used.
        let first = backend.updates()
        for updates in [first, nil] {
            var iterator = (updates ?? backend.updates()).makeAsyncIterator()
            guard case .snapshot(let snapshot) = await iterator.next() else {
                Issue.record("The first update isn't a snapshot.")
                return
            }
            #expect(Self.summary(snapshot).contains("a active"))
            let id = UUID().uuidString
            let saved = try await backend.save([.create(try Self.version(id))])
            guard case .snapshot(let next) = await iterator.next() else {
                Issue.record("The second update isn't a snapshot.")
                return
            }
            #expect(next.number == saved.number)
            #expect(next.number > snapshot.number)
            #expect(Self.summary(next).contains("\(id) active"))
        }
    }

    // MARK: Files

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func dataSurvivesARestart() async throws {
        let fixture = Fixture(kind: .onDevice)
        let before = try await { (backend: any SchedulerBackend) in
            try await backend.save([.create(try Self.version("a", title: "Line 1\\nLine 2 — ü \\u2028"))])
            try await backend.save([.create(try Self.version("b")), .end(serviceRequest: "a", lastDay: "2027-02-01", revision: Self.revision)])
            return try await backend.save([.complete(Self.completion("c"))])
        }(fixture.makeBackend())
        let after = try await fixture.makeBackend().catchUp()
        #expect(Set(after.serviceRequests) == Set(before.serviceRequests))
        #expect(Set(after.tasks) == Set(before.tasks))
        #expect(after.undecodable.isEmpty)
        #expect(after.serviceRequests.count == 2)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func usersAreSeparated() async throws {
        let fixture = Fixture(kind: .onDevice)
        try await fixture.makeBackend(subject: "Patient/1").save([.create(try Self.version("a"))])
        #expect(try await fixture.makeBackend(subject: "Patient/2").catchUp().serviceRequests.isEmpty)
        #expect(try await fixture.makeBackend(subject: "Patient/1").catchUp().serviceRequests.count == 1)
    }

    /// Every line is a FHIR resource (R1), and a call that was interrupted leaves nothing behind (B9).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func interruptedCallIsIgnored() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try Self.version("a"))])
        try await backend.save([.create(try Self.version("b")), .end(serviceRequest: "a", lastDay: "2027-02-01", revision: Self.revision)])
        let file = try fixture.file
        let data = try Data(contentsOf: file)
        let lines = data.split(separator: UInt8(ascii: "\n"))
        #expect(lines.count == 2)
        for line in lines {
            _ = try JSONDecoder().decode(ModelsR4.Bundle.self, from: Data(line))
        }
        let firstLine = try #require(lines.first).count + 1
        for length in [firstLine, firstLine + 1, firstLine + 200, data.count - 1] {
            try data.prefix(length).write(to: file)
            let backend = fixture.makeBackend()
            #expect(Self.summary(try await backend.catchUp()) == ["a active"], "\(length)")
            // The rest of the interrupted call must not damage the next one.
            try await backend.save([.create(try Self.version("c"))])
            #expect(Self.summary(try await fixture.makeBackend().catchUp()) == ["a active", "c active"], "\(length)")
        }
    }

    /// A damaged file is never treated as empty, because the user's data would be overwritten.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        #"{"resourceType": "#,
        #"{"resourceType": "Bundle", "type": "collection", "entry": [{"resource": {"resourceType": "Task"}}]}"#,
        #"{"resourceType": "Bundle", "type": "collection", "entry": [{}]}"#,
        #"{"resourceType": "Bundle", "type": "collection"}"#,
        #"{"resourceType": "Task", "id": "x"}"#,
        #"{"resourceType": "List", "entry": []}"#,
        "[]"
    ])
    func damagedFileIsLeftAsItIs(damage: String) async throws {
        for isLastLine in [false, true] {
            let fixture = Fixture(kind: .onDevice)
            try await fixture.makeBackend().save([.create(try Self.version("a"))])
            let file = try fixture.file
            let line = try Data(contentsOf: file)
            let damaged = isLastLine ? line + Data((damage + "\n").utf8) : Data((damage + "\n").utf8) + line
            try damaged.write(to: file)
            let backend = fixture.makeBackend()
            await #expect(throws: (any Error).self) {
                try await backend.catchUp()
            }
            await #expect(throws: (any Error).self) {
                try await backend.save([.create(try Self.version("b"))])
            }
            #expect(try Data(contentsOf: file) == damaged)
            var updates = backend.updates().makeAsyncIterator()
            guard case .problem(.disconnected) = await updates.next() else {
                Issue.record("The damaged file isn't reported.")
                return
            }
        }
    }

    /// The device can be locked when the system starts the app in the background.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func fileThatCannotBeOpenedIsReadLater() async throws {
        let fixture = Fixture(kind: .onDevice)
        try await fixture.makeBackend().save([.create(try Self.version("a"))])
        let file = try fixture.file
        let backend = fixture.makeBackend()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        await #expect(throws: (any Error).self) {
            try await backend.save([.create(try Self.version("b"))])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(Self.summary(try await backend.catchUp()) == ["a active"])
    }

    /// If the directory can't be opened, it looks as if there was no file.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func directoryThatCannotBeOpenedIsNotEmpty() async throws {
        let fixture = Fixture(kind: .onDevice)
        try await fixture.makeBackend().save([.create(try Self.version("a"))])
        let backend = fixture.makeBackend()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.directory.path)
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.directory.path)
        #expect(Self.summary(try await backend.save([.create(try Self.version("b"))])) == ["a active", "b active"])
        #expect(Self.summary(try await fixture.makeBackend().catchUp()) == ["a active", "b active"])
    }

    /// A call that fails stores nothing, and doesn't keep later ones from working.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func callThatCannotBeStoredThrows() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try Self.version("a"))])
        let file = try fixture.file
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        await #expect(throws: (any Error).self) {
            try await backend.save([.create(try Self.version("b"))])
        }
        #expect(Self.summary(try await backend.catchUp()) == ["a active"])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // What a write that failed halfway has left behind is removed.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"resourceType\": \"Bun".utf8))
        try handle.close()
        #expect(Self.summary(try await backend.save([.create(try Self.version("c"))])) == ["a active", "c active"])
        #expect(Self.summary(try await fixture.makeBackend().catchUp()) == ["a active", "c active"])
    }

    /// The app can delete the directory without telling the backend.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletedFileIsWrittenAgainCompletely() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try Self.version("a"))])
        try await backend.save([.create(try Self.version("b"))])
        try FileManager.default.removeItem(at: fixture.directory)
        try await backend.save([.complete(Self.completion("c"))])
        #expect(Self.summary(try await fixture.makeBackend().catchUp()) == ["a active", "b active", "c completed"])
    }

    /// Several calls at the same time, also while the file is still being read.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func simultaneousCalls() async throws {
        let fixture = Fixture(kind: .onDevice)
        try await fixture.makeBackend().save([.create(try Self.version("a"))])
        let backend = fixture.makeBackend()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                let change = SchedulerChange.complete(Self.completion("c\(index)"))
                group.addTask {
                    try await backend.save([change])
                }
            }
            try await group.waitForAll()
        }
        #expect(try await backend.catchUp().tasks.count == 50)
        #expect(try await fixture.makeBackend().catchUp().tasks.count == 50)
        #expect(try await fixture.makeBackend().catchUp().serviceRequests.count == 1)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletingAllData() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = OnDeviceSchedulerBackend(subject: "Patient/x", directory: fixture.directory)
        _ = try await backend.save([.create(try Self.version("a"))])
        var updates = backend.updates().makeAsyncIterator()
        guard case .snapshot(let before) = await updates.next() else {
            Issue.record("The first update isn't a snapshot.")
            return
        }
        try await backend.deleteAllData()
        guard case .snapshot(let after) = await updates.next() else {
            Issue.record("Deleting the data isn't reported.")
            return
        }
        #expect(after.serviceRequests.isEmpty)
        #expect(after.number > before.number)
        #expect(try await backend.catchUp().serviceRequests.isEmpty)
        #expect(try FileManager.default.contents(of: fixture.directory).isEmpty)
        _ = try await backend.save([.create(try Self.version("b"))])
        #expect(Self.summary(try await fixture.makeBackend().catchUp()) == ["b active"])
    }
}
