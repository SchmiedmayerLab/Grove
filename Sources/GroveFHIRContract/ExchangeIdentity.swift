//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


/// The normative Grove Mobile exchange-entry identity checks a graph runs before it is accepted.
package enum ExchangeIdentity {
    /// Verifies that one Grove Identifier namespace has one graph role throughout a Bundle.
    ///
    /// The check covers nested identifier-only References and Provenance entities as well as
    /// top-level resource and entry identifiers. Untyped and non-Grove identifiers remain open.
    ///
    /// - Parameter objects: Every JSON object of the whole Bundle.
    static func validateIdentifierSystemRoles(in objects: [[String: Any]]) throws {
        var roleBySystem: [String: GroveIdentifierRole] = [:]
        for object in objects {
            guard let type = object["type"] as? [String: Any],
                  let codings = type["coding"] as? [[String: Any]] else {
                continue
            }
            let groveRoleCodings = codings.filter {
                $0["system"] as? String == Canonicals.identifierRoleCodeSystemValue
            }
            guard !groveRoleCodings.isEmpty else {
                continue
            }
            guard groveRoleCodings.count == 1,
                  let rawRole = groveRoleCodings[0]["code"] as? String,
                  let role = GroveIdentifierRole(rawValue: rawRole),
                  let system = object["system"] as? String else {
                throw ExchangeIdentityError.invalidIdentifierRole("missing")
            }
            _ = try IdentifierSystem(system)
            if let first = roleBySystem[system], first != role {
                throw ExchangeIdentityError.identifierSystemRoleMismatch(
                    system: system,
                    first: first,
                    conflicting: role
                )
            }
            roleBySystem[system] = role
        }
    }

    private enum JSONChildren {
        case object(Dictionary<String, Any>.Values.Iterator)
        case array(IndexingIterator<[Any]>)

        mutating func next() -> Any? {
            switch self {
            case .object(var iterator):
                let value = iterator.next()
                self = .object(iterator)
                return value
            case .array(var iterator):
                let value = iterator.next()
                self = .array(iterator)
                return value
            }
        }
    }

    /// Visits every JSON object of a decoded resource tree, parents before children.
    static func walkJSONObjects<E: Error>(
        _ value: Any,
        visit: ([String: Any]) throws(E) -> Void
    ) throws(E) {
        // Keep one iterator per ancestor so deep decoded input does not consume the native stack.
        var pending: [JSONChildren] = []
        var current: Any? = value
        while let node = current {
            if let children = try jsonChildren(of: node, visit: visit) {
                pending.append(children)
            }
            current = nil
            while let index = pending.indices.last {
                if let child = pending[index].next() {
                    current = child
                    break
                }
                pending.removeLast()
            }
        }
    }

    private static func jsonChildren<E: Error>(
        of value: Any,
        visit: ([String: Any]) throws(E) -> Void
    ) throws(E) -> JSONChildren? {
        // WireJSONEncoder produces native containers. Check their exact types before trying Foundation bridging.
        let valueType = type(of: value)
        if valueType == String.self {
            return nil
        }
        if valueType == [String: Any].self {
            // swiftlint:disable:next force_cast
            let object = value as! [String: Any]
            try visit(object)
            return .object(object.values.makeIterator())
        }
        if valueType == [Any].self {
            // swiftlint:disable:next force_cast
            return .array((value as! [Any]).makeIterator())
        }
        if value is NSNumber || value is NSNull {
            return nil
        }
        if let object = value as? [String: Any] {
            try visit(object)
            return .object(object.values.makeIterator())
        }
        if let array = value as? [Any] {
            return .array(array.makeIterator())
        }
        return nil
    }

    /// Validates the exact, pre-decoding namespace text of every Grove-typed Identifier in JSON.
    ///
    /// `FHIRURI` is backed by `Foundation.URL`, which can percent-encode an IRI while decoding, so
    /// stored bytes are checked before model decoding can accept a noncanonical identity in
    /// normalized form.
    package static func validateSerializedIdentifierSystems(in data: Data) throws {
        try validateSerializedIdentifierSystems(inJSON: JSONSerialization.jsonObject(with: data))
    }

    /// ``validateSerializedIdentifierSystems(in:)`` over JSON already parsed from the stored bytes.
    static func validateSerializedIdentifierSystems(inJSON json: Any) throws {
        try walkJSONObjects(json) { object in
            guard let type = object["type"] as? [String: Any],
                  let codings = type["coding"] as? [[String: Any]],
                  codings.contains(where: { $0["system"] as? String == Canonicals.identifierRoleCodeSystemValue }) else {
                return
            }
            guard let system = object["system"] as? String else {
                throw ExchangeIdentityError.missingIdentifierSystem
            }
            _ = try IdentifierSystem(system)
        }
    }

    /// Whether a value has the canonical wire form of a Grove opaque identity.
    package static func isCanonicalOpaqueIdentifierValue(_ value: String) -> Bool {
        // `v0:<key id>:<epoch>:<digest>`, read as slices of `value`. No field admits a colon or any non-ASCII byte, so
        // splitting at colon bytes accepts exactly what splitting at colon characters does.
        let utf8 = value.utf8
        guard utf8.starts(with: "v0:".utf8) else {
            return false
        }
        let keyIDStart = utf8.index(utf8.startIndex, offsetBy: 3)
        guard let keyIDEnd = utf8[keyIDStart...].firstIndex(of: 0x3A),
              let epochEnd = utf8[utf8.index(after: keyIDEnd)...].firstIndex(of: 0x3A) else {
            return false
        }
        let epoch = value[utf8.index(after: keyIDEnd)..<epochEnd]
        // The epoch is a KeyEpoch: canonical and positive.
        return OpaqueIdentityScope.isValidKeyID(value[keyIDStart..<keyIDEnd])
            && CanonicalNonnegativeDecimal.isCanonical(epoch) && epoch != "0"
            && isUnpaddedBase64URLDigest(value[utf8.index(after: epochEnd)...])
    }

    /// Whether `text` has the form of a SHA-256 digest in base64url without padding: 43 characters of `[A-Za-z0-9_-]`.
    static func isUnpaddedBase64URLDigest(_ text: some StringProtocol) -> Bool {
        text.utf8.count == 43 && text.utf8.allSatisfy { $0.isASCIIAlphaNumeric || $0 == 0x2D || $0 == 0x5F }
    }
}
