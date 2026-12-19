//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

extension ScalarObservationProfileValidation {
    /// Checks an Observation edge against the actual resource in an already validated exchange graph.
    mutating func checkReferenceTarget(
        _ reference: Reference,
        expected: ResourceType,
        gateway: Bool = false,
        writtenLiteral: String? = nil,
        location: String
    ) {
        if let declared = reference.type?.value?.url.absoluteString {
            require(
                declared == expected.rawValue || declared == "http://hl7.org/fhir/StructureDefinition/" + expected.rawValue,
                "profile.reference-type",
                location + ".type",
                "The reference declares a different resource type"
            )
        }
        guard let literal = reference.reference?.value?.string,
              let references, let resource = references.resource(for: literal) else {
            pending("profile.reference-target", location)
            return
        }

        require(resource.resourceType == expected.rawValue, "profile.reference-type", location, "The graph target has a different resource type")
        guard case .device(let device) = resource, expected == .device else {
            return
        }
        let directClaims = device.meta?.profile ?? []
        let matchesRole = gateway
            ? directClaims == [Profile.groveApplicationDevice] || directClaims == [HealthKitContract.applicationDeviceProfile]
            : references.recordingDeviceURLs.contains(literal)
        let code = gateway ? "profile.gateway-application-target" : "profile.recording-device-target"
        let reason = gateway
            ? "The gateway must name an application Device in the exchange graph"
            : "The recording Device must claim the Grove Recording Device profile"
        require(matchesRole, code, location, reason)
        let profiles = gateway
            ? GeneratedProvenanceValidation.assemblerClaims
            : [Profile.groveRecordingDevice.value?.url.absoluteString ?? ""]
        if matchesRole, targetProofs?.establishes(
            literal: literal,
            written: writtenLiteral,
            type: .device,
            profiles: profiles
        ) != true {
            pending(code + "-coverage", location)
        }
    }

    mutating func checkReferenceShape(
        _ written: LosslessJSONValue?,
        reference: Reference,
        expected: ResourceType,
        gateway: Bool = false,
        location: String
    ) {
        guard let members = written?.object else {
            pending("profile.model-content", location)
            return
        }
        checkMembers(members, allowed: ["reference", "type", "identifier"], location: location)
        if let identifier = members["identifier"] {
            // R4 Reference.identifier need not contain a complete business identifier outside the exchange graph.
            checkIdentifier(
                identifier,
                location: location + ".identifier",
                requiresRole: false,
                requiresBusinessIdentifier: references != nil
            )
        }
        checkReferenceTarget(
            reference, expected: expected, gateway: gateway, writtenLiteral: members["reference"]?.string, location: location
        )
    }

    mutating func checkReferenceExtension(
        _ members: [String: LosslessJSONValue],
        typed: ModelsR4.Extension,
        gateway: Bool,
        location: String
    ) {
        checkMembers(members, allowed: ["url", "valueReference"], location: location)
        require(members["extension"] == nil, "profile.extension-nested", location, "Reference extensions forbid child extensions")
        guard case .reference(let reference)? = typed.value else {
            fail("profile.extension-value", location, "This extension requires valueReference")
            return
        }
        checkReferenceShape(
            members["valueReference"],
            reference: reference,
            expected: gateway ? .device : .researchStudy,
            gateway: gateway,
            location: location + ".valueReference"
        )
    }

    mutating func checkEffectiveTimezoneShape(
        _ root: [String: LosslessJSONValue],
        dateTime: WrittenFHIRInstant.ParseResult,
        period: WrittenFHIRPeriod
    ) {
        checkTimezoneMetadata(root["_effectiveDateTime"], timestamp: dateTime, location: "Observation._effectiveDateTime")
        if let members = root["effectivePeriod"]?.object {
            checkTimezoneMetadata(members["_start"], timestamp: period.start, location: "Observation.effectivePeriod._start")
            checkTimezoneMetadata(members["_end"], timestamp: period.end, location: "Observation.effectivePeriod._end")
        }
    }

    private mutating func checkTimezoneMetadata(
        _ written: LosslessJSONValue?, timestamp: WrittenFHIRInstant.ParseResult, location: String
    ) {
        guard let written else {
            return
        }
        guard let members = written.object else {
            pending("profile.element-coverage", location)
            return
        }
        checkMembers(members, allowed: ["extension"], location: location)
        let extensions = members["extension"]?.array ?? []
        let timezone = Canonicals.timezone.value?.url.absoluteString
        require(
            extensions.filter { $0.object?["url"]?.string == timezone }.count <= 1,
            "profile.extension-slice",
            location + ".extension",
            "The timezone slice is a singleton on each effective primitive"
        )
        for (index, value) in extensions.enumerated() {
            let path = location + ".extension[\(index)]"
            guard let extensionMembers = value.object, extensionMembers["url"]?.string == timezone else {
                pending("profile.extension-coverage", path)
                continue
            }
            checkTimezoneExtension(extensionMembers, timestamp: timestamp, location: path)
        }
    }

    private mutating func checkTimezoneExtension(
        _ members: [String: LosslessJSONValue], timestamp: WrittenFHIRInstant.ParseResult, location: String
    ) {
        checkMembers(members, allowed: ["url", "valueCode"], location: location)
        require(members["extension"] == nil, "profile.extension-nested", location, "Timezone forbids child extensions")
        let choices = Set(members.keys.filter { $0.hasPrefix("value") || $0.hasPrefix("_value") }.map {
            $0.hasPrefix("_") ? String($0.dropFirst()) : $0
        })
        require(choices == ["valueCode"], "profile.extension-value", location, "Timezone requires valueCode")
        guard let code = members["valueCode"]?.string else {
            pending("profile.extension-primitive", location)
            return
        }
        guard choices == ["valueCode"], members["extension"] == nil else {
            return
        }
        let membership = PinnedTimezoneRules.membership(zone: code)
        let complete = requiredCodeSets["http://hl7.org/fhir/ValueSet/timezones"]
        if membership == .unknown || complete?.contains(Data(code.utf8)) == false {
            fail("profile.required-binding", location + ".valueCode", "The timezone code is outside the exact required value set")
            return
        }
        if membership == .indeterminate {
            pending("profile.required-terminology", location + ".valueCode")
            pending("profile.timezone-offset", location)
            return
        }
        // The original JSON supplies the represented instant and offset. No rounded model or host zone lookup is used.
        guard case let .exact(instant) = timestamp else {
            pending("profile.timezone-offset", location)
            return
        }
        switch PinnedTimezoneRules.agreement(zone: code, utcSecond: instant.utcSecond, writtenOffsetMinutes: instant.offsetMinutes) {
        case .matches:
            break
        case .mismatch(let expectedSeconds):
            let reason = expectedSeconds.isMultiple(of: 60)
                ? "The represented offset disagrees with the pinned IANA timezone"
                : "The historical IANA offset cannot be represented in whole FHIR minutes"
            fail("profile.timezone-offset", location, reason)
        case .unknownZone, .indeterminate:
            pending("profile.timezone-offset", location)
        }
    }
}
