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
    private let recordTarget: ((BundleRuleEvidence.Target) -> Void)?
    private var errors: [ProducerDiagnostic] = []
    private var pending: [ProducerDiagnostic] = []

    static func validate(
        _ provenance: Provenance,
        written: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext,
        targetProofs: GraphTargetProfileProofs? = nil,
        recordTarget: ((BundleRuleEvidence.Target) -> Void)? = nil
    ) -> ProfileValidationResult {
        var validator = Self(references: references, targetProofs: targetProofs, recordTarget: recordTarget)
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
                "resourceType", "id", "meta", "extension", "target", "occurredDateTime", "occurredPeriod",
                "recorded", "activity", "agent", "entity"
            ],
            at: "Provenance"
        )
        if let id = root["id"] {
            require(
                id.string.map(RepositoryID.isValidFHIRID) == true,
                "profile.id",
                "Provenance.id",
                "Invalid R4 id"
            )
        }
        members(meta, allowed: ["profile"], at: "Provenance.meta")
        concept(root["activity"], expected: Facts.activity, at: "Provenance.activity")
        checkTimes(root)
        checkVersion(root)
        checkAgents(provenance, root: root)
        checkEntity(provenance, root: root)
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
            recordTarget?(.init(location: path, expectedProfiles: Facts.assemblerClaims, entryIndex: nil, status: .mismatched))
            return
        }
        let assemblers = raw.enumerated().filter { _, agent in
            hasCoding(agent.object?["type"], expected: Facts.assembler)
        }
        require(assemblers.count == 1, "profile.assembler-cardinality", path, "Exactly one assembler slice is required")
        if raw.count != assemblers.count { deferCheck("profile.agent-coverage", path) }
        guard let (index, element) = assemblers.first, let agent = element.object else {
            recordTarget?(.init(location: path, expectedProfiles: Facts.assemblerClaims, entryIndex: nil, status: .missing))
            return
        }
        if assemblers.count != 1 {
            recordTarget?(.init(location: path, expectedProfiles: Facts.assemblerClaims, entryIndex: nil, status: .ambiguous))
        }
        let location = path + "[\(index)]"
        members(agent, allowed: ["type", "who"], at: location)
        concept(agent["type"], expected: Facts.assembler, at: location + ".type")
        let resource = matchedReference(agent["who"], typed: provenance.agent[index].who, at: location + ".who")
        let proof = inspectTarget(
            agent["who"],
            typed: provenance.agent[index].who,
            type: .device,
            profiles: Facts.assemblerClaims,
            at: location + ".who"
        )
        guard case .device(let device)? = resource, hasClaim(device.meta, in: Facts.assemblerClaims), proof == .verified else {
            deferCheck("profile.provenance-assembler-target", location + ".who")
            return
        }
    }

    private mutating func checkEntity(_ provenance: Provenance, root: Object) {
        let path = "Provenance.entity"
        let entities = root["entity"]?.array ?? []
        require(entities.count == 1, "profile.source-entity-cardinality", path, "Exactly one source entity is required")
        guard let entity = entities.first?.object else {
            return
        }
        let location = path + "[0]"
        members(entity, allowed: ["role", "what", "agent"], at: location)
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
        checkSourceAgents(entity["agent"], typed: provenance.entity?.first?.agent ?? [], at: location + ".agent")
    }

    /// Establish the common producer author edge using the original base Provenance.agent reference.
    /// Other legal participation types and targets remain eligible for official validation.
    private mutating func checkSourceAgents(_ written: LosslessJSONValue?, typed: [ProvenanceAgent], at path: String) {
        guard written != nil || !typed.isEmpty else {
            return
        }
        guard let agents = written?.array, agents.count == typed.count else {
            deferCheck("profile.source-agent-coverage", path)
            return
        }
        for (index, agent) in agents.enumerated() {
            let location = path + "[\(index)]"
            guard let object = agent.object else {
                deferCheck("profile.source-agent-coverage", location)
                continue
            }
            members(object, allowed: ["type", "who"], at: location)
            guard hasCoding(object["type"], expected: Facts.author) else {
                deferCheck("profile.source-agent-coverage", location + ".type")
                continue
            }
            concept(object["type"], expected: Facts.author, at: location + ".type")
            let resource = matchedReference(object["who"], typed: typed[index].who, at: location + ".who")
            guard case .device(let device)? = resource, hasClaim(device.meta, in: Facts.assemblerClaims),
                  inspectTarget(
                      object["who"],
                      typed: typed[index].who,
                      type: .device,
                      profiles: Facts.assemblerClaims,
                      at: location + ".who"
                  ) == .verified else {
                deferCheck("profile.source-agent-target", location + ".who")
                continue
            }
        }
    }
}

extension ConversionProvenanceValidation {
    private mutating func checkTargets(_ provenance: Provenance, root: Object, expected: String) {
        let path = "Provenance.target"
        let rawTargets = root["target"]?.array ?? []
        require(!rawTargets.isEmpty, "profile.provenance-target-cardinality", path, "A conversion requires a target")
        if rawTargets.isEmpty {
            recordTarget?(.init(location: path, expectedProfiles: [expected], entryIndex: nil, status: .missing))
        }
        guard rawTargets.count == provenance.target.count else {
            deferCheck("profile.model-content", path)
            recordTarget?(.init(location: path, expectedProfiles: [expected], entryIndex: nil, status: .mismatched))
            return
        }
        for (index, target) in provenance.target.enumerated() {
            let location = path + "[\(index)]"
            let resource = matchedReference(rawTargets[index], typed: target, at: location)
            let proof = inspectTarget(rawTargets[index], typed: target, type: .observation, profiles: [expected], at: location)
            guard case .observation(let observation)? = resource,
                  exact(expected, "http://hl7.org/fhir/StructureDefinition/Observation") || hasClaim(observation.meta, in: [expected]),
                  proof == .verified else {
                deferCheck("profile.provenance-target-coverage", location)
                continue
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

extension ConversionProvenanceValidation {
    private func inspectTarget(
        _ written: LosslessJSONValue?, typed: Reference, type: ResourceType, profiles: [String], at location: String
    ) -> BundleRuleEvidence.Target.Status {
        let literal = typed.reference?.value?.string
        let original = written?.object?["reference"]?.string
        let proof = targetProofs?.target(literal: literal, written: original, type: type, profiles: profiles, location: location)
            ?? .init(
                location: location,
                expectedProfiles: profiles,
                entryIndex: nil,
                status: literal == nil || original == nil ? .missing : .unresolved
            )
        recordTarget?(proof)
        return proof.status
    }
}


extension BundleRuleEvidence.Recorder {
    static func retractionProvenance(
        index: Int,
        root: [String: LosslessJSONValue],
        checked: RetractionProfileInspection.Checked?,
        outcome: ProfileValidationResult.Outcome
    ) -> BundleRuleEvidence.ProvenanceEvidence {
        // These exact rules were checked by validateRetraction and validateProvenanceKey.
        // The logical targets never constitute verified live reference targets.
        var verified = [
            ("grove-retraction-lifecycle-coding-1", [index]),
            ("grove-lifecycle-source-entity-1", [index]),
            ("grove-retraction-no-record-version-1", [index])
        ]
        let exactTargetExtensions = hasExactRetractionTargetExtensions(root)
        if exactTargetExtensions {
            verified.append(("grove-retraction-target-1", [index]))
        }
        // The graph already validates the source-record role, count and absent type.
        // Attribute its literal equality only when the original target and identity pairs agree.
        if exactTargetExtensions, let target = root["target"]?.array?.first?.object,
           let roleURL = Canonicals.retractionTargetRole.value?.url.absoluteString,
           target["extension"]?.array?.contains(where: { item in
               item.object?["url"]?.string?.utf8.elementsEqual(roleURL.utf8) == true
                   && item.object?["valueCode"]?.string?.utf8.elementsEqual("source-record".utf8) == true
           }) == true,
           let targetID = target["identifier"]?.object,
           let sourceID = root["entity"]?.array?.first?.object?["what"]?.object?["identifier"]?.object,
           ["system", "value"].allSatisfy({ field in
               guard let target = targetID[field]?.string, let source = sourceID[field]?.string else {
                   return false
               }
               return target.utf8.elementsEqual(source.utf8)
           }) {
            verified.append(("grove-retraction-source-record-target-1", [index]))
        }
        return .init(
            entryIndex: index,
            profile: checked?.evidence(verified: verified, entryIndices: [index]),
            scopedValidation: outcome,
            supportsTargetInspection: false,
            targets: [],
            referenceObligations: checked?.catalog?.referenceObligations ?? []
        )
    }

    private static func hasExactRetractionTargetExtensions(_ root: [String: LosslessJSONValue]) -> Bool {
        guard let targets = root["target"]?.array, !targets.isEmpty,
              let roleURL = Canonicals.retractionTargetRole.value?.url.absoluteString,
              let nativeURL = Canonicals.retractionTargetNativeIdentifier.value?.url.absoluteString else {
            return false
        }
        return targets.allSatisfy { target in
            guard let extensions = target.object?["extension"]?.array else {
                return false
            }
            let urls = extensions.compactMap { $0.object?["url"]?.string }
            return urls.count == extensions.count
                && urls.filter { $0.utf8.elementsEqual(roleURL.utf8) }.count == 1
                && urls.filter { $0.utf8.elementsEqual(nativeURL.utf8) }.count <= 1
        }
    }

    static func provenance(
        index: Int, root: [String: LosslessJSONValue], result: ProfileValidationResult, targets: [BundleRuleEvidence.Target]
    ) -> BundleRuleEvidence.ProvenanceEvidence {
        let canonical = singleClaim(root)
        let selected = canonical.flatMap(BundleRuleAttributionCatalog.profile(canonical:))
        // The exact transform, source entity and opaque value are checked by ExchangeGraph.
        // The written role also has to be the known required R4 code. This is membership only.
        let role = root["entity"]?.array?.first?.object?["role"]?.string
        let canAttribute = root["implicitRules"] == nil && root["_implicitRules"] == nil && root["modifierExtension"] == nil
        let profile = selected.map { selected in
            BundleRuleEvidence.Profile(
                identity: selected.identity,
                effectiveRuleCount: selected.effectiveRuleCount,
                effectiveReferenceCount: selected.effectiveReferenceCount,
                findings: [1478, 1479, 1694, 1770].compactMap { id in
                    let roleMember = role == "source" && GeneratedProvenanceValidation.entityRoleCodes.contains("source")
                    let verified = canAttribute && (id != 1694 || roleMember)
                    return finding(selected, id, verified ? .verified : .unresolved, [index])
                }
            )
        }
        return BundleRuleEvidence.ProvenanceEvidence(
            entryIndex: index,
            profile: profile,
            scopedValidation: result.outcome,
            supportsTargetInspection: canonical.map { GeneratedProvenanceValidation.observationTargets.keys.contains($0) } == true,
            targets: targets,
            referenceObligations: selected?.referenceObligations ?? []
        )
    }

    static func singleClaim(_ root: [String: LosslessJSONValue]) -> String? {
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard claims.count == 1 else {
            return nil
        }
        return claims[0]
    }
}
