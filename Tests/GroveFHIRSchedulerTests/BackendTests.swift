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
import GroveFHIRSchedulerTesting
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

        func makeBackend(subject: String = "Patient/x") -> any FHIRScheduler.Backend {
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
    @Test(arguments: Kind.allCases, BackendContract.allCases)
    func contract(kind: Kind, contract: BackendContract) async throws {
        guard kind == .onDevice || contract != .dataSurvivesARestart else {
            return
        }
        let fixture = Fixture(kind: kind)
        var backends: [String: any FHIRScheduler.Backend] = [:]
        try await contract.check { subject in
            // The data in memory only exists as long as the backend.
            let backend = kind == .inMemory ? backends[subject] : nil
            backends[subject] = backend ?? fixture.makeBackend(subject: subject)
            return try #require(backends[subject])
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
        try store.apply([.end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change)])
        try store.apply([.undo(task: "c", at: DateTime("2027-01-05T10:00:00.5-03:30"))])
        let expectedVersion = #"""
        {
            "resourceType": "ServiceRequest", "id": "a", "status": "revoked", "unknownField": {"value": 1.50},
            "extension": [
                {"url": "https://example.org/unknown", "valueDecimal": 1.50, "future": true},
                {"url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-ended-by", "extension": [
                    {"url": "set", "valueUri": "https://example.org/set"}, {"url": "run", "valuePositiveInt": 1}, {"url": "revision", "valueUnsignedInt": 2},
                    {"url": "change", "valueId": "7a1f3c52-9d0e-4b7c-8a64-2f5e1b9c3d70"}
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

    // MARK: Files

    /// Every line is a FHIR resource (R1), and a call that was interrupted leaves nothing behind (B9).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func interruptedCallIsIgnored() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try BackendContract.version("a"))])
        try await backend.save([.create(try BackendContract.version("b")), .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change)])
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
            #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"], "\(length)")
            // The rest of the interrupted call must not damage the next one.
            try await backend.save([.create(try BackendContract.version("c"))])
            #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["a active", "c active"], "\(length)")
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
            try await fixture.makeBackend().save([.create(try BackendContract.version("a"))])
            let file = try fixture.file
            let line = try Data(contentsOf: file)
            let damaged = isLastLine ? line + Data((damage + "\n").utf8) : Data((damage + "\n").utf8) + line
            try damaged.write(to: file)
            let backend = fixture.makeBackend()
            await #expect(throws: (any Error).self) {
                try await backend.catchUp()
            }
            await #expect(throws: (any Error).self) {
                try await backend.save([.create(try BackendContract.version("b"))])
            }
            #expect(try Data(contentsOf: file) == damaged)
            var updates = backend.updates().makeAsyncIterator()
            guard case .disconnected = await updates.next() else {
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
        try await fixture.makeBackend().save([.create(try BackendContract.version("a"))])
        let file = try fixture.file
        let backend = fixture.makeBackend()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        await #expect(throws: (any Error).self) {
            try await backend.save([.create(try BackendContract.version("b"))])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
    }

    /// If the directory can't be opened, it looks as if there was no file.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func directoryThatCannotBeOpenedIsNotEmpty() async throws {
        let fixture = Fixture(kind: .onDevice)
        try await fixture.makeBackend().save([.create(try BackendContract.version("a"))])
        let backend = fixture.makeBackend()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.directory.path)
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.directory.path)
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("b"))])) == ["a active", "b active"])
        #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["a active", "b active"])
    }

    /// A call that fails stores nothing, and doesn't keep later ones from working.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func callThatCannotBeStoredThrows() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try BackendContract.version("a"))])
        let file = try fixture.file
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        await #expect(throws: (any Error).self) {
            try await backend.save([.create(try BackendContract.version("b"))])
        }
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // What a write that failed halfway has left behind is removed.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"resourceType\": \"Bun".utf8))
        try handle.close()
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("c"))])) == ["a active", "c active"])
        #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["a active", "c active"])
    }

    /// The app can delete the directory without telling the backend.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletedFileIsWrittenAgainCompletely() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = fixture.makeBackend()
        try await backend.save([.create(try BackendContract.version("a"))])
        try await backend.save([.create(try BackendContract.version("b"))])
        try FileManager.default.removeItem(at: fixture.directory)
        try await backend.save([.complete(try BackendContract.completion("c"))])
        #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["a active", "b active", "c completed"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletingAllData() async throws {
        let fixture = Fixture(kind: .onDevice)
        let backend = OnDeviceSchedulerBackend(subject: "Patient/x", directory: fixture.directory)
        _ = try await backend.save([.create(try BackendContract.version("a"))])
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
        #expect(after.generation > before.generation)
        #expect(try await backend.catchUp().serviceRequests.isEmpty)
        #expect(try FileManager.default.contents(of: fixture.directory).isEmpty)
        _ = try await backend.save([.create(try BackendContract.version("b"))])
        #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["b active"])
    }
}
