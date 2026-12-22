//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// A resolved Bundle's record inventory and the canonical entries needed to emit its records.
/// The plan stores entry bytes once and an ordered list of entry indices per record.
public struct ExchangeRecordPlan: Sendable {
    struct Member: Sendable {
        let sourceRecord: BusinessIdentifier
        let version: RecordVersion
        let outputFullURLs: [String]
        let entryIndices: [Int]
        let framing: ExchangeGraph.Kind.BundleFraming
    }

    private let kind: ExchangeRecord.Kind
    private let subject: BusinessIdentifier?
    private let entries: [(fullURL: String, json: Data)]
    private let members: [Member]
    private let byteCounts: [Int]

    /// The sum of the exact canonical record sizes, counting shared entries once per record that carries them.
    public let totalByteCount: Int

    /// Record indices in lifecycle Provenance entry order.
    public var indices: Range<Int> {
        members.indices
    }

    init(
        kind: ExchangeRecord.Kind, subject: BusinessIdentifier?, entries: [(fullURL: String, json: Data)], members: [Member]
    ) throws(ExchangeGraphError) {
        self.kind = kind
        self.subject = subject
        self.entries = entries
        self.members = members
        var total = 0
        var sizes: [Int] = []
        sizes.reserveCapacity(members.count)
        for member in members {
            var size = member.framing.overhead(entryCount: member.entryIndices.count)
            for index in member.entryIndices {
                size = try Self.adding(size, entries[index].json.count)
            }
            total = try Self.adding(total, size)
            sizes.append(size)
        }
        self.byteCounts = sizes
        self.totalByteCount = total
    }

    private static func adding(_ left: Int, _ right: Int) throws(ExchangeGraphError) -> Int {
        let (sum, overflow) = left.addingReportingOverflow(right)
        guard !overflow else {
            throw .invalidEntries("Canonical record byte count cannot be represented")
        }
        return sum
    }

    /// The record version at an index in ``indices``.
    public func version(at index: Int) -> RecordVersion {
        members[index].version
    }

    /// The exact canonical record size at an index in ``indices``.
    public func byteCount(at index: Int) -> Int {
        byteCounts[index]
    }

    /// Emits the canonical record at an index in ``indices``.
    public func record(at index: Int) -> ExchangeRecord {
        let member = members[index]
        return ExchangeRecord(
            kind: kind,
            subject: subject,
            sourceRecord: member.sourceRecord,
            version: member.version,
            outputFullURLs: member.outputFullURLs,
            entries: member.entryIndices.map { entries[$0] },
            framing: member.framing
        )
    }
}
