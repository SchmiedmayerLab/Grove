//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

/// Selected, lossless Device checks. ExchangeGraph remains the authority for graph identities.
struct DeviceProfileValidation {
    private typealias Facts = GeneratedProfileValidation.DeviceFacts
    private typealias Slice = GeneratedProfileValidation.DeviceSlice

    private var identity: [String] = []
    private var nameBindings: [Evidence.NameBinding] = []
    private var errors: [ProducerDiagnostic] = []
    private var pending: [ProducerDiagnostic] = []

    static func validate(
        _ written: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext?
    ) -> ProfileValidationResult {
        evaluate(written, references: references).result
    }

    static func evaluate(
        _ written: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext?,
        parentConforms: ((String, String) -> Bool)? = nil
    ) -> Evidence {
        var validation = Self()
        if let root = written.object {
            validation.validate(root, references: references, parentConforms: parentConforms)
        } else {
            validation.fail("profile.device-shape", "Device", "Expected a Device resource object")
        }
        return Evidence(
            result: ProfileValidationResult(errors: validation.errors, unresolved: validation.pending),
            identity: validation.identity,
            nameBindings: validation.nameBindings
        )
    }

    private mutating func validate(
        _ root: [String: LosslessJSONValue],
        references: ExchangeGraph.ReferenceResolutionContext?,
        parentConforms: ((String, String) -> Bool)?
    ) {
        guard exact(root["resourceType"]?.string, "Device") else {
            fail("profile.device-shape", "Device.resourceType", "Expected the Device resourceType")
            return
        }
        let profiles = root["meta"]?.object?["profile"]?.array ?? []
        let matches = profiles.compactMap { $0.string }.compactMap { profile in
            GeneratedProfileValidation.devices.first { exact($0.key, profile) }?.value
        }
        guard matches.count == 1, let facts = matches.first else {
            deferCheck("profile.device-claim", "Device")
            return
        }
        if profiles.count == 1 { identity = facts.identity }
        var allowed: Set<String> = [
            "resourceType", "id", "meta", "identifier", "status", "deviceName", "version", "parent",
            "manufacturer", "modelNumber", "serialNumber"
        ]
        if let udi = root["udiCarrier"], let rules = Self.recordingUDIRules, identity == rules.identity {
            allowed.insert("udiCarrier")
            checkRecordingUDI(udi, in: root, rules: rules)
        }
        checkMembers(root, allowed: allowed, at: "Device")
        if let meta = root["meta"]?.object {
            checkMembers(meta, allowed: ["profile"], at: "Device.meta")
        }
        if profiles.count != 1 { deferCheck("profile.device-claim", "Device.meta.profile") }
        for field in ["id", "manufacturer", "modelNumber", "serialNumber"] {
            checkPrimitive(root, field, required: false, at: "Device")
        }
        if let id = root["id"]?.string, !RepositoryID.isValidFHIRID(id) {
            fail("profile.device-shape", "Device.id", "Invalid R4 id")
        }
        checkPrimitive(root, "status", required: facts.cardinality["status"]?.minimum == 1, at: "Device")
        checkBinding(root["status"], codes: facts.bindings["status"] ?? [], at: "Device.status")
        let identifiers = checkArray(root, "identifier", facts: facts)
        checkIdentifiers(identifiers, facts: facts)
        checkSlices(identifiers, field: "identifier", facts: facts)
        let names = checkArray(root, "deviceName", facts: facts)
        let nameSlices = checkSlices(names, field: "deviceName", facts: facts)
        checkNames(names, facts: facts, memberships: nameSlices)
        let versions = checkArray(root, "version", facts: facts)
        let memberships = checkSlices(versions, field: "version", facts: facts)
        checkVersions(versions, facts: facts, memberships: memberships)
        if let parent = root["parent"] {
            checkParent(parent, target: facts.parent, references: references, parentConforms: parentConforms)
        }
    }

    private mutating func checkNames(_ names: [LosslessJSONValue], facts: Facts, memberships: [[Slice]]) {
        for (index, value) in names.enumerated() {
            let at = "Device.deviceName[\(index)]"
            guard let members = value.object else { continue }
            checkMembers(members, allowed: ["name", "type"], at: at)
            checkPrimitive(members, "name", required: facts.cardinality["deviceName.name"]?.minimum == 1, at: at)
            checkPrimitive(members, "type", required: facts.cardinality["deviceName.type"]?.minimum == 1, at: at)
            guard checkBinding(members["type"], codes: facts.bindings["deviceName.type"] ?? [], at: at + ".type"),
                  !identity.isEmpty, let rule = facts.nameRules["deviceName"] else { continue }
            nameBindings.append(.init(index: index, ruleID: rule))
            let selected = memberships[index]
            if selected.count == 1, let slice = selected.first, let rule = facts.nameRules["deviceName:" + slice.name] {
                nameBindings.append(.init(index: index, ruleID: rule))
            }
        }
    }

    private mutating func checkVersions(_ versions: [LosslessJSONValue], facts: Facts, memberships: [[Slice]]) {
        for (index, value) in versions.enumerated() {
            let at = "Device.version[\(index)]"
            guard let members = value.object else { continue }
            checkMembers(members, allowed: ["type", "value"], at: at)
            checkPrimitive(members, "value", required: facts.cardinality["version.value"]?.minimum == 1, at: at)
            if members["type"] == nil && facts.cardinality["version.type"]?.minimum == 1 {
                fail("profile.device-required", at + ".type", "The Device version requires a type")
            }
            if let concept = members["type"] {
                let selected = memberships[index]
                let slice = selected.count == 1 ? selected.first : nil
                checkConcept(concept, at: at + ".type", preferredDisplay: slice?.preferredDisplay, preferredVersion: slice?.preferredVersion)
            }
        }
    }

    private mutating func checkArray(_ root: [String: LosslessJSONValue], _ field: String, facts: Facts) -> [LosslessJSONValue] {
        let at = "Device." + field
        let values = root[field]?.array ?? []
        if let value = root[field], value.array == nil || values.contains(where: { $0.object == nil }) {
            fail("profile.device-shape", at, "Expected an array of FHIR objects")
        }
        if facts.cardinality[field]?.admits(values.count) == false {
            fail("profile.device-cardinality", at, "Device field does not satisfy snapshot cardinality")
        }
        return values
    }

    private mutating func checkIdentifiers(_ values: [LosslessJSONValue], facts: Facts) {
        var pairs = Set<[Data]>()
        for (index, value) in values.enumerated() {
            let at = "Device.identifier[\(index)]"
            guard let members = value.object else { continue }
            checkMembers(members, allowed: ["system", "value", "type"], at: at)
            checkPrimitive(members, "system", required: facts.cardinality["identifier.system"]?.minimum == 1, at: at)
            checkPrimitive(members, "value", required: facts.cardinality["identifier.value"]?.minimum == 1, at: at)
            if let system = members["system"]?.string, let token = members["value"]?.string {
                if !pairs.insert([Data(system.utf8), Data(token.utf8)]).inserted {
                    fail("grove-identifier-token-1", at, "Device identifier system and value pair must be distinct")
                }
                // The exchange namespace type verifies absolute ASCII URIs without normalizing the input.
                // Unverified FHIR URI forms need further evidence, including malformed percent escapes.
                if !system.utf8.allSatisfy({ $0 < 0x80 }) || (try? IdentifierSystem(system)) == nil {
                    deferCheck("profile.identifier-uri", at + ".system")
                }
            } else {
                deferCheck("profile.device-identifier-token", at)
            }
            if let type = members["type"] { checkConcept(type, at: at + ".type") }
            let roleCodings = codings(members["type"]).filter {
                exact($0.object?["system"]?.string, Canonicals.identifierRoleCodeSystemValue)
            }
            if roleCodings.count > 1 {
                fail("grove-identifier-role-coding-1", at + ".type", "At most one Grove identifier role is allowed")
            }
            if let role = roleCodings.first?.object?["code"]?.string,
               ["device-snapshot", "recording-device"].contains(where: { exact(role, $0) }),
               let token = members["value"]?.string, !ExchangeIdentity.isCanonicalOpaqueIdentifierValue(token) {
                fail("grove-opaque-identifier-value-1", at + ".value", "Expected a canonical opaque Device identifier")
            }
        }
    }

    @discardableResult
    private mutating func checkSlices(_ values: [LosslessJSONValue], field: String, facts: Facts) -> [[Slice]] {
        let slices = facts.slices[field] ?? []
        guard !slices.isEmpty else {
            return Array(repeating: [], count: values.count)
        }
        let memberships = values.map { value in slices.filter { matches(value, slice: $0) } }
        for slice in slices {
            let possible = memberships.filter { matches in matches.contains { $0.name == slice.name } }.count
            let certain = memberships.filter { $0.count == 1 && $0.first?.name == slice.name }.count
            if possible < slice.cardinality.minimum || slice.cardinality.maximum.map({ certain > $0 }) == true {
                fail("profile.device-slice", "Device." + field, "Device slice \(slice.name) does not satisfy snapshot cardinality")
            }
        }
        for (index, value) in values.enumerated() {
            let selected = memberships[index]
            for slice in selected {
                if let fixed = slice.fixedSystem, let actual = value.object?["system"]?.string, !exact(actual, fixed) {
                    fail("profile.device-identifier-system", "Device.\(field)[\(index)].system", "Identifier system differs from its fixed slice")
                }
            }
            if selected.count != 1 || codings(value.object?["type"]).count > 1 {
                // All modeled Device slices are open. Additional or overlapping patterns need further evidence.
                deferCheck("profile.device-open-slice", "Device.\(field)[\(index)]")
            }
        }
        return memberships
    }

    private func matches(_ value: LosslessJSONValue, slice: Slice) -> Bool {
        let type = value.object?["type"]
        if let system = slice.system {
            return codings(type).contains {
                exact($0.object?["system"]?.string, system) && exact($0.object?["code"]?.string, slice.code)
            }
        }
        return type?.hasExactString(slice.code) == true
    }

    private func codings(_ type: LosslessJSONValue?) -> [LosslessJSONValue] {
        type?.object?["coding"]?.array ?? []
    }

    private mutating func checkConcept(
        _ value: LosslessJSONValue,
        at: String,
        preferredDisplay: String? = nil,
        preferredVersion: String? = nil
    ) {
        guard let concept = value.object else {
            fail("profile.device-shape", at, "Expected CodeableConcept")
            return
        }
        checkMembers(concept, allowed: ["coding", "text"], at: at)
        checkPrimitive(concept, "text", required: false, at: at)
        if let array = concept["coding"], array.array == nil {
            fail("profile.device-shape", at + ".coding", "Expected a Coding array")
        }
        let entries = codings(value)
        for (index, value) in entries.enumerated() {
            let location = at + ".coding[\(index)]"
            guard let coding = value.object else {
                fail("profile.device-shape", location, "Expected Coding")
                continue
            }
            let single = entries.count == 1 && preferredDisplay != nil && preferredVersion != nil
            let fields: Set<String> = single ? ["system", "code", "display", "version"] : ["system", "code", "display"]
            checkMembers(coding, allowed: fields, at: location)
            for key in fields.sorted() { checkPrimitive(coding, key, required: false, at: location) }
            // An absent version allows the scoped display check. It states no sender edition.
            let edition = coding["version"] == nil || preferredVersion.map { exact(coding["version"]?.string, $0) } == true
            if single && !edition { deferCheck("profile.device-terminology", location + ".version") }
            if let display = coding["display"]?.string,
               !single || !edition || !exact(preferredDisplay, display) || coding.keys.contains(where: { !fields.contains($0) }) {
                deferCheck("profile.device-coding-display", location + ".display")
            }
            if coding["system"] == nil || coding["code"] == nil {
                deferCheck("profile.device-terminology", location)
            }
        }
    }
}


extension DeviceProfileValidation {
    private mutating func checkParent(
        _ value: LosslessJSONValue,
        target: String,
        references: ExchangeGraph.ReferenceResolutionContext?,
        parentConforms: ((String, String) -> Bool)?
    ) {
        let at = "Device.parent"
        guard let parent = value.object else {
            fail("profile.device-shape", at, "Expected Reference")
            return
        }
        checkMembers(parent, allowed: ["reference", "type", "identifier"], at: at)
        checkPrimitive(parent, "reference", required: false, at: at)
        checkPrimitive(parent, "type", required: false, at: at)
        if parent["identifier"] != nil { deferCheck("profile.device-parent-coverage", at + ".identifier") }
        guard let literal = parent["reference"]?.string, let references,
              case .device(let device)? = references.resource(for: literal) else {
            deferCheck("profile.device-parent-coverage", at)
            return
        }
        guard target == Profile.groveHostDevice.value?.url.absoluteString else {
            deferCheck("profile.device-parent-coverage", at)
            return
        }
        if device.meta?.profile?.contains(Profile.groveHostDevice) != true {
            fail("profile.device-parent-target", at, "Application parent must target the Grove Host Device")
        } else if identity.isEmpty || parent.count != 1 || parentConforms?(literal, target) != true {
            // The graph can supply an independently checked Host for a literal-only reference.
            deferCheck("profile.device-parent-coverage", at)
        }
    }

    private mutating func checkMembers(_ members: [String: LosslessJSONValue], allowed: Set<String>, at: String) {
        for key in members.keys.sorted() {
            guard let value = members[key] else { continue }
            let location = at + "." + key
            if !allowed.contains(key) { deferCheck("profile.device-element-coverage", location) }
            if value == .null || value == .object([:]) || value == .array([]) || value == .string("") {
                fail("profile.device-empty-element", location, "FHIR elements cannot be empty")
            }
            if key == "extension" || key == "modifierExtension" {
                for (index, entry) in (value.array ?? []).enumerated() {
                    let location = location + "[\(index)]"
                    guard let extensionMembers = entry.object else { continue }
                    let values = extensionMembers.keys.filter { $0.hasPrefix("value") || $0.hasPrefix("_value") }
                    let hasValue = !values.isEmpty
                    let hasExtension = extensionMembers["extension"] != nil
                    if hasValue == hasExtension { fail("ext-1", location, "Extension requires either nested extensions or a value") }
                }
            }
        }
    }

    private mutating func checkPrimitive(_ members: [String: LosslessJSONValue], _ field: String, required: Bool, at: String) {
        let location = at + "." + field
        if members["_" + field] != nil { deferCheck("profile.device-primitive", location) }
        if let value = members[field], value.string == nil {
            fail("profile.device-shape", location, "Expected a FHIR string primitive")
        } else if required && members[field] == nil && members["_" + field] == nil {
            fail("profile.device-required", location, "Device element is required")
        }
    }

    @discardableResult
    private mutating func checkBinding(_ value: LosslessJSONValue?, codes: [String], at: String) -> Bool {
        guard let token = value?.string else {
            return false
        }
        guard codes.contains(where: { exact(token, $0) }) else {
            fail("profile.device-binding", at, "Code is outside the required case-sensitive R4 value set")
            return false
        }
        return true
    }

    private func exact(_ first: String?, _ second: String) -> Bool {
        first?.utf8.elementsEqual(second.utf8) == true
    }

    private mutating func fail(_ code: String, _ at: String, _ reason: String) {
        errors.append(ProducerDiagnostic(code: code, reason: reason, location: at))
    }

    private mutating func deferCheck(_ code: String, _ at: String) {
        pending.append(ProducerDiagnostic(code: code, reason: "Device element requires additional profile or terminology evidence", location: at))
    }
}


extension DeviceProfileValidation {
    private struct RecordingUDIRules: Sendable {
        let identity: [String]
        let type: StructuralRuleEvaluator.Field
        let maximum: StructuralRuleEvaluator.Rule
    }

    private static let recordingUDIRules: RecordingUDIRules? = {
        guard let canonical = Profile.groveRecordingDevice.value?.url.absoluteString,
              let identity = GeneratedProfileValidation.devices[canonical]?.identity,
              let profile = GeneratedProfileValidation.nestedStructuralProfiles[identity] else {
            return nil
        }
        let fields = profile.fields.map { GeneratedProfileValidation.nestedStructuralFields[$0] }.filter {
            $0.name == "deviceIdentifier" && $0.parents.map(\.name) == ["udiCarrier"]
        }
        let types = fields.filter { $0.checks.map(\.predicate) == [.primitiveType("string")] }
        let maxima = fields.filter { $0.checks.map(\.predicate) == [.maximum(1)] }
        guard types.count == 1, let type = types.first,
              maxima.count == 1, let maximum = maxima.first?.checks.first else {
            return nil
        }
        return RecordingUDIRules(identity: identity, type: type, maximum: maximum)
    }()

    private mutating func checkRecordingUDI(
        _ value: LosslessJSONValue, in root: [String: LosslessJSONValue], rules: RecordingUDIRules
    ) {
        let at = "Device.udiCarrier"
        guard root["_udiCarrier"] == nil, !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              let carriers = value.array, carriers.count == 1, let carrier = carriers.first?.object else {
            deferCheck("profile.device-element-coverage", at)
            return
        }
        if carrier.isEmpty {
            fail("ele-1", at + "[0]", "FHIR elements cannot be empty")
            return
        }
        guard carrier.count == 1, carrier["deviceIdentifier"] != nil else {
            deferCheck("profile.device-element-coverage", at + "[0]")
            return
        }
        let identifier = at + "[0].deviceIdentifier"
        var remaining = StructuralRuleEvaluator.occurrenceBudget
        guard case .findings(let types) = StructuralRuleEvaluator.evaluateNested(
            rules.type, root: root, remaining: &remaining, detailed: true
        ), types.count == 1, let type = types.first, type.occurrenceCount == 1 else {
            deferCheck("profile.device-element-coverage", identifier)
            return
        }
        guard type.passed else {
            fail("profile.device-shape", identifier, "Expected a FHIR string primitive")
            return
        }
        // The literal child witnesses ele-1 for the carrier and supplies the count for its own bound.
        if StructuralRuleEvaluator.evaluateBound(
            rules.maximum, count: type.occurrenceCount, literalShape: true
        )?.passed != true {
            deferCheck("profile.device-element-coverage", identifier)
        }
    }
}


extension DeviceProfileValidation {
    struct Evidence {
        struct NameBinding {
            let index: Int
            let ruleID: Int
        }

        let result: ProfileValidationResult
        let identity: [String]
        let nameBindings: [NameBinding]

        /// The graph owns the entry index and the lifetime of this result.
        func establishes(profile: String) -> Bool {
            result.outcome == .valid && identity.count == 3 && identity[1].utf8.elementsEqual(profile.utf8)
        }
    }
}
