//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

/// Additional snapshot checks on the original representation of an active, graph-validated Provenance.
struct ConversionProvenanceValidation {
    private typealias Facts = GeneratedProvenanceValidation
    private typealias Object = [String: LosslessJSONValue]
    private let references: ExchangeGraph.ReferenceResolutionContext
    private let targetProofs: GraphTargetProfileProofs?
    private var errors: [ProducerDiagnostic] = []
    private var pending: [ProducerDiagnostic] = []

    static func validate(
        _ provenance: Provenance,
        written: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext,
        targetProofs: GraphTargetProfileProofs? = nil
    ) -> ProfileValidationResult {
        var validator = Self(references: references, targetProofs: targetProofs)
        validator.validate(provenance, written: written)
        return ProfileValidationResult(errors: validator.errors, unresolved: validator.pending)
    }

    private mutating func validate(_ provenance: Provenance, written: LosslessJSONValue) {
        guard let root = written.object, let meta = root["meta"]?.object,
              let profiles = meta["profile"]?.array, profiles.count == 1,
              let claim = profiles.first?.string,
              let supported = Facts.observationTargets.first(where: { exact($0.key, claim) })
        else {
            deferCheck("profile.unsupported-claim", "Provenance.meta.profile")
            return
        }
        members(
            root,
            allowed: [
                "resourceType", "meta", "extension", "target", "occurredDateTime", "occurredPeriod",
                "recorded", "activity", "agent", "entity"
            ],
            at: "Provenance"
        )
        members(meta, allowed: ["profile"], at: "Provenance.meta")
        concept(root["activity"], expected: Facts.activity, at: "Provenance.activity")
        checkTimes(root)
        checkVersion(root)
        checkAgents(provenance, root: root)
        checkEntity(root)
        checkTargets(provenance, root: root, expected: supported.value)
    }

    private mutating func checkVersion(_ root: Object) {
        let path = "Provenance.extension"
        let extensions = root["extension"]?.array ?? []
        let versions = extensions.filter { exact($0.object?["url"]?.string, Facts.recordVersionURL) }
        require(versions.count == 1, "profile.record-version-cardinality", path, "Exactly one record-version slice is required")
        if extensions.count != versions.count { deferCheck("profile.extension-coverage", path) }
        guard let version = versions.first?.object else {
            return
        }
        members(version, allowed: ["url", "valueIdentifier"], at: path)
        require(version["extension"] == nil, "profile.record-version-nesting", path, "The record-version extension prohibits child extensions")
        require(
            version.keys.filter { $0.hasPrefix("value") }.sorted() == ["valueIdentifier"],
            "profile.record-version-value",
            path,
            "The record-version slice requires one Identifier"
        )
        identifier(version["valueIdentifier"], role: Facts.recordVersion, at: path + ".valueIdentifier")
    }

    private mutating func checkAgents(_ provenance: Provenance, root: Object) {
        let path = "Provenance.agent"
        let raw = root["agent"]?.array ?? []
        guard raw.count == provenance.agent.count else {
            deferCheck("profile.model-content", path)
            return
        }
        let assemblers = raw.enumerated().filter { _, agent in
            hasCoding(agent.object?["type"], expected: Facts.assembler)
        }
        require(assemblers.count == 1, "profile.assembler-cardinality", path, "Exactly one assembler slice is required")
        if raw.count != assemblers.count { deferCheck("profile.agent-coverage", path) }
        guard let (index, element) = assemblers.first, let agent = element.object else {
            return
        }
        let location = path + "[\(index)]"
        members(agent, allowed: ["type", "who"], at: location)
        concept(agent["type"], expected: Facts.assembler, at: location + ".type")
        if let resource = matchedReference(agent["who"], typed: provenance.agent[index].who, at: location + ".who"),
           case .device(let device) = resource {
            if !hasClaim(device.meta, in: Facts.assemblerClaims) || targetProofs?.establishes(
                literal: provenance.agent[index].who.reference?.value?.string,
                written: agent["who"]?.object?["reference"]?.string,
                type: .device,
                profiles: Facts.assemblerClaims
            ) != true {
                deferCheck("profile.provenance-assembler-target", location + ".who")
            }
        } else {
            deferCheck("profile.provenance-assembler-target", location + ".who")
        }
    }

    private mutating func checkEntity(_ root: Object) {
        let path = "Provenance.entity"
        let entities = root["entity"]?.array ?? []
        require(entities.count == 1, "profile.source-entity-cardinality", path, "Exactly one source entity is required")
        guard let entity = entities.first?.object else {
            return
        }
        let location = path + "[0]"
        members(entity, allowed: ["role", "what"], at: location)
        let role = entity["role"]?.string
        if role != nil {
            require(
                Facts.entityRoleCodes.contains { exact(role, $0) },
                "profile.entity-role-binding",
                location + ".role",
                "The entity role must belong to the required R4 ValueSet"
            )
        }
        require(exact(role, Facts.entityRole), "profile.source-entity-role", location + ".role", "The entity role is source")
        guard let what = entity["what"]?.object else {
            require(false, "profile.source-entity-reference", location + ".what", "A source entity requires what")
            return
        }
        members(what, allowed: ["identifier"], at: location + ".what")
        require(
            what["reference"] == nil && what["_reference"] == nil,
            "profile.source-entity-reference",
            location + ".what",
            "The source entity uses an identifier and prohibits a literal reference"
        )
        identifier(what["identifier"], role: Facts.sourceRecord, at: location + ".what.identifier")
    }

    private mutating func checkTargets(_ provenance: Provenance, root: Object, expected: String) {
        let path = "Provenance.target"
        let rawTargets = root["target"]?.array ?? []
        require(!rawTargets.isEmpty, "profile.provenance-target-cardinality", path, "A conversion requires a target")
        guard rawTargets.count == provenance.target.count else {
            deferCheck("profile.model-content", path)
            return
        }
        for (index, target) in provenance.target.enumerated() {
            let location = path + "[\(index)]"
            guard let resource = matchedReference(rawTargets[index], typed: target, at: location),
                  case .observation(let observation) = resource
            else {
                deferCheck("profile.provenance-target-coverage", location)
                continue
            }
            if (!exact(expected, "http://hl7.org/fhir/StructureDefinition/Observation") &&
                !hasClaim(observation.meta, in: [expected])) || targetProofs?.establishes(
                    literal: target.reference?.value?.string,
                    written: rawTargets[index].object?["reference"]?.string,
                    type: .observation,
                    profiles: [expected]
                ) != true {
                deferCheck("profile.provenance-target-coverage", location)
            }
        }
    }

    private mutating func matchedReference(
        _ written: LosslessJSONValue?,
        typed: Reference,
        at path: String
    ) -> ResourceProxy? {
        guard let object = written?.object else {
            deferCheck("profile.reference-shape", path)
            return nil
        }
        members(object, allowed: ["reference", "type"], at: path)
        guard let literal = object["reference"]?.string, exact(literal, typed.reference?.value?.string),
              let resource = references.resource(for: literal)
        else {
            deferCheck("profile.reference-target", path)
            return nil
        }
        if let declared = object["type"]?.string {
            require(
                exact(declared, resource.resourceType),
                "profile.reference-type",
                path + ".type",
                "The declared type must identify the matched graph resource"
            )
        }
        return resource
    }

    private func hasClaim(_ meta: Meta?, in expected: [String]) -> Bool {
        meta?.profile?.contains { claim in
            expected.contains { exact(claim.value?.url.absoluteString, $0) }
        } == true
    }

    private mutating func identifier(_ written: LosslessJSONValue?, role: Facts.Coding, at path: String) {
        guard let identifier = written?.object else {
            require(false, "profile.provenance-identifier", path, "A governed Identifier is required")
            return
        }
        members(identifier, allowed: ["system", "value", "type"], at: path)
        for name in ["system", "value"] where identifier[name]?.string == nil {
            deferCheck("profile.identifier-primitive", path + "." + name)
        }
        concept(identifier["type"], expected: role, at: path + ".type")
        // The graph already checks both governed opaque identities and their relationship to the record.
    }

    private func exact(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else {
            return false
        }
        return lhs.utf8.elementsEqual(rhs.utf8)
    }

    private func hasCoding(_ written: LosslessJSONValue?, expected: Facts.Coding) -> Bool {
        written?.object?["coding"]?.array?.contains { value in
            exact(value.object?["system"]?.string, expected.system) && exact(value.object?["code"]?.string, expected.code)
        } == true
    }

    private mutating func concept(_ written: LosslessJSONValue?, expected: Facts.Coding, at path: String) {
        guard let object = written?.object else {
            require(false, "profile.provenance-pattern", path, "The profile requires its coded pattern")
            return
        }
        members(object, allowed: ["coding"], at: path)
        let matches = hasCoding(written, expected: expected)
        require(matches, "profile.provenance-pattern", path, "The profile requires its exact coded pattern")
        let codings = object["coding"]?.array ?? []
        if codings.count != 1 { deferCheck("profile.additional-terminology", path) }
        for (index, value) in codings.enumerated() {
            guard let coding = value.object else {
                deferCheck("profile.coding-shape", path)
                continue
            }
            let location = path + ".coding[\(index)]"
            members(coding, allowed: ["system", "code", "display"], at: location)
            if exact(coding["system"]?.string, expected.system), exact(coding["code"]?.string, expected.code),
               let display = coding["display"]?.string, !exact(display, expected.display) {
                deferCheck("profile.terminology-display", location + ".display")
            }
        }
    }

    private mutating func members(_ object: Object, allowed: Set<String>, at path: String) {
        for name in object.keys.sorted() {
            let location = path + "." + name
            if !allowed.contains(name) { deferCheck("profile.element-coverage", location) }
            if object[name] == .null || object[name] == .array([]) || object[name] == .object([:]) || object[name] == .string("") {
                require(false, "profile.empty-element", location, "FHIR JSON elements cannot be empty")
            }
        }
    }

    private mutating func require(_ condition: Bool, _ code: String, _ path: String, _ reason: String) {
        if !condition {
            errors.append(WearableProfileValidator.diagnostic(code, path, reason))
        }
    }

    private mutating func deferCheck(_ code: String, _ path: String) {
        pending.append(WearableProfileValidator.diagnostic(code, path, "This Provenance feature requires official validation"))
    }
}

extension ConversionProvenanceValidation {
    private mutating func checkTimes(_ root: Object) {
        timestamp(WrittenFHIRInstant.parse(root["recorded"]?.string), at: "Provenance.recorded")
        let choices = ["occurredDateTime", "occurredPeriod"].filter { root[$0] != nil }
        if choices.count != 1 {
            deferCheck("profile.provenance-occurred-choice", "Provenance.occurred[x]")
        }
        if let dateTime = root["occurredDateTime"] {
            timestamp(WrittenFHIRInstant.parse(dateTime.string), at: "Provenance.occurredDateTime")
        }
        if let period = root["occurredPeriod"]?.object {
            let path = "Provenance.occurredPeriod"
            members(period, allowed: ["start", "end"], at: path)
            let written = WrittenFHIRPeriod(root["occurredPeriod"])
            if period["start"] != nil { timestamp(written.start, at: path + ".start") }
            if period["end"] != nil { timestamp(written.end, at: path + ".end") }
            errors += written.diagnostics(strict: false, location: path)
        }
    }

    private mutating func timestamp(_ parsed: WrittenFHIRInstant.ParseResult, at path: String) {
        switch parsed {
        case .exact:
            break
        case .invalidDate:
            require(false, "profile.time-lexical", path, "Invalid Gregorian date")
        case .unavailable:
            deferCheck("profile.time-precision", path)
        }
    }
}
