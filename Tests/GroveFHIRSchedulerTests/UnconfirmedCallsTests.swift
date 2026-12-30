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


@Suite
struct UnconfirmedCallsTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    /// Only the resources are stored, so all kinds of changes have to be readable from them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changesSurviveARestart() throws {
        var store = ResourceStore()
        let revision = BackendContract.revision
        let calls: [[FHIRScheduler.Change]] = [
            [.create(try BackendContract.version("a"))],
            [.create(try BackendContract.version("b")), .end(serviceRequest: "a", lastDay: "2027-02-01", revision: revision, change: BackendContract.change)],
            [.void(serviceRequest: "b", revision: FHIRScheduler.TaskSetRevision(set: revision.set, run: 3, revision: nil), change: BackendContract.change)],
            [.complete(try BackendContract.completion("c"))],
            [.undo(task: "c", at: DateTime("2027-01-05T10:00:00.5-03:30"))],
            [.skip(try BackendContract.completion("d", status: .cancelled))],
            [.undo(task: "d", at: DateTime("2027-01-05T10:00:00Z"))]
        ]
        let list = try UnconfirmedCalls(user: "x", directory: directory)
        #expect(list.all().isEmpty)
        for changes in calls {
            let call = try list.add(try store.apply(changes))
            #expect(call.references == Set(changes.map(\.reference)))
            #expect(store.contains(call))
        }
        let stored = try UnconfirmedCalls(user: "x", directory: directory).all()
        #expect(stored.map { Set($0.changes) } == calls.map { Set($0) })
        #expect(try UnconfirmedCalls(user: "y", directory: directory).all().isEmpty)
        for call in stored {
            #expect(!ResourceStore().contains(call))
            list.remove(call.id)
        }
        #expect(list.all().isEmpty)
        try FileManager.default.removeItem(at: directory)
    }

    /// With another name, an app wouldn't find its list after an update, and wouldn't report that a call was refused.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(.enabled(if: Bundle.main.bundleIdentifier != nil, "The place depends on the bundle identifier of the app."))
    func defaultPlace() throws {
        let app = try #require(Bundle.main.bundleIdentifier)
        let expected = URL.applicationSupportDirectory.path + "/\(app)/FHIRTasks/Unconfirmed/2d711642b726b04401627ca9fbac32f5"
        #expect(try UnconfirmedCalls(user: "x").directory.path == expected)
    }

    /// Whether a call had its effect is decided by the status, because a resource can have changed again in the meantime.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func laterChangesDoNotMakeACallLookRefused() throws {
        let list = try UnconfirmedCalls(user: "x", directory: directory)
        var store = ResourceStore()
        let created = try list.add(try store.apply([.create(try BackendContract.version("a")), .complete(try BackendContract.completion("c"))]))
        let skipped = try list.add(try store.apply([.skip(try BackendContract.completion("d", status: .cancelled))]))
        #expect(!ResourceStore().contains(skipped))
        let before = store
        let changed = try list.add(try store.apply([
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change),
            .undo(task: "c", at: DateTime("2027-01-05T10:00:00+01:00")),
            .undo(task: "d", at: DateTime("2027-01-05T10:00:00+01:00"))
        ]))
        #expect(store.contains(created))
        #expect(store.contains(skipped))
        #expect(store.contains(changed))
        #expect(!before.contains(changed))
        try FileManager.default.removeItem(at: directory)
    }

    /// A backend can send the calls in this order, so it must not depend on the clock, which the user can set back.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func orderDoesNotDependOnTheClock() throws {
        let list = try UnconfirmedCalls(user: "x", directory: directory)
        var ids: [UUID] = []
        for index in 0..<12 {
            let resource = try #require(ResourceStore.Entry(try LosslessJSONValue(encoding: try BackendContract.completion("c\(index)"))))
            let call = try list.add([resource])
            let files = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL })
            let file = try #require(files.first { $0.lastPathComponent.contains(call.id.uuidString) })
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_000_000 - Double(index) * 60)], ofItemAtPath: file.path)
            ids.append(call.id)
        }
        #expect(try UnconfirmedCalls(user: "x", directory: directory).all().map(\.id) == ids)
        // The next one comes last, although the first ones are gone.
        for id in ids.prefix(5) {
            list.remove(id)
        }
        let last = try list.add([])
        #expect(list.all().map(\.id) == ids.dropFirst(5) + [last.id])
        try FileManager.default.removeItem(at: directory)
    }

    /// If the list can't be read, nobody knows which number is the next one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func addingNeedsTheOtherCalls() throws {
        let list = try UnconfirmedCalls(user: "x", directory: directory)
        let call = try list.add([])
        let folder = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.last).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
        #expect(throws: (any Error).self) {
            try list.add([])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(list.all().map(\.id) == [call.id])
        try FileManager.default.removeItem(at: directory)
    }

    /// A file that something else has written there isn't touched.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unreadableFilesAreLeftOut() throws {
        let list = try UnconfirmedCalls(user: "x", directory: directory)
        var store = ResourceStore()
        let call = try list.add(try store.apply([.create(try BackendContract.version("a"))]))
        let file = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.first { $0.pathExtension == "json" })
        try Data("{}".utf8).write(to: file.deletingLastPathComponent().appendingPathComponent("2_\(UUID().uuidString).json"))
        try Data("{}".utf8).write(to: file.deletingLastPathComponent().appendingPathComponent("other.json"))
        try Data().write(to: file.deletingLastPathComponent().appendingPathComponent("notes.txt"))
        #expect(list.all().map(\.id) == [call.id])
        try FileManager.default.removeItem(at: directory)
    }
}
