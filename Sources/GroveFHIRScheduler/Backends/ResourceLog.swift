//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import GroveFoundation


/// A file with all resources of one user.
///
/// Every line is a FHIR `Bundle` with the resources that one call to ``append(_:)`` has changed, in their new form. A later line replaces the
/// resources of earlier ones. A call is therefore stored completely or not at all (B9), and storing it doesn't rewrite the file.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ResourceLog: Sendable {
    private static let newline = UInt8(ascii: "\n")

    private let file: URL
    private(set) var store = ResourceStore()

    /// Reads the file, or starts with no resources if there is none.
    init(file: URL) async throws {
        self.file = file
        guard FileManager.default.itemExists(at: file) else {
            return
        }
        let data = try Data(contentsOf: file)
        // A line without a newline is from a call that was interrupted and never returned.
        let complete = data.lastIndex(of: Self.newline).map { data[...$0] } ?? Data()
        let lines = complete.split(separator: Self.newline)
        // Reading JSON takes the most time, so this uses all cores.
        let resources = await ConcurrentBuild.map(ArraySlice(lines.enumerated()), width: ConcurrentBuild.defaultWidth) { index, line in
            Result { try Self.resources(in: Data(line), number: index + 1) }
        }
        var numberOfResources = 0
        for resources in resources {
            for resource in try resources.get() {
                store.load(resource)
                numberOfResources += 1
            }
        }
        if complete.count != data.count || numberOfResources > 2 * store.count + 100 {
            try rewrite()
        }
    }

    private static func resources(in line: Data, number: Int) throws -> [ResourceStore.Entry] {
        let bundle: LosslessJSONValue
        do {
            bundle = try LosslessJSONValue(parsing: line)
        } catch {
            throw DamagedFile(line: number, reason: error)
        }
        return try (bundle["entry"]?.elements ?? []).map { entry in
            guard let resource = entry["resource"].flatMap(ResourceStore.Entry.init(_:)) else {
                throw DamagedFile(line: number, reason: nil)
            }
            return resource
        }
    }

    private static func line(with resources: [LosslessJSONValue]) -> Data {
        let bundle: LosslessJSONValue = .object([
            "resourceType": .string("Bundle"),
            "type": .string("collection"),
            "entry": .array(resources.map { .object(["resource": $0]) })
        ])
        // The JSON contains no line breaks, because they are escaped in strings.
        return bundle.canonicalBytes() + [newline]
    }

    /// Applies changes that belong together, and stores them in the file.
    mutating func append(_ changes: [SchedulerChange]) throws {
        let updated = try store.result(of: changes)
        guard !updated.isEmpty else {
            return
        }
        try write(Self.line(with: updated.map(\.json)))
        for entry in updated {
            store.load(entry)
        }
    }

    private func write(_ line: Data) throws {
        if !FileManager.default.itemExists(at: file) {
            try FileManager.default.prepareForWriting(to: file)
            try Data().write(to: file, options: .withoutOverwriting)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer {
            try? handle.close()
        }
        let end = try handle.seekToEnd()
        do {
            try handle.write(contentsOf: line)
            try handle.synchronize()
        } catch {
            // Nothing of a call that fails may stay behind.
            try? handle.truncate(atOffset: end)
            throw error
        }
    }

    /// Replaces the file by one that contains every resource once.
    private func rewrite() throws {
        // One line per resource, so that several cores can read them.
        let lines = store.allJSON.map { Self.line(with: [$0]) }
        try Data(lines.joined()).write(to: file, options: .atomic)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ResourceLog {
    /// A line of the file can't be read. The file is left as it is.
    struct DamagedFile: Error, CustomStringConvertible {
        let line: Int
        let reason: (any Error)?

        var description: String {
            "Line \(line) of the file is damaged" + (reason.map { ": \($0)" } ?? ".")
        }
    }
}
