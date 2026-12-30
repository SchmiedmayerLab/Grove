//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import GroveFHIRContract
import HealthKit
import ModelsR4


/// The opaque identity of one `HKHealthConceptIdentifier`: the secure archive HealthKit already treats as the concept,
/// hashed into the UUID the exporter reports, and minted as the source-context identifier a statement and a dose share.
@available(iOS 26, macOS 26, watchOS 26, *)
struct HealthKitConceptIdentity: Sendable {
    /// The archived identifier, base64, which never travels on the wire.
    let nativeContextID: String
    /// The UUID the exporter reports for a medication that is no sample.
    let uuid: UUID

    /// The native record id the source-record identity keys: the derived UUID, lowercase.
    var nativeRecordID: String { uuid.uuidString.lowercased() }

    /// Archives `identifier`. A concept HealthKit cannot archive is a shape the mapping cannot name.
    init(_ identifier: HKHealthConceptIdentifier) throws(HealthKitConversionError.ValueFailure) {
        let archived: Data
        do {
            archived = try NSKeyedArchiver.archivedData(withRootObject: identifier, requiringSecureCoding: true)
        } catch {
            throw .shapeInvalid
        }
        guard !archived.isEmpty else {
            throw .shapeInvalid
        }
        nativeContextID = archived.base64EncodedString()
        uuid = Self.uuid(from: archived)
    }

    /// A UUID whose first sixteen bytes are the SHA-256 of `data`, with RFC 4122 version and variant bits.
    private static func uuid(from data: Data) -> UUID {
        var bytes = Array(SHA256.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// The source-context identifier of `scope` for this concept, typed `medication-health-concept`.
    func sourceContext(of scope: ExchangeEnvelope.Scope) throws -> Identifier {
        try scope.identityScope.sourceContext(
            adapterID: scope.adapter.adapterID,
            contextType: "medication-health-concept",
            repositoryScope: scope.repositoryScope,
            nativeContextID: nativeContextID
        ).fhirIdentifier
    }
}

#endif
