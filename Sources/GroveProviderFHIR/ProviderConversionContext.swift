//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import GroveFHIRContract


/// The facts of one provider conversion.
///
/// Persist them with an acquisition before converting, so a retry reproduces the same record version. Connection
/// ownership, consent and upstream credentials remain the caller's responsibility.
public struct ProviderConversionContext: Sendable {
    /// A provider's complete key space, never inferred from the appearance of a native identifier.
    public enum Scope: Sendable {
        /// The key space of one provider account, as Withings and Google Health use.
        case account(BusinessIdentifier)
        /// The provider's global key space, as Oura uses.
        case global(BusinessIdentifier)

        var identifier: BusinessIdentifier {
            switch self {
            case .account(let value), .global(let value): value
            }
        }
    }

    /// The producer of the exchange records.
    public let producer: ExchangeProducer
    /// The key space of the source records.
    public let scope: Scope
    /// The persisted conversion instant.
    public let instant: Date
    /// The time zone in which the source states its dates.
    public let sourceTimeZone: TimeZone
    /// The IANA name of the source time zone, as the source spells it. A fixed offset has none.
    public let sourceTimeZoneName: String?
    /// The device that recorded the source records, if known.
    public let recordingDevice: RecordingDevice?

    /// Creates the facts of a conversion.
    ///
    /// `TimeZone` reads both `UTC` and an offset of zero as `GMT`, so neither gives a name here. If the source
    /// states a zone name, use ``init(producer:scope:instant:sourceTimeZoneName:recordingDevice:)``.
    public init(
        producer: ExchangeProducer,
        scope: Scope,
        instant: Date,
        sourceTimeZone: TimeZone,
        recordingDevice: RecordingDevice? = nil
    ) {
        self.producer = producer
        self.scope = scope
        self.instant = instant
        let name = sourceTimeZone.ianaName
        // An autoupdating zone could change after its name was read.
        self.sourceTimeZone = name.flatMap(TimeZone.init(identifier:)) ?? sourceTimeZone
        self.sourceTimeZoneName = name
        self.recordingDevice = recordingDevice
    }

    /// Creates the facts of a conversion from the IANA time zone name that the source states, such as `UTC`.
    ///
    /// Records state the name as given. A name outside the IANA database, such as `PST`, is refused.
    public init(
        producer: ExchangeProducer,
        scope: Scope,
        instant: Date,
        sourceTimeZoneName name: String,
        recordingDevice: RecordingDevice? = nil
    ) throws(ProviderConversionError) {
        // The identifier of these IANA names is GMT.
        let isGMT = ["GMT", "UTC", "GMT+0", "GMT-0"].contains(name)
        guard name.hasOnlyZoneNameCharacters, let zone = TimeZone(identifier: name), isGMT || zone.ianaName == name else {
            throw .invalidTimeZone(name)
        }
        self.producer = producer
        self.scope = scope
        self.instant = instant
        self.sourceTimeZone = zone
        self.sourceTimeZoneName = name
        self.recordingDevice = recordingDevice
    }

    /// The opaque source identity conversion uses, for persistent acquisition and retry bookkeeping.
    ///
    /// A recognized token identifies its native key space; it establishes neither conversion support nor consent.
    public func sourceIdentity(
        provider: ProviderCapabilities.Provider,
        sourceType: String,
        nativeRecordID: String
    ) throws -> SourceRecordIdentity {
        try sourceIdentity(providerCode: provider.code, sourceType: sourceType, nativeRecordID: nativeRecordID)
    }

    func sourceIdentity(
        providerCode: OpaqueIdentityScope.ProviderCode,
        sourceType: String,
        nativeRecordID: String
    ) throws -> SourceRecordIdentity {
        guard !nativeRecordID.isEmpty else {
            throw ProviderConversionError.invalidNativeIdentifier
        }
        guard ProviderContract.sources.contains(where: { $0.provider == providerCode.rawValue && $0.token == sourceType }) else {
            throw ProviderConversionError.invalidSourceType
        }
        try validateScope(of: providerCode)
        return try producer.identityScope.providerRecord(
            providerCode: providerCode,
            sourceType: sourceType,
            providerScope: scope.identifier,
            nativeRecordID: nativeRecordID
        )
    }

    /// Refuses a scope other than the provider's: an account for Withings and Google Health, the global one for Oura.
    func validateScope(of provider: OpaqueIdentityScope.ProviderCode) throws(ProviderConversionError) {
        switch (provider, scope) {
        case (.oura, .global), (.withings, .account), (.googleHealthAPI, .account):
            return
        default:
            throw .invalidScope
        }
    }

    /// The same facts with the time zone of a civil day. A day in the source time zone keeps the name the source states.
    func forDay(_ day: ProviderCivilDay) -> Self {
        // Foundation compares zones by identifier, which two offsets that differ by seconds can share.
        let start = day.interval.start
        guard day.timeZone != sourceTimeZone || day.timeZone.secondsFromGMT(for: start) != sourceTimeZone.secondsFromGMT(for: start) else {
            return self
        }
        return Self(producer: producer, scope: scope, instant: instant, sourceTimeZone: day.timeZone, recordingDevice: recordingDevice)
    }
}


extension TimeZone {
    /// The names Foundation takes that the IANA database does not have.
    private static let otherNames: Set<String> = [
        "ACT", "AET", "AGT", "ART", "AST", "BET", "BST", "CAT", "CNT", "CST", "CTT", "EAT", "ECT", "IET", "IST", "JST",
        "MIT", "NET", "NST", "PLT", "PNT", "PRT", "PST", "SST", "VST",
        "Canada/East-Saskatchewan", "US/Pacific-New"
    ]

    /// The identifier if it is an IANA name and no fixed offset. `GMT` can also stand for an offset of zero.
    fileprivate var ianaName: String? {
        let isOffset = identifier == "GMT" || identifier.hasPrefix("GMT+") || identifier.hasPrefix("GMT-")
        let isOther = identifier.hasPrefix("SystemV/") || Self.otherNames.contains(identifier) || !identifier.hasOnlyZoneNameCharacters
        return isOffset || isOther ? nil : identifier
    }
}


extension String {
    private static let zoneNameCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/_+-".utf8)

    /// Foundation also takes zone names with other characters, such as `US:Pacific`.
    fileprivate var hasOnlyZoneNameCharacters: Bool {
        utf8.allSatisfy { Self.zoneNameCharacters.contains($0) }
    }
}
