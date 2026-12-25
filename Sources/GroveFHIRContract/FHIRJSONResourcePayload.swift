//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// The package facade and the one strict scanner it shares stay together so adapters cannot
// accidentally select a less strict parser.
// swiftlint:disable file_types_order

public import Foundation


/// Package-local validation shared by adapters that carry release-neutral FHIR JSON bytes.
package enum FHIRJSONResourcePayload {
    package enum ValidationError: Error, Equatable, Sendable {
        case invalidJSON
        case duplicateObjectKey(String)
        case invalidResourceType
    }

    /// Validates the syntax Grove can prove without interpreting or rewriting an issuer's resource.
    package static func validate(_ data: Data) throws(ValidationError) {
        do {
            try StrictJSONScanner(data.span).validate()
        } catch .duplicateMember(let name) {
            throw .duplicateObjectKey(name)
        } catch {
            throw .invalidJSON
        }
        guard let envelope = try? JSONDecoder().decode(ResourceEnvelope.self, from: data),
              Self.isFHIRResourceType(envelope.resourceType) else {
            throw .invalidResourceType
        }
    }

    private static func isFHIRResourceType(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        guard let first = scalars.first,
              (65...90).contains(first.value) else {
            return false
        }
        return scalars.dropFirst().allSatisfy {
            (65...90).contains($0.value)
                || (97...122).contains($0.value)
                || (48...57).contains($0.value)
        }
    }
}


private struct ResourceEnvelope: Decodable {
    let resourceType: String
}


/// Validates UTF-8 JSON objects and arrays before decoding.
public enum StrictJSONDocument {
    /// Why a document was refused.
    public enum ValidationError: Error, Equatable, Sendable {
        /// The bytes are not one UTF-8 JSON document.
        case invalidJSON
        /// The document starts with a byte-order mark.
        case byteOrderMark
        /// The document is a single value instead of an object or array.
        case scalarRoot
        /// One object states a member more than once. The associated value is the decoded member name.
        case duplicateMember(String)
        /// A number is not finite.
        case nonFiniteNumber
        /// Objects and arrays are nested too deeply.
        case nestingLimit
    }

    /// Rejects malformed JSON and duplicate object members, including escaped names.
    ///
    /// Canonically equivalent names, such as `currentKeyID` spelled with the Kelvin sign, count as duplicates by
    /// default. `JSONDecoder` and Swift dictionaries treat them as one name and keep only one of the values.
    ///
    /// - Parameters:
    ///   - data: The UTF-8 bytes of one JSON object or array.
    ///   - rejectCanonicalAliases: Pass `false` only if every consumer compares member names byte by byte.
    public static func validate(_ data: Data, rejectCanonicalAliases: Bool = true) throws(ValidationError) {
        try StrictJSONScanner(data.span, rejectCanonicalAliases: rejectCanonicalAliases).validate()
    }
}


/// The one strict JSON recognizer Grove producers validate byte-preserved payloads with.
///
/// Foundation's JSON APIs accept duplicate object members and retain only one value, so a decoded
/// dictionary alone cannot validate byte-preserved native evidence. The walk is over bytes and
/// depth-capped, so a deeply nested payload refuses instead of overflowing the stack.
///
/// A scanner reads its document once, as ``validate()`` consumes it, and borrows the bytes instead of copying them.
package struct StrictJSONScanner: ~Copyable, ~Escapable {
    package typealias ScanError = StrictJSONDocument.ValidationError

    private enum MemberName: Hashable {
        case decodedBytes(Data)
        case canonical(String)
    }

    private static let nestingLimit = 512

    private let bytes: Span<UInt8>
    private let rejectCanonicalAliases: Bool
    private var offset = 0

    private var current: UInt8? {
        offset < bytes.count ? bytes[offset] : nil
    }

    @_lifetime(copy bytes)
    package init(_ bytes: Span<UInt8>, rejectCanonicalAliases: Bool = true) {
        self.bytes = bytes
        self.rejectCanonicalAliases = rejectCanonicalAliases
    }

    package consuming func validate() throws(ScanError) {
        guard !(bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) else {
            throw .byteOrderMark
        }
        skipWhitespace()
        guard let first = current, first == 0x7B || first == 0x5B else {
            throw .scalarRoot
        }
        try parseValue(depth: 0)
        skipWhitespace()
        guard offset == bytes.count else {
            throw .invalidJSON
        }
    }

    private mutating func parseValue(depth: Int) throws(ScanError) {
        guard depth <= Self.nestingLimit else {
            throw .nestingLimit
        }
        skipWhitespace()
        guard let current else {
            throw .invalidJSON
        }
        switch current {
        case 0x7B: try parseObject(depth: depth + 1)
        case 0x5B: try parseArray(depth: depth + 1)
        case 0x22: _ = try scanString()
        case 0x74: try consume("true")
        case 0x66: try consume("false")
        case 0x6E: try consume("null")
        case 0x2D, 0x30...0x39: try parseNumber()
        default: throw .invalidJSON
        }
    }

    private mutating func parseObject(depth: Int) throws(ScanError) {
        offset += 1
        skipWhitespace()
        if current == 0x7D {
            offset += 1
            return
        }
        var members: Set<MemberName> = []
        while true {
            skipWhitespace()
            let member = try parseName()
            let name: MemberName = rejectCanonicalAliases ? .canonical(member) : .decodedBytes(Data(member.utf8))
            guard members.insert(name).inserted else {
                throw .duplicateMember(member)
            }
            skipWhitespace()
            try consumeByte(0x3A)
            try parseValue(depth: depth)
            skipWhitespace()
            if current == 0x7D {
                offset += 1
                return
            }
            try consumeByte(0x2C)
        }
    }

    private mutating func parseArray(depth: Int) throws(ScanError) {
        offset += 1
        skipWhitespace()
        if current == 0x5D {
            offset += 1
            return
        }
        while true {
            try parseValue(depth: depth)
            skipWhitespace()
            if current == 0x5D {
                offset += 1
                return
            }
            try consumeByte(0x2C)
        }
    }

    private mutating func parseName() throws(ScanError) -> String {
        let (contents, hasEscape) = try scanString()
        guard hasEscape else {
            return bytes.string(in: contents)
        }
        let quoted = bytes.extracting((contents.lowerBound - 1)..<(contents.upperBound + 1)).withUnsafeBufferPointer { Data($0) }
        guard let decoded = try? JSONDecoder().decode(String.self, from: quoted) else {
            throw .invalidJSON
        }
        return decoded
    }

    /// Checks one string in place, without decoding it. Every byte outside a string must be ASCII, so this is also the
    /// document's UTF-8 check.
    private mutating func scanString() throws(ScanError) -> (contents: Range<Int>, hasEscape: Bool) {
        try consumeByte(0x22)
        let start = offset
        var hasEscape = false
        var combinedBytes: UInt8 = 0
        while let byte = current {
            switch byte {
            case 0x00...0x1F:
                throw .invalidJSON
            case 0x22:
                let contents = start..<offset
                guard combinedBytes < 0x80 || bytes.isValidUTF8(in: contents) else {
                    throw .invalidJSON
                }
                offset += 1
                return (contents, hasEscape)
            case 0x5C:
                hasEscape = true
                try parseEscape()
            default:
                combinedBytes |= byte
                offset += 1
            }
        }
        throw .invalidJSON
    }

    private mutating func parseEscape() throws(ScanError) {
        offset += 1
        switch current {
        case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
            offset += 1
        case 0x75:
            offset += 1
            let unit = try parseCodeUnit()
            guard !UTF16.isTrailSurrogate(unit) else {
                throw .invalidJSON
            }
            if UTF16.isLeadSurrogate(unit) {
                try consumeByte(0x5C)
                try consumeByte(0x75)
                guard UTF16.isTrailSurrogate(try parseCodeUnit()) else {
                    throw .invalidJSON
                }
            }
        default:
            throw .invalidJSON
        }
    }

    private mutating func parseCodeUnit() throws(ScanError) -> UInt16 {
        var unit: UInt16 = 0
        for _ in 0..<4 {
            switch current {
            case .some(let digit) where (0x30...0x39).contains(digit): unit = unit << 4 | UInt16(digit - 0x30)
            case .some(let digit) where (0x41...0x46).contains(digit): unit = unit << 4 | UInt16(digit - 0x37)
            case .some(let digit) where (0x61...0x66).contains(digit): unit = unit << 4 | UInt16(digit - 0x57)
            default: throw .invalidJSON
            }
            offset += 1
        }
        return unit
    }

    private mutating func parseNumber() throws(ScanError) {
        let start = offset
        if current == 0x2D {
            offset += 1
        }
        guard let first = current else {
            throw .invalidJSON
        }
        if first == 0x30 {
            offset += 1
            if let current, (0x30...0x39).contains(current) {
                throw .invalidJSON
            }
        } else {
            guard (0x31...0x39).contains(first) else {
                throw .invalidJSON
            }
            repeat { offset += 1 } while current.map { (0x30...0x39).contains($0) } == true
        }
        if current == 0x2E {
            offset += 1
            try consumeDigits()
        }
        if current == 0x65 || current == 0x45 {
            offset += 1
            if current == 0x2B || current == 0x2D {
                offset += 1
            }
            try consumeDigits()
        }
        guard let value = Double(bytes.string(in: start..<offset)), value.isFinite else {
            throw .nonFiniteNumber
        }
    }

    private mutating func consumeDigits() throws(ScanError) {
        guard let digit = current, (0x30...0x39).contains(digit) else {
            throw .invalidJSON
        }
        repeat { offset += 1 } while current.map { (0x30...0x39).contains($0) } == true
    }

    private mutating func consume(_ text: StaticString) throws(ScanError) {
        for byte in String(describing: text).utf8 {
            try consumeByte(byte)
        }
    }

    private mutating func consumeByte(_ byte: UInt8) throws(ScanError) {
        guard current == byte else {
            throw .invalidJSON
        }
        offset += 1
    }

    private mutating func skipWhitespace() {
        while let current, [0x20, 0x09, 0x0A, 0x0D].contains(current) {
            offset += 1
        }
    }
}
