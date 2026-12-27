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
/// resources of earlier ones. A call is therefore stored completely or not at all (B9), and storing it doesn't rewrite the file. Because a resource
/// changes at most once, the file never gets larger than twice of what it has to contain.
@available(iOS 18, macOS 15, watchOS 11, *)
struct ResourceLog: Sendable {
    private static let newline = UInt8(ascii: "\n")

    private let file: URL
    private(set) var store = ResourceStore()
    /// The number of bytes that belong to complete lines. Everything after them is from a call that was interrupted and never returned.
    private var length: UInt64 = 0

    /// Reads the file, or starts with no resources if there is none.
    init(file: URL) async throws {
        self.file = file
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            // Any other error means that there can be a file. `FileManager.fileExists` can't tell the two apart.
            return
        }
        let complete = data.lastIndex(of: Self.newline).map { data[...$0] } ?? Data()
        length = UInt64(complete.count)
        // Reading JSON takes the most time, so this uses all cores.
        let lines = ArraySlice(complete.split(separator: Self.newline).enumerated())
        let resources = await ConcurrentBuild.map(lines, width: ConcurrentBuild.defaultWidth) { index, line in
            Result { try Self.resources(in: Data(line), number: index + 1) }
        }
        for resource in try resources.flatMap({ try $0.get() }) {
            store.load(resource)
        }
    }

    private static func resources(in line: Data, number: Int) throws -> [ResourceStore.Entry] {
        let bundle: LosslessJSONValue
        do {
            bundle = try LosslessJSONValue(parsing: line)
        } catch {
            throw DamagedFile(line: number, reason: error)
        }
        guard bundle["resourceType"]?.text == "Bundle", case .array(let entries) = bundle["entry"] else {
            throw DamagedFile(line: number, reason: nil)
        }
        return try entries.map { entry in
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
        if let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64, size >= length {
            try write(Self.line(with: updated.map(\.json)))
        } else {
            // There is no file yet, or someone has deleted it while the app was running.
            var complete = store
            complete.load(updated)
            let data = Data(complete.allJSON.map { Self.line(with: [$0]) }.joined())
            try FileManager.default.prepareForWriting(to: file)
            try data.write(to: file, options: .atomic)
            length = UInt64(data.count)
        }
        store.load(updated)
    }

    /// Writes a line behind the complete ones.
    private mutating func write(_ line: Data) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer {
            try? handle.close()
        }
        // Removes what an interrupted or failed call has left behind.
        try handle.truncate(atOffset: length)
        try handle.seek(toOffset: length)
        do {
            try handle.write(contentsOf: line)
            try handle.synchronize()
        } catch {
            // Nothing of a call that fails may stay behind.
            try? handle.truncate(atOffset: length)
            throw error
        }
        length += UInt64(line.count)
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
