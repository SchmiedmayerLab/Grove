//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import ModelsR4


/// A repository-assigned logical Resource id.
///
/// Source identities and UUID URNs belong in business identifiers and Bundle fullUrls;
/// this type exists only for callers that already have a repository id assignment.
public struct RepositoryID: Hashable, Sendable {
    // Match the FHIR id grammar on bytes to exclude Unicode equivalents of ASCII characters.
    private static let allowedBytes = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-.".utf8)

    public let rawValue: String

    public var primitive: FHIRPrimitive<FHIRString> {
        rawValue.asFHIRStringPrimitive()
    }

    public init(_ rawValue: String) throws(ExchangeIdentityError) {
        guard Self.isValidFHIRID(rawValue) else {
            throw .invalidRepositoryID(rawValue)
        }
        self.rawValue = rawValue
    }

    static func isValidFHIRID(_ value: String) -> Bool {
        let bytes = value.utf8
        return (1...64).contains(bytes.count) && bytes.allSatisfy(allowedBytes.contains)
    }
}
