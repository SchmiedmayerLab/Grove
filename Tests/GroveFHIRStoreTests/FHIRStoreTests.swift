//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GRDB
import GroveFHIRStore
import ModelsR4
import Testing


@Suite(.timeLimit(.minutes(1)))
struct FHIRStoreTests {
    enum Kind: CaseIterable {
        case file
        case inMemory
    }

    private struct Refusal: Error {}

    /// A directory of its own for every test.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private struct Fixture: ~Copyable {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        var file: URL {
            directory.appendingPathComponent("Some directory/resources.sqlite", isDirectory: false)
        }

        func open(_ kind: Kind = .file) throws -> FHIRStore {
            try FHIRStore(kind == .file ? .file(file) : .inMemory)
        }

        /// Changes the file without the store.
        func execute(_ sql: String) throws {
            try DatabaseQueue(path: file.path).write { try $0.execute(sql: sql) }
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func observation(_ id: String, value: Int32 = 0) -> Observation {
        Observation(
            code: CodeableConcept(text: "Steps"),
            id: FHIRPrimitive(FHIRString(id)),
            status: FHIRPrimitive(.final),
            value: .integer(FHIRPrimitive(FHIRInteger(value)))
        )
    }

    private static func patient(_ id: String) -> Patient {
        Patient(id: FHIRPrimitive(FHIRString(id)))
    }

    /// The ids and values of observations, such as `a=1`.
    private static func summary(_ observations: [Observation]) -> [String] {
        let summary = observations.map { observation in
            let value: Int32? = if case .integer(let value) = observation.value { value.value?.integer } else { nil }
            return "\(observation.id?.value?.string ?? "")=\(value ?? -1)"
        }
        return summary.sorted()
    }

    // MARK: Resources

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func resourcesComeBack(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        var observation = Self.observation("a", value: 1)
        observation.effective = .dateTime("2027-01-04T08:00:00.25+05:30")
        observation.note = [Annotation(text: "caf\u{E9} cafe\u{301} 👩‍👩‍👧 \u{2028} \"\\ '; DROP TABLE resource; --")]
        observation.extension = [Extension(url: "https://example.org/own", value: .decimal(FHIRPrimitive(FHIRDecimal(try #require(Decimal(string: "0.1"))))))]
        let patient = Self.patient("a")
        try await store.update { [observation] transaction in
            try transaction.save([observation])
            try transaction.save([patient])
            #expect(try transaction.resource(id: "a") == observation)
            #expect(try transaction.resource(id: "a") == patient)
            #expect(try transaction.resource(Observation.self, id: "A") == nil)
            #expect(try transaction.resource(Encounter.self, id: "a") == nil)
            #expect(try transaction.resources() == [observation])
        }
        for store in [store] + (kind == .file ? [try fixture.open()] : []) {
            #expect(try await store.resources() == [observation])
            #expect(try await store.resources() == [patient])
            #expect(try await store.resources(Encounter.self).isEmpty)
        }
    }

    /// Whatever is in the store can be read, so nothing else gets in. FHIRModels itself would write all of these.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func invalidResourcesAreRefused(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        var withoutID = Self.observation("a")
        withoutID.id = nil
        var withoutStatus = Self.observation("a")
        withoutStatus.status = FHIRPrimitive(nil)
        var withoutValue = Self.observation("a")
        withoutValue.value = .quantity(Quantity(value: FHIRPrimitive(FHIRDecimal(.nan))))
        for invalid in [withoutID, Self.observation(""), withoutStatus, withoutValue] {
            await #expect(throws: (any Error).self) {
                try await store.update { try $0.save([Self.observation("b"), invalid]) }
            }
        }
        #expect(try await store.resources(Observation.self).isEmpty)
        #expect(try await store.read { try $0.lastChange } == 0)
    }

    // MARK: Changes

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func everyChangeHasALargerNumber(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        #expect(try await store.read { try $0.lastChange } == 0)
        var last = 0
        for step in 1...3 {
            // The first one creates the resource, and the others replace it.
            let new = try await store.update { transaction in
                try transaction.save([Self.observation("a", value: Int32(step))])
                return try transaction.lastChange
            }
            #expect(new > last)
            last = new
            #expect(try await store.read { try $0.lastChange } == last)
            #expect(Self.summary(try await store.resources()) == ["a=\(step)"])
        }
    }

    /// Also a store that has read the resources before doesn't get to see any of this.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases, [true, false])
    func refusedUpdateStoresNothing(kind: Kind, isCached: Bool) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        if isCached {
            store.cacheInMemory(Observation.self)
        }
        try await store.update { try $0.save([Self.observation("a", value: 1)]) }
        let before = try await store.read { try $0.lastChange }
        for _ in 0..<2 {
            await #expect(throws: Refusal.self) {
                try await store.update { transaction in
                    try transaction.save([Self.observation("a", value: 2), Self.observation("b")])
                    #expect(Self.summary(try transaction.resources()) == ["a=2", "b=0"])
                    throw Refusal()
                }
            }
            #expect(Self.summary(try await store.resources()) == ["a=1"])
        }
        #expect(try await store.read { try $0.lastChange } == before)
        try await store.update { try $0.save([Self.observation("c")]) }
        #expect(Self.summary(try await store.resources()) == ["a=1", "c=0"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func cancelledUpdateStoresNothing() async throws {
        let store = try FHIRStore(.inMemory)
        let task = _Concurrency.Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.update { try $0.save([Self.observation("a")]) }
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(try await store.resources(Observation.self).isEmpty)
    }

    /// Reading, deciding and storing is one step, also for stores that don't know of each other.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [1, 3], [true, false])
    func simultaneousUpdates(numberOfStores: Int, isCached: Bool) async throws {
        let fixture = Fixture()
        let stores = try (0..<numberOfStores).map { _ in try fixture.open() }
        if isCached {
            stores.forEach { $0.cacheInMemory(Observation.self) }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                group.addTask {
                    let seen = try await stores[index % numberOfStores].update { transaction in
                        let count = try transaction.resources(Observation.self).count
                        try transaction.save([Self.observation("\(count)", value: Int32(index)), Self.observation("shared", value: Int32(index))])
                        return Self.summary(try transaction.resources())
                    }
                    // Everybody gets what they have stored themselves.
                    #expect(seen.contains("shared=\(index)"))
                }
            }
            try await group.waitForAll()
        }
        let stored: [Observation] = try await fixture.open().resources()
        // The first one finds nothing and stores two, so there is no 1.
        let numbers = [0] + Array(2...30)
        let ids = Set(numbers.map(String.init) + ["shared"])
        #expect(Set(stored.compactMap { $0.id?.value?.string }) == ids)
        #expect(stored.count == ids.count)
        let expected = Self.summary(stored)
        for store in stores {
            #expect(Self.summary(try await store.resources()) == expected)
        }
    }

    // MARK: Caches

    /// A cache doesn't change what anybody gets, whoever stores something.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Kind.allCases)
    func cacheChangesNoResults(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        // One of them is turned on when there is something already.
        store.cacheInMemory(Observation.self)
        var expected: [String: Int32] = [:]
        for step in 0..<40 {
            let writer = kind == .file && step.isMultiple(of: 3) ? try fixture.open() : store
            let changed = [step % 7, (step * 5) % 11]
            changed.forEach { expected["\($0)"] = Int32(step) }
            try await writer.update { transaction in
                try transaction.save(Set(changed).map { Self.observation("\($0)", value: Int32(step)) })
                try transaction.save([Self.patient("\(step)")])
            }
            if step == 20 {
                store.cacheInMemory(Patient.self)
                store.cacheInMemory(Observation.self)
            }
            // Several changes can come together.
            guard !step.isMultiple(of: 4) else {
                continue
            }
            let (observations, patients) = try await store.read { transaction in
                (try transaction.resources(Observation.self), try transaction.resources(Patient.self))
            }
            #expect(Self.summary(observations) == expected.map { "\($0.key)=\($0.value)" }.sorted())
            #expect(Set(patients) == Set((0...step).map { Self.patient("\($0)") }))
        }
    }

    /// Decoding is what takes long. A resource that is damaged without a new change shows that the store doesn't do it again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func cachedResourcesAreNotDecodedAgain() async throws {
        let fixture = Fixture()
        let (cached, other) = (try fixture.open(), try fixture.open())
        cached.cacheInMemory(Observation.self)
        try await cached.update { try $0.save([Self.observation("a", value: 1), Self.observation("b")]) }
        #expect(Self.summary(try await cached.resources()) == ["a=1", "b=0"])
        try fixture.execute("UPDATE resource SET json = 'x' WHERE id = 'a'")
        try await other.update { try $0.save([Self.observation("b", value: 2)]) }
        #expect(Self.summary(try await cached.resources()) == ["a=1", "b=2"])
        await #expect(throws: FHIRStore.InvalidResource.self) {
            _ = try await other.resources(Observation.self)
        }
    }

    // MARK: Files

    /// Apps have files like this one. If this test fails, it isn't the test that has to change.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func filesOfEarlierVersionsCanBeRead() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fixture.execute("""
            CREATE TABLE resource (
                change INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, id TEXT NOT NULL, json TEXT NOT NULL, UNIQUE (type, id)
            );
            INSERT INTO resource VALUES (7, 'Patient', 'a', '{"resourceType": "Patient", "id": "a"}');
            PRAGMA user_version = 1;
            """)
        let store = try fixture.open()
        #expect(try await store.resources() == [Self.patient("a")])
        #expect(try await store.read { try $0.lastChange } == 7)
        try await store.update { try $0.save([Self.patient("b")]) }
        #expect(try await store.read { try $0.lastChange } == 8)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func simultaneousOpening() async throws {
        for _ in 0..<20 {
            let fixture = Fixture()
            let file = fixture.file
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<6 {
                    group.addTask {
                        try await FHIRStore(.file(file)).update { try $0.save([Self.patient("\(index)")]) }
                    }
                }
                try await group.waitForAll()
            }
            #expect(try await fixture.open().resources(Patient.self).count == 6)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func storesInMemoryAreSeparate() async throws {
        let stores = try (0..<2).map { _ in try FHIRStore(.inMemory) }
        try await stores[0].update { try $0.save([Self.patient("a")]) }
        #expect(try await stores[1].resources(Patient.self).isEmpty)
        #expect(stores.allSatisfy { $0.isInPlace })
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [2, -1])
    func fileFromANewerVersionIsLeftAsItIs(version: Int) async throws {
        let fixture = Fixture()
        try await fixture.open().update { try $0.save([Self.patient("a")]) }
        try fixture.execute("PRAGMA user_version = \(version)")
        #expect(throws: FHIRStore.NewerFormat.self) {
            try fixture.open()
        }
        try fixture.execute("PRAGMA user_version = 1")
        let store = try fixture.open()
        #expect(try await store.resources() == [Self.patient("a")])
        // Another process can change the file while it is open.
        try fixture.execute("PRAGMA user_version = \(version)")
        await #expect(throws: FHIRStore.NewerFormat.self) {
            _ = try await store.resources(Patient.self)
        }
        await #expect(throws: FHIRStore.NewerFormat.self) {
            try await store.update { try $0.save([Self.patient("b")]) }
        }
    }

    /// Everything in the store should be valid. If it isn't, nobody should think that a resource is missing.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        "json = replace(json, 'final', 'other')", "json = replace(json, 'Steps', CAST(X'FF' AS TEXT))", "json = ''",
        #"json = replace(json, '"id":"a"', '"id":"b"')"#
    ])
    func damagedResourceIsAnError(change: String) async throws {
        let fixture = Fixture()
        let store = try fixture.open()
        try await store.update { try $0.save([Self.observation("a"), Self.observation("b")]) }
        try fixture.execute("UPDATE resource SET \(change) WHERE id = 'a'")
        store.cacheInMemory(Observation.self)
        for store in [store, try fixture.open()] {
            await #expect(throws: FHIRStore.InvalidResource.self) {
                _ = try await store.resources(Observation.self)
            }
            await #expect(throws: FHIRStore.InvalidResource.self) {
                _ = try await store.read { try $0.resource(Observation.self, id: "a") }
            }
            #expect(try await store.read { try $0.resource(id: "b") } == Self.observation("b"))
        }
    }

    /// An app that ends every time it opens the file would be worse than one that reports an error.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: ["", "ALTER TABLE resource ADD COLUMN json TEXT"])
    func damagedTableIsAnError(change: String) async throws {
        let fixture = Fixture()
        try await fixture.open().update { try $0.save([Self.patient("a")]) }
        try fixture.execute("ALTER TABLE resource RENAME COLUMN json TO text;" + change)
        let store = try fixture.open()
        await #expect(throws: (any Error).self) {
            _ = try await store.resources(Patient.self)
        }
        await #expect(throws: (any Error).self) {
            _ = try await store.read { try $0.resource(Patient.self, id: "a") }
        }
        await #expect(throws: (any Error).self) {
            try await store.update { try $0.save([Self.patient("b")]) }
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func otherFileIsLeftAsItIs() throws {
        let fixture = Fixture()
        let data = Data(#"{"resourceType": "Bundle", "type": "collection", "entry": []}"#.utf8)
        try FileManager.default.createDirectory(at: fixture.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fixture.file)
        #expect(throws: DatabaseError.self) {
            try fixture.open()
        }
        #expect(try Data(contentsOf: fixture.file) == data)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletedFileIsNoticed() async throws {
        let fixture = Fixture()
        let store = try fixture.open()
        #expect(store.isInPlace)
        try await store.update { try $0.save([Self.patient("a")]) }
        #expect(store.isInPlace)
        try FileManager.default.removeItem(at: fixture.directory)
        #expect(!store.isInPlace)
        // Another file with the same name isn't the one that is open.
        let other = try fixture.open()
        #expect(!store.isInPlace)
        #expect(other.isInPlace)
        try store.close()
        try await other.update { try $0.save([Self.patient("b")]) }
        #expect(try await fixture.open().resources() == [Self.patient("b")])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletingAFile() async throws {
        let fixture = Fixture()
        let directory = fixture.file.deletingLastPathComponent()
        let other = directory.appendingPathComponent("resources.sqlite2", isDirectory: false)
        // There is nothing to delete yet.
        try FHIRStore.delete(fixture.file)
        let store = try fixture.open()
        try await store.update { try $0.save([Self.patient("a")]) }
        try Data().write(to: other)
        try store.close()
        // The app can have ended while it stored something.
        try Data("Journal".utf8).write(to: directory.appendingPathComponent("resources.sqlite-journal", isDirectory: false))
        try FHIRStore.delete(fixture.file)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [other.lastPathComponent])
        #expect(try await fixture.open().resources(Patient.self).isEmpty)
    }

    /// An update is complete in the file when it returns, and not only when the store is closed.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resourcesAreStoredBeforeTheStoreIsClosed() async throws {
        let fixture = Fixture()
        let store = try fixture.open()
        try await store.update { try $0.save([Self.patient("a")]) }
        // As if the app ended now: the files are copied while the store is still open.
        let copy = fixture.directory.appendingPathComponent("Copy", isDirectory: true)
        try FileManager.default.copyItem(at: fixture.file.deletingLastPathComponent(), to: copy)
        let copied = try FHIRStore(.file(copy.appendingPathComponent(fixture.file.lastPathComponent, isDirectory: false)))
        #expect(try await copied.resources() == [Self.patient("a")])
        try store.close()
    }
}
