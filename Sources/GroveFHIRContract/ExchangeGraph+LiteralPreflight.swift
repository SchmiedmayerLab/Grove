//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4


extension ExchangeGraph {
    static func validateReceivedPreflight(
        kind: Kind,
        jsonData: Data,
        given: LosslessJSONValue?
    ) throws(ReceivedJSONFailure) -> Result<Any, any Error>? {
        if let root = given.flatMap(SerializedGraphObject.literalBundle) {
            do {
                try Self.validateLiteralEntryPolicy(kind: kind, root: root)
            } catch {
                throw .invalid(error)
            }
            do {
                try Self.validateLiteralIdentifierSystems(root)
            } catch {
                throw .invalid(.ruleViolation(.mobileExchangeOpaqueResourceIdentity))
            }
            return nil
        }
        let serialized = Result<Any, any Error> { try JSONSerialization.jsonObject(with: jsonData) }
        if case .failure(let error) = serialized {
            throw .model(.invalidEntries(String(reflecting: type(of: error))))
        }
        do {
            try Self.validateSerializedEntryPolicy(kind: kind, json: serialized)
        } catch {
            throw .invalid(error)
        }
        do {
            try ExchangeIdentity.validateSerializedIdentifierSystems(inJSON: serialized.get())
        } catch {
            throw .invalid(.ruleViolation(.mobileExchangeOpaqueResourceIdentity))
        }
        return serialized
    }

    private static func validateLiteralIdentifierSystems(_ root: SerializedGraphObject) throws {
        try root.walkObjects { object in
            guard let codings = object.object("type")?.objects("coding"),
                  codings.contains(where: { $0.string("system") == Canonicals.identifierRoleCodeSystemValue }) else {
                return
            }
            guard let system = object.string("system") else {
                throw ExchangeIdentityError.missingIdentifierSystem
            }
            _ = try IdentifierSystem(system)
        }
    }

    static func validateLiteralEntryPolicy(kind: Kind, root: SerializedGraphObject) throws(ExchangeGraphError) {
        let activeTypes = ExchangeContract.activeOutputResourceTypes
            .union(ExchangeContract.activeSupportingResourceTypes)
            .union([ExchangeContract.activeLifecycleResourceType])
        let entries = root.objects("entry") ?? []
        for (index, entry) in entries.enumerated() {
            try validateLiteralEntry(entry, at: index, kind: kind, activeTypes: activeTypes)
        }
        // Checked before decoding: a re-typed output need not decode as its claimed resource.
        if kind == .active, !entries.isEmpty, !entries.contains(where: { entry in
            let resource = entry.object("resource")
            return ExchangeContract.activeOutputResourceTypes.contains(resource?.string("resourceType") ?? "")
        }) {
            throw diagnostic(.mobileExchangeOutputRequired, location: "Bundle.entry")
        }
    }

    private static func validateLiteralEntry(
        _ entry: SerializedGraphObject,
        at index: Int,
        kind: Kind,
        activeTypes: Set<String>
    ) throws(ExchangeGraphError) {
        guard let resource = entry.object("resource"),
              let resourceType = resource.string("resourceType") else {
            throw .invalidEntries("Bundle entry has no resourceType")
        }
        switch kind {
        case .active:
            try validateLiteralActiveResource(resource, resourceType: resourceType, activeTypes: activeTypes)
        case .retraction:
            try validateLiteralRetractionResource(resource, resourceType: resourceType)
        }
        if resource.contains("contained") {
            throw diagnostic(.mobileExchangeContainedResourceProhibited, location: "Bundle.entry[\(index)].resource.contained")
        }
        guard !containsLiteralContainedReference(resource) else {
            throw .ruleViolation(.mobileExchangeContainedResourceProhibited)
        }
    }

    private static func validateLiteralActiveResource(
        _ resource: SerializedGraphObject,
        resourceType: String,
        activeTypes: Set<String>
    ) throws(ExchangeGraphError) {
        guard activeTypes.contains(resourceType) else {
            throw .ruleViolation(.mobileExchangeEntryResourceType)
        }
        if let expectedProfile = ProfileClaims.adapterOnlyOutputProfiles[resourceType]
            .flatMap({ $0.value?.url.absoluteString }) {
            let profiles = resource.object("meta")?.strings("profile")
            guard profiles == [expectedProfile] else {
                throw .ruleViolation(.mobileOutputAdapterOnlyProfile)
            }
        }
    }

    private static func validateLiteralRetractionResource(
        _ resource: SerializedGraphObject,
        resourceType: String
    ) throws(ExchangeGraphError) {
        guard resourceType == ResourceType.provenance.rawValue
                || resourceType == ResourceType.device.rawValue else {
            throw .ruleViolation(.mobileRetractionNoClinicalCopy)
        }
        if resourceType == ResourceType.provenance.rawValue,
           let targets = resource.objects("target"),
           targets.contains(where: { $0.contains("reference") }) {
            throw .ruleViolation(.mobileRetractionLogicalTarget)
        }
    }

    private static func containsLiteralContainedReference(_ value: SerializedGraphObject) -> Bool {
        struct ContainedReference: Error {}
        do {
            try value.walkObjects { object in
                if object.string("reference")?.hasPrefix("#") == true {
                    throw ContainedReference()
                }
            }
            return false
        } catch {
            return true
        }
    }
}
