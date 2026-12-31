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
import Testing


@Suite(.timeLimit(.minutes(1)))
struct FHIRStoreTests {
    enum Kind: CaseIterable {
        case file
        case inMemory
    }

    private struct Refusal: Error {}

    private struct Counter: Codable {
        var resourceType = "Counter"
        var id = "a"
        var value = 0
    }

    /// A directory of its own for every test.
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

    private static func resource(_ id: String, type: String = "Task", note: String = "") throws -> FHIRStore.Resource {
        try FHIRStore.Resource(json: Data(#"{"resourceType": "\#(type)", "id": "\#(id)", "note": "\#(note)"}"#.utf8))
    }

    private static func ids(_ resources: [FHIRStore.Resource]) -> [String] {
        resources.map(\.id)
    }

    // MARK: Resources

    /// Spaces, the order of the fields, the digits of numbers and unknown fields are part of what comes back.
    @Test(arguments: Kind.allCases, [
        #"{"resourceType":"Task","id":"a","unknown":{"value":1.50,"big":123456789012345678901234567890.10,"e":1E+2}}"#,
        "{\n  \"id\" : \"a\",\t\"future\": [null, {}, []],\r\n  \"resourceType\" : \"Task\"\n}\n",
        "\u{FEFF}{\"resourceType\":\"Task\",\"id\":\"a\"}",
        "{\"resourceType\":\"Task\",\"id\":\"a\",\"é\":\"caf\u{E9} cafe\u{301} 👩‍👩‍👧 \u{2028} \\u0000 \\ud83d\\ude00 \\/ '; DROP TABLE resource; --\"}"
    ])
    func resourcesComeBackExactly(kind: Kind, json: String) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        let resource = try FHIRStore.Resource(json: Data(json.utf8))
        let stored = try await store.update { transaction in
            try transaction.save([resource])
            return try transaction.resource("Task", id: "a")
        }
        #expect(stored?.json == Data(json.utf8))
        #expect(try await store.resources(changedAfter: 0).map(\.json) == [Data(json.utf8)])
        if kind == .file {
            #expect(try await fixture.open().resources(changedAfter: 0).map(\.json) == [Data(json.utf8)])
        }
    }

    @Test(arguments: [
        "", "[]", #"{"resourceType": "Task"}"#, #"{"id": "a"}"#, #"{"resourceType": "Task", "id": 1}"#, #"{"resourceType": "Task", "id": "a""#
    ])
    func resourceNeedsATypeAndAnID(json: String) {
        #expect(throws: DecodingError.self) {
            try FHIRStore.Resource(json: Data(json.utf8))
        }
    }

    @Test
    func otherEncodingsAreRefused() async throws {
        let store = try FHIRStore(.inMemory)
        let resource = try FHIRStore.Resource(json: #require(#"{"resourceType": "Task", "id": "a", "note": "é"}"#.data(using: .utf16LittleEndian)))
        await #expect(throws: CocoaError.self) {
            try await store.update { try $0.save([resource]) }
        }
        #expect(try await store.resources(changedAfter: 0).isEmpty)
    }

    @Test
    func resourcesCanBeDecoded() throws {
        struct Model: Decodable, Equatable {
            let id: String
            let note: String
        }
        #expect(try Self.resource("a", note: "x").decoded(as: Model.self) == Model(id: "a", note: "x"))
    }

    @Test(arguments: Kind.allCases)
    func typeAndIDBelongTogether(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        try await store.update { transaction in
            try transaction.save([Self.resource("a", note: "1"), Self.resource("a", type: "ServiceRequest", note: "2"), Self.resource("A", note: "3")])
            #expect(try transaction.resource("Task", id: "a")?.json == Self.resource("a", note: "1").json)
            #expect(try transaction.resource("ServiceRequest", id: "a")?.json == Self.resource("a", type: "ServiceRequest", note: "2").json)
            #expect(try transaction.resource("Task", id: "A")?.json == Self.resource("A", note: "3").json)
            #expect(try transaction.resource("ServiceRequest", id: "A") == nil)
            #expect(try transaction.resource("Task", id: "") == nil)
        }
    }

    // MARK: Changes

    /// Nothing is missed and nothing comes twice if somebody always asks for what is new since the last time.
    @Test(arguments: Kind.allCases)
    func everyChangeHasALargerNumber(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        #expect(try await store.resources(changedAfter: 0).isEmpty)
        try await store.update { try $0.save([Self.resource("b"), Self.resource("a")]) }
        let first = try await store.resources(changedAfter: 0)
        #expect(Self.ids(first) == ["b", "a"])
        #expect(try #require(first.first).change > 0)
        #expect(try #require(first.first).change < #require(first.last).change)
        let last = try #require(first.last).change
        #expect(try await store.resources(changedAfter: last).isEmpty)
        // A resource that replaces another one is new, and the other one is gone.
        try await store.update { try $0.save([Self.resource("a", note: "new"), Self.resource("c")]) }
        let second = try await store.resources(changedAfter: last)
        #expect(Self.ids(second) == ["a", "c"])
        #expect(second.first?.json == (try Self.resource("a", note: "new").json))
        #expect(second.allSatisfy { $0.change > last })
        #expect(Self.ids(try await store.resources(changedAfter: 0)) == ["b", "a", "c"])
    }

    /// Otherwise, whoever remembers the last number would miss the new resource.
    @Test
    func numbersOfDeletedResourcesAreNotUsedAgain() async throws {
        let fixture = Fixture()
        let store = try fixture.open()
        try await store.update { try $0.save([Self.resource("a"), Self.resource("b")]) }
        let last = try #require(try await store.resources(changedAfter: 0).last).change
        try fixture.execute("DELETE FROM resource")
        try await store.update { try $0.save([Self.resource("c")]) }
        #expect(Self.ids(try await store.resources(changedAfter: last)) == ["c"])
    }

    @Test(arguments: Kind.allCases)
    func refusedUpdateStoresNothing(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        try await store.update { try $0.save([Self.resource("a")]) }
        let before = try await store.resources(changedAfter: 0)
        await #expect(throws: Refusal.self) {
            try await store.update { transaction in
                try transaction.save([Self.resource("a", note: "new"), Self.resource("b")])
                #expect(try transaction.resources(changedAfter: 0).count == 2)
                throw Refusal()
            }
        }
        #expect(try await store.resources(changedAfter: 0) == before)
    }

    @Test
    func cancelledUpdateStoresNothing() async throws {
        let fixture = Fixture()
        let store = try fixture.open(.inMemory)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.update { try $0.save([Self.resource("a")]) }
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(try await store.resources(changedAfter: 0).isEmpty)
    }

    /// Reading, deciding and storing is one step, also for stores that don't know of each other.
    @Test(arguments: [1, 3])
    func simultaneousUpdates(numberOfStores: Int) async throws {
        let fixture = Fixture()
        let stores = try (0..<numberOfStores).map { _ in try fixture.open() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                group.addTask {
                    try await stores[index % numberOfStores].update { transaction in
                        var counter = try transaction.resource("Counter", id: "a")?.decoded(as: Counter.self) ?? Counter()
                        counter.value += 1
                        try transaction.save([FHIRStore.Resource(json: JSONEncoder().encode(counter))])
                    }
                }
            }
            try await group.waitForAll()
        }
        for store in stores {
            let counters = try await store.resources(changedAfter: 0)
            #expect(counters.map(\.change) == [30])
            #expect(try counters.map { try $0.decoded(as: Counter.self).value } == [30])
        }
    }

    @Test(arguments: Kind.allCases)
    func newResourcesOfSomeTypes(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        try await store.update { try $0.save([Self.resource("a"), Self.resource("b", type: "Observation"), Self.resource("c", type: "ServiceRequest")]) }
        #expect(Self.ids(try await store.resources(changedAfter: 0, types: ["Task", "ServiceRequest"])) == ["a", "c"])
        #expect(Self.ids(try await store.resources(changedAfter: 1, types: ["Task", "ServiceRequest"])) == ["c"])
        #expect(Self.ids(try await store.resources(changedAfter: 0, types: [])) == ["a", "b", "c"])
    }

    // MARK: Resources in memory

    /// Whoever stores something, the resources in memory are the stored ones. Only what is new is decoded.
    @Test(arguments: Kind.allCases)
    func resourcesInMemory(kind: Kind) async throws {
        let fixture = Fixture()
        let store = try fixture.open(kind)
        let (decoded, continuation) = AsyncStream.makeStream(of: String.self)
        let memory = store.keepInMemory(["Task", "ServiceRequest"]) { resources in
            resources.map { resource in
                continuation.yield(resource.id)
                return String(decoding: resource.json, as: UTF8.self)
            }
        }
        /// Checks what is in memory after a change.
        func check(_ contents: FHIRStore.ResourcesInMemory<String>.Contents) async throws {
            let stored = try await store.resources(changedAfter: 0).filter { $0.type != "Observation" }
            #expect(Set(contents.values) == Set(stored.map { String(decoding: $0.json, as: UTF8.self) }))
            #expect(contents.values.count == stored.count)
            #expect(contents.lastChange == stored.last?.change ?? 0)
        }
        try await check(try await memory.all())
        // The resources that a caller stores are part of what it gets back.
        try await check(try await memory.update { try $0.save([Self.resource("a"), Self.resource("b"), Self.resource("a", type: "ServiceRequest")]) })
        // Somebody else stores something.
        try await store.update { try $0.save([Self.resource("a", note: "new"), Self.resource("c", type: "Observation")]) }
        try await check(try await memory.all())
        if kind == .file {
            try await fixture.open().update { try $0.save([Self.resource("d")]) }
            try await check(try await memory.update { try $0.save([Self.resource("b", note: "new")]) })
            try await fixture.open().update { try $0.save([Self.resource("e")]) }
            try await check(try await memory.all())
        }
        try await check(try await memory.all())
        continuation.finish()
        #expect(await decoded.reduce(into: []) { $0.append($1) } == ["a", "b", "a", "a"] + (kind == .file ? ["d", "b", "e"] : []))
    }

    @Test
    func refusedUpdateChangesNothingInMemory() async throws {
        let store = try FHIRStore(.inMemory)
        let memory = store.keepInMemory(["Task"]) { Self.ids($0) }
        _ = try await memory.update { try $0.save([Self.resource("a")]) }
        await #expect(throws: Refusal.self) {
            _ = try await memory.update { transaction in
                try transaction.save([Self.resource("b")])
                throw Refusal()
            }
        }
        #expect(try await memory.all().values == ["a"])
    }

    /// Decoding can take long. If another call is faster and finds a newer resource, the older one must not replace it.
    @Test
    func olderResourceDoesNotReplaceANewerOneInMemory() async throws {
        let store = try FHIRStore(.inMemory)
        let (starts, hasStarted) = AsyncStream.makeStream(of: Void.self)
        let (ends, mayEnd) = AsyncStream.makeStream(of: Void.self)
        let memory = store.keepInMemory(["Task"]) { resources in
            if resources.contains(where: { $0.change == 1 }) {
                hasStarted.finish()
                for await _ in ends {}
            }
            return resources.map(\.change)
        }
        try await store.update { try $0.save([Self.resource("a", note: "old")]) }
        async let slow = memory.all()
        for await _ in starts {}
        try await store.update { try $0.save([Self.resource("a", note: "new")]) }
        #expect(try await memory.all().values == [2])
        mayEnd.finish()
        let contents = try await slow
        #expect(contents.values == [2])
        #expect(contents.lastChange == 2)
    }

    /// Every caller gets at least what it has stored itself, and in the end, all have the same.
    @Test
    func simultaneousUpdatesInMemory() async throws {
        let fixture = Fixture()
        let memories = try (0..<3).map { _ in
            try fixture.open().keepInMemory(["Task"]) { resources in
                await Task.yield()
                return Self.ids(resources)
            }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                group.addTask {
                    // All of them change the same resource.
                    let contents = try await memories[index % 3].update { try $0.save([Self.resource("\(index)"), Self.resource("shared")]) }
                    #expect(Set(contents.values).isSuperset(of: ["\(index)", "shared"]))
                }
            }
            try await group.waitForAll()
        }
        for memory in memories {
            let contents = try await memory.all()
            #expect(contents.values.sorted() == ((0..<30).map(String.init) + ["shared"]).sorted())
            #expect(contents.lastChange == 60)
        }
    }

    // MARK: Files

    /// Apps have files like this one. If this test fails, it isn't the test that has to change.
    @Test
    func filesOfEarlierVersionsCanBeRead() async throws {
        let fixture = Fixture()
        try FileManager.default.createDirectory(at: fixture.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fixture.execute("""
            CREATE TABLE resource (
                change INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, id TEXT NOT NULL, json TEXT NOT NULL, UNIQUE (type, id)
            );
            INSERT INTO resource VALUES (7, 'Task', 'a', '{"resourceType": "Task", "id": "a"}');
            PRAGMA user_version = 1;
            """)
        let store = try fixture.open()
        let stored = try await store.resources(changedAfter: 0)
        #expect(stored.map(\.type) == ["Task"])
        #expect(stored.map(\.id) == ["a"])
        #expect(stored.map(\.json) == [Data(#"{"resourceType": "Task", "id": "a"}"#.utf8)])
        #expect(stored.map(\.change) == [7])
        try await store.update { try $0.save([Self.resource("a", note: "new")]) }
        #expect(try await store.resources(changedAfter: 0).map(\.change) == [8])
    }

    @Test
    func simultaneousOpening() async throws {
        for _ in 0..<20 {
            let fixture = Fixture()
            let file = fixture.file
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<6 {
                    group.addTask {
                        try await FHIRStore(.file(file)).update { try $0.save([Self.resource("\(index)")]) }
                    }
                }
                try await group.waitForAll()
            }
            #expect(try await fixture.open().resources(changedAfter: 0).count == 6)
        }
    }

    @Test
    func storesInMemoryAreSeparate() async throws {
        let stores = try (0..<2).map { _ in try FHIRStore(.inMemory) }
        try await stores[0].update { try $0.save([Self.resource("a")]) }
        #expect(try await stores[1].resources(changedAfter: 0).isEmpty)
        #expect(stores.allSatisfy { $0.isInPlace })
    }

    @Test(arguments: [2, -1])
    func fileFromANewerVersionIsLeftAsItIs(version: Int) async throws {
        let fixture = Fixture()
        try await fixture.open().update { try $0.save([Self.resource("a")]) }
        try fixture.execute("PRAGMA user_version = \(version)")
        #expect(throws: FHIRStore.NewerFormat.self) {
            try fixture.open()
        }
        try fixture.execute("PRAGMA user_version = 1")
        let store = try fixture.open()
        #expect(Self.ids(try await store.resources(changedAfter: 0)) == ["a"])
        // Another process can change the file while it is open.
        try fixture.execute("PRAGMA user_version = \(version)")
        await #expect(throws: FHIRStore.NewerFormat.self) {
            try await store.resources(changedAfter: 0)
        }
        await #expect(throws: FHIRStore.NewerFormat.self) {
            try await store.update { try $0.save([Self.resource("b")]) }
        }
    }

    /// Text that isn't valid UTF-8 must not be repaired without a word, because somebody could store the result.
    @Test
    func damagedTextComesBackAsItIs() async throws {
        let fixture = Fixture()
        let store = try fixture.open()
        try await store.update { try $0.save([Self.resource("a", note: "x")]) }
        try fixture.execute("UPDATE resource SET json = replace(json, 'x', CAST(X'FF' AS TEXT))")
        let single = try await store.update { try $0.resource("Task", id: "a")?.json }
        #expect(single?.contains(0xFF) == true)
        #expect(try await store.resources(changedAfter: 0).map(\.json) == [single])
    }

    /// An app that ends every time it opens the file would be worse than one that reports an error.
    @Test
    func damagedTableIsAnError() async throws {
        let fixture = Fixture()
        try await fixture.open().update { try $0.save([Self.resource("a")]) }
        try fixture.execute("ALTER TABLE resource RENAME COLUMN json TO text")
        let store = try fixture.open()
        await #expect(throws: (any Error).self) {
            try await store.resources(changedAfter: 0)
        }
        await #expect(throws: (any Error).self) {
            try await store.update { try $0.resource("Task", id: "a") }
        }
    }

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

    @Test
    func deletedFileIsNoticed() async throws {
        let fixture = Fixture()
        let store = try fixture.open()
        #expect(store.isInPlace)
        try await store.update { try $0.save([Self.resource("a")]) }
        #expect(store.isInPlace)
        try FileManager.default.removeItem(at: fixture.directory)
        #expect(!store.isInPlace)
        // Another file with the same name isn't the one that is open.
        let other = try fixture.open()
        #expect(!store.isInPlace)
        #expect(other.isInPlace)
        try store.close()
        try await other.update { try $0.save([Self.resource("b")]) }
        #expect(Self.ids(try await fixture.open().resources(changedAfter: 0)) == ["b"])
    }

    @Test
    func deletingAFile() async throws {
        let fixture = Fixture()
        let directory = fixture.file.deletingLastPathComponent()
        let other = directory.appendingPathComponent("resources.sqlite2", isDirectory: false)
        // There is nothing to delete yet.
        try FHIRStore.delete(fixture.file)
        let store = try fixture.open()
        try await store.update { try $0.save([Self.resource("a")]) }
        try Data().write(to: other)
        try store.close()
        // The app can have ended while it stored something.
        try Data("Journal".utf8).write(to: directory.appendingPathComponent("resources.sqlite-journal", isDirectory: false))
        try FHIRStore.delete(fixture.file)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [other.lastPathComponent])
        #expect(try await fixture.open().resources(changedAfter: 0).isEmpty)
    }

    /// An update is complete in the file when it returns, and not only when the store is closed.
    @Test
    func resourcesAreStoredBeforeTheStoreIsClosed() async throws {
        let fixture = Fixture()
        let store = try fixture.open()
        try await store.update { try $0.save([Self.resource("a")]) }
        // As if the app ended now: the files are copied while the store is still open.
        let copy = fixture.directory.appendingPathComponent("Copy", isDirectory: true)
        try FileManager.default.copyItem(at: fixture.file.deletingLastPathComponent(), to: copy)
        let copied = try FHIRStore(.file(copy.appendingPathComponent(fixture.file.lastPathComponent, isDirectory: false)))
        #expect(Self.ids(try await copied.resources(changedAfter: 0)) == ["a"])
        try store.close()
    }
}
