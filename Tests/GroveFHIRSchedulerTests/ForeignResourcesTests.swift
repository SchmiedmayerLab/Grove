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
import Testing


/// Tests what the scheduler makes of resources that a server or someone else has written, see `docs/fhir-scheduler/data-format.md`.
@Suite(.timeLimit(.minutes(1)))
struct ForeignResourcesTests {
    /// The state with one version of a daily task, which has some more or other fields.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func state(extensions: String = "", category: String? = nil) throws -> SchedulerState {
        var json = try LosslessJSONValue(encoding: BackendContract.version("a"))
        let added = extensions.replacing("@", with: SchedulerFormat.root + "StructureDefinition/grove-scheduler-")
        json["extension"] = try LosslessJSONValue(parsing: Data("[\(added)]".utf8))
        json["category"] = try category.map { try LosslessJSONValue(parsing: Data($0.utf8)) }
        var store = ResourceStore()
        store.load(json)
        return SchedulerState(store.snapshot(generation: 0))
    }

    /// Something else is stored where only the tasks should be. The app hears of it, and everything else goes on.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    @MainActor
    func otherTypesOfResourcesAreReported() async throws {
        let backend = ControllableBackend()
        await backend.load(try LosslessJSONValue(encoding: BackendContract.version("a")))
        let observation = #"{"resourceType": "Observation", "id": "a", "status": "final", "code": {"text": "x"}}"#
        await backend.load(try LosslessJSONValue(parsing: Data(observation.utf8)))
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks")
        try await scheduler.connect(to: backend)
        #expect(scheduler.issues.count == 1)
        guard case .unsupported(let resource) = scheduler.issues.first else {
            Issue.record("The resource isn't reported.")
            return
        }
        #expect(resource.reference == "Observation/a")
        #expect(resource.task == nil)
        #expect(resource.reason.contains("'Observation'"))
        #expect(scheduler.occurrences(on: "2027-01-05").count == 1)
        let task = TaskDefinition(id: "b", title: "B", schedule: .daily())
        #expect(try await scheduler.register([task], as: .main, revision: 1) == .done)
    }

    /// A mark that isn't complete or appears twice doesn't say who has written the version.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registrationMarkHasToBeCompleteAndUnique() throws {
        let set = #"{"url": "set", "valueUri": "https://example.org/set"}"#
        let run = #"{"url": "run", "valuePositiveInt": 1}"#
        let revision = #"{"url": "revision", "valueUnsignedInt": 1}"#
        let version = #"{"url": "version", "valueId": "a"}"#
        func mark(_ parts: String...) -> String {
            #"{"url": "@registration", "extension": [\#(parts.joined(separator: ", "))]}"#
        }
        let complete = mark(set, run, revision, version)
        #expect(try Self.state(extensions: complete).unsupported.isEmpty)
        for extensions in [mark(set, run, revision), "\(complete), \(complete)", mark(set, run, revision, version, version)] {
            let state = try Self.state(extensions: extensions)
            #expect(state.unsupported.map(\.reference) == ["ServiceRequest/a"], "\(extensions)")
            #expect(state.occurrences(in: "2027-01-05"..."2027-01-05").isEmpty, "\(extensions)")
        }
    }

    /// FHIR lets a field say only why its value is missing. An empty text or a zero would be something that nobody has attached.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func valuesWithoutContentAreLeftOut() throws {
        let missing = #"{"extension": [{"url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"}]}"#
        func pair(_ key: String, _ part: String, _ field: String) -> String {
            #"{"url": "@value", "extension": [{"url": "key", "valueString": "\#(key)"}, {"url": "\#(part)", \#(field)}]}"#
        }
        let types = ["String", "Integer", "Decimal", "Boolean"]
        let pairs = types.map { pair($0, "value", #""_value\#($0)": \#(missing)"#) }
            + [pair("json", "json", #""_valueString": \#(missing)"#), pair("known", "value", #""valueInteger": 1"#)]
        let state = try Self.state(extensions: pairs.joined(separator: ", "))
        #expect(state.unsupported.isEmpty)
        #expect(state.occurrences(in: "2027-01-05"..."2027-01-05").map(\.version?.userInfo) == [["known": 1]])
    }

    /// A server can add codes of its own, or a category that is only a text. The first one that an app can compare with its own counts.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        (#"[{"coding": [{"code": "x"}, {"system": "urn:a"}, {"system": "urn:a", "code": "y"}, {"system": "urn:b", "code": "z"}]}]"#, "y"),
        (#"[{"text": "x"}, {"coding": [{"system": "urn:a", "code": "y"}]}, {"coding": [{"system": "urn:b", "code": "z"}]}]"#, "y"),
        (#"[{"text": "x"}, {"coding": [{"code": "x"}]}]"#, nil)
    ])
    func firstCompleteCategoryCounts(category: String, code: String?) throws {
        let state = try Self.state(category: category)
        #expect(state.unsupported.isEmpty)
        let version = try #require(state.occurrences(in: "2027-01-05"..."2027-01-05").first?.version)
        #expect(version.category == code.map { TaskDefinition.Category(system: "urn:a", code: $0) })
    }
}
