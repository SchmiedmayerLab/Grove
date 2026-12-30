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
import struct ModelsR4.CodeableConcept
import struct ModelsR4.Coding
import Testing


/// Tests what skipping stores, and what it means for other devices. `FollowUpTests` checks what the user sees on one device.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct SkippingTests {
    /// The fields of "A completion" in `docs/fhir-scheduler/data-format.md`, without an output. The JSON is written by hand, so nothing else can be in it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func skippedTaskIsStoredAsInTheDocument() async throws {
        let now = try Date("2027-01-05T03:42:05Z", strategy: .iso8601)
        let timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let backend = ControllableBackend("Patient/example")
        let scheduler = FHIRScheduler(
            identifierSystem: "https://example.org/my-app/tasks",
            backend: backend,
            environment: FHIRScheduler.Environment(now: { now }, timeZone: { timeZone })
        )
        let tasks = [
            TaskDefinition(id: "walk", title: "Walk", schedule: .daily()),
            TaskDefinition(id: "bp", title: "Blood pressure", schedule: .daily(at: "09:00"))
        ]
        try await scheduler.register(tasks, as: .main, revision: 1)
        let reason = CodeableConcept(coding: [Coding(code: "no-cuff", system: "https://example.org/my-app/reasons")], text: "No cuff")
        for occurrence in scheduler.occurrences(on: "2027-01-05") {
            let isTimed = occurrence.time != nil
            try await scheduler.skip(occurrence, reason: isTimed ? reason : nil)
            guard case .skip(let resource) = await backend.saved.last?.first else {
                Issue.record("The skip isn't stored.")
                return
            }
            let id = try #require(resource.id?.value?.string)
            #expect(UUID(uuidString: id)?.uuidString.lowercased() == id)
            let statusReason = #""statusReason": {"coding": [{"system": "https://example.org/my-app/reasons", "code": "no-cuff"}], "text": "No cuff"},"#
            let expected = """
            {
              "resourceType": "Task",
              "id": "\(id)",
              "extension": [
                {
                  "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-occurrence",
                  "extension": [{ "url": "date", "valueDate": "2027-01-05" }\(isTimed ? #", { "url": "time", "valueTime": "09:00:00" }"# : "")]
                }
              ],
              "status": "cancelled",
              \(isTimed ? statusReason : "")
              "intent": "order",
              "focus": {
                "reference": "ServiceRequest/\(try #require(occurrence.version?.id))",
                "identifier": { "system": "https://example.org/my-app/tasks", "value": "\(isTimed ? "bp" : "walk")" }
              },
              "for": { "reference": "Patient/example" },
              "executionPeriod": { "end": "2027-01-05T09:12:05+05:30" },
              "authoredOn": "2027-01-05T09:12:05+05:30",
              "lastModified": "2027-01-05T09:12:05+05:30"
            }
            """
            #expect(try LosslessJSONValue(encoding: resource) == LosslessJSONValue(parsing: Data(expected.utf8)))
        }
        #expect(await backend.saved.count == 4)
    }

    /// Two devices have skipped the same occurrence before they knew about each other. If one skip stayed, the occurrence wouldn't be open again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingTakesBackTheSkipsOfAllDevices() async throws {
        let server = TestServer()
        let clock = try FHIRSchedulerTests.Clock("2027-01-05T09:00:00Z")
        let devices = [await FHIRSchedulerTests.Device(server, clock), await FHIRSchedulerTests.Device(server, clock)]
        try await devices[0].register()
        while devices[1].states != [.open] {
            try await Task.sleep(for: .milliseconds(2))
        }
        for device in devices {
            try await device.scheduler.skip(device.occurrence)
            clock.now += 60
        }
        for device in devices {
            await device.backend.send()
        }
        while try devices.contains(where: { try $0.occurrence.skips.count < 2 }) {
            try await Task.sleep(for: .milliseconds(2))
        }
        try await devices[1].scheduler.undoSkipping(devices[1].occurrence)
        #expect(devices[1].states == [.open])
        await devices[1].backend.send()
        while devices[0].states != [.open] {
            try await Task.sleep(for: .milliseconds(2))
        }
        let stored = await server.resources().filter { $0.key.hasPrefix("Task/") }
        #expect(stored.values.map { $0["status"]?.text } == ["entered-in-error", "entered-in-error"])
        #expect(devices.flatMap(\.scheduler.issues).isEmpty)
    }

    /// Something that the user did wasn't stored, so the app has to know about it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func refusalIsReported(isUndo: Bool) async throws {
        let server = TestServer()
        let device = await FHIRSchedulerTests.Device(server, try FHIRSchedulerTests.Clock("2027-01-05T09:00:00Z"))
        try await device.register()
        try await device.scheduler.skip(device.occurrence)
        let id = try #require(device.occurrence.skips.first?.id)
        if isUndo {
            await device.backend.send()
            try await device.scheduler.undoSkipping(device.occurrence)
        }
        #expect(device.states == [isUndo ? .open : .skipped])
        await server.refuse { $0.reference.hasPrefix("Task/") }
        await device.backend.send()
        while device.scheduler.issues.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(device.states == [isUndo ? .skipped : .open])
        #expect(device.scheduler.issues.count == 1)
        guard case .refused(let changes, _) = device.scheduler.issues.first else {
            Issue.record("The refused change isn't reported.")
            return
        }
        #expect(changes.map(\.fingerprint) == [isUndo ? "undo Task/\(id)" : "skip Task/\(id)"])
    }
}
