//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// Supplemental predicates over literal operands of exact generated invariant applications.
struct AdapterInvariant: Sendable {
    typealias Object = [String: LosslessJSONValue]

    enum Operation: Sendable { case specimen, writer, concept, dosage }
    enum Decision { case satisfied, failed, unresolved }

    private static let specimenCodes: Set<String> = ["258580003", "122554006", "119361006", "119364003", "258479004"]

    let id: Int
    let operation: Operation
    let key: String
    let location: String

    func evaluate(_ root: Object, remaining: inout Int) -> Decision {
        guard remaining > 0, !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
            return .unresolved
        }
        remaining -= 1
        switch operation {
        case .specimen:
            guard root["_type"] == nil, let codes = Self.codings(root["type"], remaining: &remaining) else {
                return .unresolved
            }
            let snomed = codes.filter { $0.system == "http://snomed.info/sct" }
            return snomed.count == 1 && Self.specimenCodes.contains(snomed[0].code) ? .satisfied : .failed
        case .writer:
            return Self.writer(root, remaining: &remaining)
        case .concept:
            return Self.roleCount(.sourceContext, root, remaining: &remaining).map { $0 == 1 ? .satisfied : .failed } ?? .unresolved
        case .dosage:
            guard root["_dosage"] == nil, let dosage = root["dosage"]?.object, !dosage.isEmpty,
                  dosage.count <= 3, dosage.keys.allSatisfy({ ["text", "dose", "rateQuantity"].contains($0) }),
                  dosage["text"].map({ $0.string?.isEmpty == false }) ?? true else {
                return .unresolved
            }
            let quantities = [dosage["dose"], dosage["rateQuantity"]].compactMap { $0 }
            guard quantities.allSatisfy(Self.literalQuantity) else {
                return .unresolved
            }
            return quantities.isEmpty ? .failed : .satisfied
        }
    }
}

extension AdapterInvariant {
    private static func writer(_ root: Object, remaining: inout Int) -> Decision {
        guard let count = Self.roleCount(.writerRecord, root, remaining: &remaining),
              let extensions = Self.array("extension", root, remaining: &remaining) else {
            return .unresolved
        }
        var versionPresent = false
        for item in extensions {
            guard let members = item.object, let url = members["url"]?.string,
                  InheritedInvariantEvaluator.literalAbsoluteURL(url),
                  Self.literalExtension(members, remaining: &remaining) else {
                return .unresolved
            }
            if url == Canonicals.writerRecordVersion.value?.url.absoluteString {
                guard members["valueString"]?.string?.isEmpty == false else {
                    return .unresolved
                }
                versionPresent = true
            }
        }
        return versionPresent == (count > 0) ? .satisfied : .failed
    }

    // swiftlint:disable:next discouraged_optional_collection
    private static func array(_ name: String, _ root: Object, remaining: inout Int) -> [LosslessJSONValue]? {
        guard root["_" + name] == nil else {
            return nil
        }
        guard let value = root[name] else {
            return []
        }
        guard let items = value.array, !items.isEmpty, items.count <= remaining else {
            return nil
        }
        remaining -= items.count
        return items
    }

    // swiftlint:disable:next discouraged_optional_collection
    private static func codings(_ value: LosslessJSONValue?, remaining: inout Int) -> [(system: String, code: String)]? {
        guard let concept = value?.object, concept.count <= 2, concept.keys.allSatisfy({ ["coding", "text"].contains($0) }),
              concept["text"].map({ $0.string?.isEmpty == false }) ?? true, concept["coding"] != nil,
              let values = array("coding", concept, remaining: &remaining) else {
            return nil
        }
        var result: [(String, String)] = []
        for value in values {
            guard let coding = value.object, coding.count <= 6, let system = coding["system"]?.string,
                  let code = coding["code"]?.string,
                  RequiredBindingEvaluator.literalCodingSelection(coding, system: system, code: code) == .member else {
                return nil
            }
            result.append((system, code))
        }
        return result
    }

    private static func roleCount(_ role: GroveIdentifierRole, _ root: Object, remaining: inout Int) -> Int? {
        guard let identifiers = array("identifier", root, remaining: &remaining) else {
            return nil
        }
        var count = 0
        for value in identifiers {
            guard let identifier = value.object, identifier.count <= 3,
                  identifier.keys.allSatisfy({ ["type", "system", "value"].contains($0) }),
                  identifier["system"].map({ $0.string.map(InheritedInvariantEvaluator.literalAbsoluteURL) == true }) ?? true,
                  identifier["value"].map({ $0.string?.isEmpty == false }) ?? true,
                  let codes = codings(identifier["type"], remaining: &remaining) else {
                return nil
            }
            let matches = codes.contains {
                $0.system.utf8.elementsEqual(Canonicals.identifierRoleCodeSystemValue.utf8) && $0.code.utf8.elementsEqual(role.rawValue.utf8)
            }
            if matches {
                count += 1
            }
        }
        return count
    }

    private static func literalQuantity(_ value: LosslessJSONValue) -> Bool {
        guard let quantity = value.object, quantity.count <= 4, case .number = quantity["value"],
              quantity.keys.allSatisfy({ ["value", "system", "code", "unit"].contains($0) }) else {
            return false
        }
        return ["system", "code", "unit"].allSatisfy { name in quantity[name].map { $0.string?.isEmpty == false } ?? true }
    }

    /// Check only the supported wire shapes. One level of nested extensions occurs in the pinned dose schedule.
    private static func literalExtension(_ members: Object, remaining: inout Int) -> Bool {
        guard members.count == 2 else {
            return false
        }
        if members["extension"] == nil {
            return literalPayload(members)
        }
        guard let children = array("extension", members, remaining: &remaining) else {
            return false
        }
        return children.allSatisfy { child in
            guard let object = child.object, object.count == 2, object["url"]?.string?.isEmpty == false else {
                return false
            }
            return literalPayload(object)
        }
    }

    private static func literalPayload(_ members: Object) -> Bool {
        if case .boolean = members["valueBoolean"] {
            return true
        }
        if let quantity = members["valueQuantity"] {
            return literalQuantity(quantity)
        }
        if let text = members["valueDateTime"]?.string, text.utf8.prefix(129).count <= 128 {
            // Reuse the calendar check for a date-only value. No instant is retained or compared.
            let check = text.utf8.count == 10 ? text + "T00:00:00Z" : text
            if case .exact = WrittenFHIRInstant.parse(check) {
                return true
            }
            return false
        }
        if let code = members["valueCode"]?.string {
            return !code.isEmpty && code.utf8.prefix(257).count <= 256 && code.utf8.allSatisfy { (33...126).contains($0) }
        }
        return members["valueString"]?.string?.isEmpty == false
    }
}
