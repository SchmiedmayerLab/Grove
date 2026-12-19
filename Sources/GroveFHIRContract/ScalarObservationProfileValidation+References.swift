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
        if gateway {
            // The exchange graph admits exact direct Device claim modes. The gateway edge identifies an application.
            let profiles = device.meta?.profile ?? []
            require(
                profiles == [Profile.groveApplicationDevice] || profiles == [HealthKitContract.applicationDeviceProfile],
                "profile.gateway-application-target",
                location,
                "The gateway must name an application Device in the exchange graph"
            )
        } else {
            require(
                references.recordingDeviceURLs.contains(literal),
                "profile.recording-device-target",
                location,
                "The recording Device must claim the Grove Recording Device profile"
            )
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
        checkReferenceTarget(reference, expected: expected, gateway: gateway, location: location)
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

    mutating func checkEffectiveTimezoneShape(_ root: [String: LosslessJSONValue]) {
        checkTimezoneMetadata(root["_effectiveDateTime"], location: "Observation._effectiveDateTime")
        if let period = root["effectivePeriod"]?.object {
            checkTimezoneMetadata(period["_start"], location: "Observation.effectivePeriod._start")
            checkTimezoneMetadata(period["_end"], location: "Observation.effectivePeriod._end")
        }
    }

    private mutating func checkTimezoneMetadata(_ written: LosslessJSONValue?, location: String) {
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
            checkTimezoneExtension(extensionMembers, location: path)
        }
    }

    private mutating func checkTimezoneExtension(_ members: [String: LosslessJSONValue], location: String) {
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
        // Timezone 5.4.0 requires agreement with the temporal primitive's offset.
        // Code membership supplies no offset rule evidence for that instant.
        pending("profile.timezone-offset", location)
        // The pinned ValueSet composes IANA codes. The host's timezone database is not the pinned expansion.
        guard let complete = requiredCodeSets["http://hl7.org/fhir/ValueSet/timezones"] else {
            pending("profile.required-terminology", location + ".valueCode")
            return
        }
        require(
            complete.contains(Data(code.utf8)),
            "profile.required-binding",
            location + ".valueCode",
            "The timezone code is outside the supplied complete required value set"
        )
    }
}
