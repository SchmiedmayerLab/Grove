//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GRDB
import GroveFHIRContract
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
import GroveFHIRStore
import ModelsR4
import Testing


/// Checks the guarantees B1 to B9 of `docs/fhir-scheduler/backends.md` for the backend on the device.
@Suite(.timeLimit(.minutes(1)))
struct BackendTests {
    enum Kind: CaseIterable {
        case inMemory
        case onDisk
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private struct Fixture: ~Copyable {
        let kind: Kind
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        /// The only database in the directory.
        var file: URL {
            get throws {
                let files = try FileManager.default.contents(of: directory).filter { $0.pathExtension == "sqlite" }
                #expect(files.count == 1)
                return try #require(files.first)
            }
        }

        /// Changes the database without the backend.
        func execute(_ sql: String) throws {
            try DatabaseQueue(path: file.path).write { try $0.execute(sql: sql) }
        }

        func makeBackend(subject: String = "Patient/x") -> OnDeviceSchedulerBackend {
            OnDeviceSchedulerBackend(subject: subject, persistence: kind == .inMemory ? .inMemory : .onDisk(directory: directory))
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases, BackendContract.allCases)
    func contract(kind: Kind, contract: BackendContract) async throws {
        guard kind == .onDisk || contract != .dataSurvivesARestart else {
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

    // MARK: Databases

    /// The database keeps what FHIRModels doesn't know, also if a version ends or a completion is undone (B6).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unknownFieldsAreKeptInTheDatabase() async throws {
        let fixture = Fixture(kind: .onDisk)
        let backend = fixture.makeBackend()
        var expected = ResourceStore()
        var resources = [
            try LosslessJSONValue(encoding: BackendContract.version("a")),
            try LosslessJSONValue(encoding: BackendContract.version("b")),
            try LosslessJSONValue(encoding: BackendContract.completion("c"))
        ]
        for index in resources.indices {
            resources[index]["future"] = try LosslessJSONValue(parsing: Data(#"{"list": [1.50, null, {}], "text": "ä"}"#.utf8))
            expected.load(resources[index])
        }
        try await FHIRStore(backend.persistence.get()).update { [resources] transaction in
            try transaction.save(resources.map { try FHIRStore.Resource(json: $0.canonicalBytes()) })
        }
        let changes: [FHIRScheduler.Change] = [
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change),
            .void(serviceRequest: "b", revision: BackendContract.revision, change: BackendContract.change),
            .undo(task: "c", at: "2027-01-05T10:00:00+01:00")
        ]
        _ = try await backend.save(changes)
        // `unknownFieldsAreKept` checks these rules.
        try expected.apply(changes)
        let stored = try await FHIRStore(.file(fixture.file)).resources(changedAfter: 0)
        #expect(Set(try stored.map { try LosslessJSONValue(parsing: $0.json).canonicalBytes() }) == Set(expected.allResources.map { $0.canonicalBytes() }))
        #expect(stored.count == 3)
    }

    /// The database can contain other resources too. They aren't a mistake, and nothing happens to them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func otherResourcesAreLeftAsTheyAre() async throws {
        let fixture = Fixture(kind: .onDisk)
        let backend = fixture.makeBackend()
        let observation = try FHIRStore.Resource(json: Data(#"{"resourceType": "Observation", "id": "a", "status": "final"}"#.utf8))
        try await FHIRStore(backend.persistence.get()).update { try $0.save([observation]) }
        let snapshot = try await backend.save([.create(try BackendContract.version("a"))])
        #expect(BackendContract.summary(snapshot) == ["a active"])
        #expect(snapshot.undecodable.isEmpty)
        #expect(try await FHIRStore(.file(fixture.file)).resources(changedAfter: 0, types: ["Observation"]).map(\.json) == [observation.json])
    }

    /// Everything in the database is a FHIR resource (R1).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func storedResourcesAreFHIR() async throws {
        let fixture = Fixture(kind: .onDisk)
        let version = try BackendContract.version("a")
        let completion = try BackendContract.completion("c")
        _ = try await fixture.makeBackend().save([.create(version), .complete(completion)])
        // With another name, an app wouldn't find the data that it has already stored.
        #expect(try fixture.file.lastPathComponent == "1298cec420e0f9c1a2c9a69f21ca6784.sqlite")
        let stored = try await FHIRStore(.file(fixture.file)).resources(changedAfter: 0)
        #expect(stored.map(\.type) == ["ServiceRequest", "Task"])
        #expect(try stored.first?.decoded(as: ServiceRequest.self) == version)
        #expect(try stored.last?.decoded(as: ModelsR4.Task.self) == completion)
    }

    /// The names that an app gets without any settings. With others, it wouldn't find the data that it has already stored.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(.enabled(if: Bundle.main.bundleIdentifier != nil, "The place depends on the bundle identifier of the app."))
    func defaultPlace() async throws {
        let app = try #require(Bundle.main.bundleIdentifier)
        for backend in [OnDeviceSchedulerBackend(), OnDeviceSchedulerBackend(persistence: .onDisk)] {
            #expect(backend.subject == "Patient/local")
            guard case .file(let file) = try await backend.persistence.get() else {
                Issue.record("The data is only in memory.")
                return
            }
            #expect(file.path == URL.applicationSupportDirectory.path + "/\(app)/FHIRTasks/bd88792c2199f56459ef2da7cd6f00c7.sqlite")
        }
    }

    /// A caller that doesn't wait any more, such as a view that has disappeared, doesn't make the data look unreadable.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func cancelledCallersGetTheirAnswer(kind: Kind) async throws {
        let fixture = Fixture(kind: kind)
        let backend = fixture.makeBackend()
        let change = FHIRScheduler.Change.create(try BackendContract.version("a"))
        let saving = _Concurrency.Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await backend.save([change])
        }
        #expect(BackendContract.summary(try await saving.value) == ["a active"])
        let reading = _Concurrency.Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await backend.catchUp()
        }
        #expect(BackendContract.summary(try await reading.value) == ["a active"])
    }

    /// Two backends for the same data aren't supported yet, but nothing may get lost if it happens (B1, B4, B5).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func secondBackendForTheSameDatabase() async throws {
        let fixture = Fixture(kind: .onDisk)
        let first = fixture.makeBackend()
        let second = fixture.makeBackend()
        _ = try await first.save([.create(try BackendContract.version("a"))])
        #expect(BackendContract.summary(try await second.catchUp()) == ["a active"])
        var updates = first.updates.makeAsyncIterator()
        _ = await updates.next()
        // The first one doesn't know this yet, but its changes don't undo it.
        _ = try await second.save([.end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change)])
        _ = try await second.save([.create(try BackendContract.version("b"))])
        let refused: [FHIRScheduler.Change] = [
            .void(serviceRequest: "a", revision: BackendContract.revision, change: BackendContract.change),
            .create(try BackendContract.version("b", title: "Other"))
        ]
        for change in refused {
            #expect(BackendContract.summary(try await first.save([change])) == ["a revoked", "b active"])
            guard case .refused(let changes, _) = await updates.next(), case .snapshot = await updates.next() else {
                Issue.record("The backend doesn't say that the change was refused.")
                return
            }
            #expect(changes == [change])
        }
        // Catching up reports what the other one has stored.
        _ = try await second.save([.complete(try BackendContract.completion("c"))])
        let snapshot = try await first.catchUp()
        #expect(BackendContract.summary(snapshot) == ["a revoked", "b active", "c completed"])
        guard case .snapshot(let update) = await updates.next() else {
            Issue.record("The backend doesn't report what is new.")
            return
        }
        #expect(update.generation == snapshot.generation)
    }

    /// What isn't a database, or belongs to a newer version of the app, is never treated as empty, because the user's data would be overwritten.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func unreadableDatabaseIsLeftAsItIs(isNewer: Bool) async throws {
        let fixture = Fixture(kind: .onDisk)
        _ = try await fixture.makeBackend().save([.create(try BackendContract.version("a"))])
        let file = try fixture.file
        let other = Data(#"{"resourceType": "Bundle"}"#.utf8)
        if isNewer {
            try fixture.execute("PRAGMA user_version = 2")
        } else {
            try other.write(to: file)
        }
        let backend = fixture.makeBackend()
        await #expect(throws: (any Error).self) {
            _ = try await backend.catchUp()
        }
        await #expect(throws: (any Error).self) {
            _ = try await backend.save([.create(try BackendContract.version("b"))])
        }
        var updates = backend.updates.makeAsyncIterator()
        guard case .disconnected = await updates.next() else {
            Issue.record("The database isn't reported.")
            return
        }
        if isNewer {
            // The backend tries again every time.
            try fixture.execute("PRAGMA user_version = 1")
            #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
        } else {
            #expect(try Data(contentsOf: file) == other)
        }
    }

    /// One damaged resource doesn't keep the others from being used, and isn't overwritten.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func damagedResourceIsLeftAsItIs() async throws {
        let fixture = Fixture(kind: .onDisk)
        _ = try await fixture.makeBackend().save([.create(try BackendContract.version("a")), .create(try BackendContract.version("b"))])
        try fixture.execute("UPDATE resource SET json = '{\"resourceType\": ' WHERE id = 'a'")
        let backend = fixture.makeBackend()
        let snapshot = try await backend.catchUp()
        #expect(BackendContract.summary(snapshot) == ["b active"])
        #expect(snapshot.undecodable.count == 1)
        #expect(snapshot.undecodable.first?.reason.hasPrefix("ServiceRequest/a isn't JSON") == true)
        for change in [
            .create(try BackendContract.version("a")),
            FHIRScheduler.Change.void(serviceRequest: "a", revision: BackendContract.revision, change: BackendContract.change)
        ] {
            #expect(try await backend.save([change]).undecodable == snapshot.undecodable)
        }
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("c"))])) == ["b active", "c active"])
        let stored = try await FHIRStore(.file(fixture.file)).resources(changedAfter: 0)
        #expect(stored.first { $0.id == "a" }?.json == Data(#"{"resourceType": "#.utf8))
    }

    /// A change to a damaged resource must not replace another one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func damagedResourceWithTheIDOfAnotherOne() async throws {
        let fixture = Fixture(kind: .onDisk)
        let backend = fixture.makeBackend()
        _ = try await backend.save([.create(try BackendContract.version("a")), .create(try BackendContract.version("b"))])
        try fixture.execute("UPDATE resource SET json = replace(json, '\"id\":\"a\"', '\"id\":\"b\"') WHERE id = 'a'")
        _ = try await backend.save([.void(serviceRequest: "a", revision: BackendContract.revision, change: BackendContract.change)])
        let snapshot = try await fixture.makeBackend().catchUp()
        #expect(BackendContract.summary(snapshot) == ["b active"])
        #expect(snapshot.undecodable.count == 1)
    }

    /// Whoever listens gets everything that is new, also after the database was closed or couldn't be read.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func listenersGetWhatCatchingUpFinds() async throws {
        let fixture = Fixture(kind: .onDisk)
        let other = fixture.makeBackend()
        _ = try await other.save([.create(try BackendContract.version("a"))])
        let file = try fixture.file
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let backend = fixture.makeBackend()
        var updates = backend.updates.makeAsyncIterator()
        guard case .disconnected = await updates.next() else {
            Issue.record("The database isn't reported.")
            return
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        _ = try await backend.catchUp()
        try await backend.deleteAllData()
        _ = try await other.save([.create(try BackendContract.version("b"))])
        _ = try await backend.catchUp()
        // There is nothing new this time, so nothing is sent.
        _ = try await backend.catchUp()
        _ = try await backend.save([.create(try BackendContract.version("c"))])
        for expected in [["a active"], [], ["b active"], ["b active", "c active"]] {
            guard case .snapshot(let snapshot) = await updates.next() else {
                Issue.record("There is no snapshot with \(expected).")
                return
            }
            #expect(BackendContract.summary(snapshot) == expected)
        }
    }

    /// The device can be locked when the system starts the app in the background.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func fileThatCannotBeOpenedIsReadLater() async throws {
        let fixture = Fixture(kind: .onDisk)
        _ = try await fixture.makeBackend().save([.create(try BackendContract.version("a"))])
        let file = try fixture.file
        let backend = fixture.makeBackend()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        await #expect(throws: (any Error).self) {
            _ = try await backend.catchUp()
        }
        await #expect(throws: (any Error).self) {
            _ = try await backend.save([.create(try BackendContract.version("b"))])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
    }

    /// SQLite opens a file that can only be read, and stays like that until it is closed.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func fileThatCanOnlyBeReadIsWrittenLater() async throws {
        let fixture = Fixture(kind: .onDisk)
        _ = try await fixture.makeBackend().save([.create(try BackendContract.version("a"))])
        let file = try fixture.file
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        let backend = fixture.makeBackend()
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
        await #expect(throws: DatabaseError.self) {
            _ = try await backend.save([.create(try BackendContract.version("b"))])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("b"))])) == ["a active", "b active"])
    }

    /// If the directory can't be opened, it looks as if there was no file.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func directoryThatCannotBeOpenedIsNotEmpty() async throws {
        let fixture = Fixture(kind: .onDisk)
        _ = try await fixture.makeBackend().save([.create(try BackendContract.version("a"))])
        let backend = fixture.makeBackend()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.directory.path)
        await #expect(throws: (any Error).self) {
            _ = try await backend.catchUp()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.directory.path)
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("b"))])) == ["a active", "b active"])
        #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["a active", "b active"])
    }

    /// A call that fails stores nothing, and doesn't keep later ones from working.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func callThatCannotBeStoredThrows() async throws {
        let fixture = Fixture(kind: .onDisk)
        let backend = fixture.makeBackend()
        _ = try await backend.save([.create(try BackendContract.version("a"))])
        try fixture.execute("CREATE TRIGGER failure BEFORE INSERT ON resource WHEN NEW.id = 'c' BEGIN SELECT RAISE(ABORT, 'The disk is full.'); END")
        await #expect(throws: DatabaseError.self) {
            _ = try await backend.save([.create(try BackendContract.version("b")), .create(try BackendContract.version("c"))])
        }
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
        try fixture.execute("DROP TRIGGER failure")
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("c"))])) == ["a active", "c active"])
        #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["a active", "c active"])
    }

    /// A resource that can't be written as JSON keeps the call from being stored, but doesn't harm what is there.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func resourceThatCannotBeEncodedThrows(kind: Kind) async throws {
        let fixture = Fixture(kind: kind)
        let backend = fixture.makeBackend()
        _ = try await backend.save([.create(try BackendContract.version("a"))])
        var completion = try BackendContract.completion("c")
        completion.extension?.append(Extension(url: "https://example.org/unknown", value: .decimal(FHIRPrimitive(FHIRDecimal(.nan)))))
        let changes: [FHIRScheduler.Change] = [.create(try BackendContract.version("b")), .complete(completion)]
        await #expect(throws: (any Error).self) {
            try await backend.save(changes)
        }
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("b"))])) == ["a active", "b active"])
    }

    /// The app can delete the directory without telling the backend. What is saved afterwards must not get lost.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletedDatabaseIsCreatedAgain() async throws {
        let fixture = Fixture(kind: .onDisk)
        let backend = fixture.makeBackend()
        let before = try await backend.save([.create(try BackendContract.version("a"))])
        try FileManager.default.removeItem(at: fixture.directory)
        let after = try await backend.save([.create(try BackendContract.version("b"))])
        #expect(BackendContract.summary(after) == ["b active"])
        #expect(after.generation > before.generation)
        #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["b active"])
        // Without a change in between, the backend still notices it.
        try FileManager.default.removeItem(at: fixture.directory)
        let empty = try await backend.catchUp()
        #expect(BackendContract.summary(empty).isEmpty)
        #expect(empty.generation > after.generation)
    }

    /// If the data can't be deleted, the backend still has it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func databaseThatCannotBeDeletedStaysUsable() async throws {
        let fixture = Fixture(kind: .onDisk)
        let backend = fixture.makeBackend()
        let before = try await backend.save([.create(try BackendContract.version("a"))])
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.directory.path)
        await #expect(throws: (any Error).self) {
            try await backend.deleteAllData()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.directory.path)
        let after = try await backend.catchUp()
        #expect(BackendContract.summary(after) == ["a active"])
        #expect(after.generation > before.generation)
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("b"))])) == ["a active", "b active"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func deletingAllData(kind: Kind) async throws {
        let fixture = Fixture(kind: kind)
        let backend = fixture.makeBackend()
        _ = try await backend.save([.create(try BackendContract.version("a"))])
        var updates = backend.updates.makeAsyncIterator()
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
        try await backend.deleteAllData()
        if kind == .onDisk {
            #expect(try FileManager.default.contents(of: fixture.directory).isEmpty)
        }
        #expect(BackendContract.summary(try await backend.save([.create(try BackendContract.version("b"))])) == ["b active"])
        if kind == .onDisk {
            #expect(BackendContract.summary(try await fixture.makeBackend().catchUp()) == ["b active"])
        }
    }
}
