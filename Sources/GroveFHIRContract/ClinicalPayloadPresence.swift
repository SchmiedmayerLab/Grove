//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// Scoped evaluation of data.exists() xor url.exists() on each written DocumentReference attachment.
enum ClinicalPayloadPresence {
    private typealias Reader = StaticObservationPresenceProjection
    private typealias Object = [String: LosslessJSONValue]
    private enum Failure: Error {
        case unsupported
    }

    struct Plan: Sendable {
        let rule: ProfileRuleIdentity
        let contentMember: Int
        let attachmentMember: Int
        let urlMember: Int
        let attachmentShape: Int
    }

    private static let data = InheritedInvariantEvaluator.Arm(
        name: "data", repeating: false, wireKind: .string, representation: .primitive, typeCode: "base64Binary", shape: nil
    )

    private static func plan(for identity: [String]) -> Plan? {
        guard GeneratedProfileValidation.coverageSHA256 == GeneratedProfileValidation.clinicalPayloadCoverageSHA256,
              identity.count == 3, identity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let plan = GeneratedProfileValidation.clinicalPayloadPlans[identity],
              [plan.contentMember, plan.attachmentMember, plan.urlMember].allSatisfy(
                  GeneratedProfileValidation.inheritedInvariantMembers.indices.contains
              ),
              GeneratedProfileValidation.inheritedInvariantShapes.indices.contains(plan.attachmentShape) else {
            return nil
        }
        return plan
    }

    static func rule(for identity: [String]) -> ProfileRuleIdentity? {
        plan(for: identity)?.rule
    }

    /// The caller selects the effective profile. A single unsupported occurrence defers the entire rule.
    static func evaluate(
        _ written: LosslessJSONValue, profileIdentity: [String], remaining: inout Int
    ) throws -> InheritedInvariantEvaluator.Evaluation? {
        try Task.checkCancellation()
        guard let plan = plan(for: profileIdentity) else {
            return nil
        }
        var result = InheritedInvariantEvaluator.Evaluation()
        let complete = try visit(written, plan: plan, remaining: &remaining) { content, attachment, passed in
            result.findings.append(.init(rule: plan.rule, occurrenceIndices: [content, attachment], passed: passed))
        }
        if !complete {
            result.findings = []
            result.unresolved = [plan.rule.id]
        }
        return result
    }

    static func collectFailures(
        _ written: LosslessJSONValue, profileIdentity: [String], remaining: inout Int, into failures: inout [AdmissionFailure]
    ) throws {
        try Task.checkCancellation()
        guard let plan = plan(for: profileIdentity) else {
            return
        }
        var selected: [AdmissionFailure] = []
        let complete = try visit(written, plan: plan, remaining: &remaining) { content, _, passed in
            if !passed {
                selected.append(.init(ruleID: plan.rule.id, location: "DocumentReference.content[\(content)].attachment", kind: .clinicalPayload))
            }
        }
        if complete {
            failures += selected
        }
    }

    /// Both consumers discard all partial outcomes if a sibling occurrence is unsupported.
    private static func visit(
        _ written: LosslessJSONValue, plan: Plan, remaining: inout Int, record: (Int, Int, Bool) -> Void
    ) throws -> Bool {
        do {
            guard let root = written.object, root["resourceType"]?.string == "DocumentReference", supportedContext(root) else {
                throw Failure.unsupported
            }
            let contents = try Reader.read(plan.contentMember, root, remaining: &remaining)
            guard !contents.isEmpty else {
                throw Failure.unsupported
            }
            for content in contents {
                try Task.checkCancellation()
                guard supportedContext(content.members) else {
                    throw Failure.unsupported
                }
                let attachments = try Reader.read(plan.attachmentMember, content.members, remaining: &remaining)
                guard attachments.count == 1, let attachment = attachments.first, supportedContext(attachment.members) else {
                    throw Failure.unsupported
                }
                let passed = try check(attachment.members, plan: plan, remaining: &remaining)
                try Task.checkCancellation()
                record(content.index, attachment.index, passed)
            }
            try Task.checkCancellation()
            return true
        } catch let error as CancellationError {
            throw error
        } catch {
            // The synchronous primitive reader also stops scanning when the task is cancelled.
            try Task.checkCancellation()
            return false
        }
    }

    private static func supportedContext(_ object: Object) -> Bool {
        object["_resourceType"] == nil && object["implicitRules"] == nil && object["_implicitRules"] == nil
            && object["modifierExtension"] == nil && object["_modifierExtension"] == nil
    }

    private static func check(_ object: Object, plan: Plan, remaining: inout Int) throws -> Bool {
        let shape = GeneratedProfileValidation.inheritedInvariantShapes[plan.attachmentShape]
        guard object.count <= shape.knownNames.count, object.keys.allSatisfy(shape.knownNames.contains) else {
            throw Failure.unsupported
        }
        if let text = object["data"]?.string {
            let cost = text.utf8.count / 4096
            guard cost <= remaining else {
                throw Failure.unsupported
            }
            remaining -= cost
        }
        guard case .known(let bytes) = data.read(object, remaining: &remaining, allowEmptyObject: false),
              object["url"]?.string.map(InheritedInvariantEvaluator.literalAbsoluteURL) ?? true else {
            throw Failure.unsupported
        }
        let urls = try Reader.read(plan.urlMember, object, remaining: &remaining)
        let hasData = try present(bytes, remaining: &remaining)
        let hasURL = try present(urls, remaining: &remaining)
        return hasData != hasURL
    }

    private static func present(_ values: [InheritedInvariantEvaluator.Occurrence], remaining: inout Int) throws -> Bool {
        guard let value = values.first else {
            return false
        }
        guard values.count == 1, value.members["id"] == nil else {
            throw Failure.unsupported
        }
        try Reader.proveOccurrence(value, remaining: &remaining)
        for item in value.members["extension"]?.array ?? [] {
            guard let fields = item.object, fields.count == 2, fields["valueString"]?.string != nil,
                  let url = fields["url"]?.string, InheritedInvariantEvaluator.literalAbsoluteURL(url) else {
                throw Failure.unsupported
            }
        }
        return true
    }
}

extension InheritedInvariantEvaluator.Arm {
    /// Prove the compact, padded RFC 4648 subset. Whitespace and nonzero pad bits defer.
    static func canonicalBase64(_ text: String) -> Bool {
        let bytes = text.utf8
        guard !bytes.isEmpty, bytes.count.isMultiple(of: 4) else {
            return false
        }
        var previous: UInt8 = 0
        var padding = 0
        for (index, byte) in bytes.enumerated() {
            if index.isMultiple(of: 4096), Task.isCancelled {
                return false
            }
            if byte == 61 {
                padding += 1
                if padding > 2 {
                    return false
                }
            } else {
                guard padding == 0, byte.isASCIIAlphaNumeric || byte == 43 || byte == 47 else {
                    return false
                }
                previous = byte
            }
        }
        switch padding {
        case 1: return "AEIMQUYcgkosw048".utf8.contains(previous)
        case 2: return "AQgw".utf8.contains(previous)
        default: return true
        }
    }
}
