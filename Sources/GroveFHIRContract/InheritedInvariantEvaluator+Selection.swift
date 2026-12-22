//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension InheritedInvariantEvaluator {
    enum ComponentPattern: Sendable {
        case literal(system: String, code: String, shape: Int)
        case binding(field: Int, shape: Int)

        var shape: Int {
            switch self {
            case let .literal(_, _, shape), let .binding(_, shape): shape
            }
        }

        var code: String? {
            switch self {
            case .literal(_, let code, _): code
            case .binding(let field, _): GeneratedProfileValidation.requiredBindingFields[field].componentSlice?.code
            }
        }

        func selection(_ component: [String: LosslessJSONValue]) -> RequiredBindingEvaluator.Membership {
            switch self {
            case let .literal(system, code, _):
                RequiredBindingEvaluator.ComponentSlice.selection(component, system: system, code: code)
            case .binding(let field, _):
                GeneratedProfileValidation.requiredBindingFields[field].componentSlice?.selection(component) ?? .unresolved
            }
        }
    }

    /// Exact literal value discriminators; categories with multiple Codings remain unresolved.
    struct FixedCodingSlice: Sendable, Equatable {
        let system: String
        let code: String
        let position: Int
        let codingExtension: Int
        let conceptExtension: Int?

        // Match the literal selector's byte equality, including both Extension descriptors.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.system.utf8.elementsEqual(rhs.system.utf8) && lhs.code.utf8.elementsEqual(rhs.code.utf8)
                && lhs.position == rhs.position && lhs.codingExtension == rhs.codingExtension && lhs.conceptExtension == rhs.conceptExtension
        }

        private func removeExtension(
            _ members: inout [String: LosslessJSONValue], extensionIndex: Int, remaining: inout Int
        ) -> Bool {
            let member = GeneratedProfileValidation.inheritedInvariantMembers[extensionIndex]
            guard member.logical == "extension", member.arms.count == 1,
                  member.arms.first?.typeCode == "Extension",
                  case .known = member.read(members, remaining: &remaining, allowEmptyObject: true) else {
                return false
            }
            members.removeValue(forKey: "extension")
            return true
        }

        /// Reuse the conservative absolute HTTP(S) URI proof used by URL slices.
        /// Other system representations have no proved literal discriminator here.
        private func hasLiteralSystem(_ coding: [String: LosslessJSONValue]) -> Bool {
            guard let written = coding["system"]?.string else {
                return false
            }
            return InheritedInvariantEvaluator.literalAbsoluteURL(written)
        }

        func selection(_ members: [String: LosslessJSONValue], remaining: inout Int) -> RequiredBindingEvaluator.Membership {
            var checked = members
            if let conceptExtension {
                guard removeExtension(&checked, extensionIndex: conceptExtension, remaining: &remaining),
                      let codings = checked["coding"]?.array, codings.count == 1, var coding = codings[0].object,
                      hasLiteralSystem(coding),
                      removeExtension(&coding, extensionIndex: codingExtension, remaining: &remaining) else {
                    return .unresolved
                }
                checked["coding"] = .array([.object(coding)])
                return RequiredBindingEvaluator.literalConceptSelection(.object(checked), system: system, code: code)
            }
            guard hasLiteralSystem(checked),
                  removeExtension(&checked, extensionIndex: codingExtension, remaining: &remaining) else {
                return .unresolved
            }
            return RequiredBindingEvaluator.literalCodingSelection(checked, system: system, code: code)
        }
    }

    /// Scoped to one original root and populated only after a successful member read.
    /// Different generated root members retain independent discriminator evidence.
    struct IdentifierDiscriminators {
        private struct Entry {
            let index: Int
            let literal: RequiredBindingEvaluator.LiteralCodingDiscriminator
        }

        private enum Classification {
            case known([Entry])
            case unresolved

            init(_ occurrences: [Occurrence]) {
                var entries: [Entry] = []
                for occurrence in occurrences {
                    guard occurrence.representation == .object,
                          let literal = RequiredBindingEvaluator.IdentifierSlice.discriminator(occurrence.members) else {
                        self = .unresolved
                        return
                    }
                    entries.append(.init(index: occurrence.index, literal: literal))
                }
                self = .known(entries)
            }
        }

        private var byMember: [Int: Classification] = [:]

        mutating func select(
            _ occurrences: [Occurrence], memberIndex: Int, selector: RequiredBindingEvaluator.IdentifierSlice
        ) -> ReadResult {
            let classification: Classification
            if let cached = byMember[memberIndex] {
                classification = cached
            } else {
                classification = Classification(occurrences)
                byMember[memberIndex] = classification
            }
            guard case .known(let entries) = classification, entries.count == occurrences.count else {
                return .unresolved
            }
            var selected: [Occurrence] = []
            for (entry, occurrence) in zip(entries, occurrences) {
                guard entry.index == occurrence.index else {
                    return .unresolved
                }
                if entry.literal.membership(system: selector.system, code: selector.code) == .member {
                    selected.append(occurrence)
                }
            }
            return .known(selected)
        }
    }

    static func selectFixedCodingSlice(_ occurrences: [Occurrence], selector: FixedCodingSlice, remaining: inout Int) -> ReadResult {
        var selected: [Occurrence] = []
        for occurrence in occurrences {
            guard occurrence.representation == .object else {
                return .unresolved
            }
            switch selector.selection(occurrence.members, remaining: &remaining) {
            case .member:
                selected.append(occurrence)
            case .nonmember:
                continue
            case .unresolved:
                return .unresolved
            }
        }
        return .known(selected)
    }

    static func selectFirstMember(
        _ occurrences: [Occurrence],
        field: Field,
        memberIndex: Int,
        identifierDiscriminators: inout IdentifierDiscriminators,
        remaining: inout Int
    ) -> ReadResult {
        if let bindingIndex = field.identifierSliceBindingField {
            guard let selector = GeneratedProfileValidation.requiredBindingFields[bindingIndex].identifierSlice else {
                return .unresolved
            }
            if field.identifierExtensionSlice {
                return selectIdentifierExtensionSlice(
                    occurrences,
                    selector: selector,
                    extensionMember: GeneratedProfileValidation.inheritedInvariantMembers[field.target],
                    remaining: &remaining
                )
            }
            return identifierDiscriminators.select(occurrences, memberIndex: memberIndex, selector: selector)
        }
        if let pattern = field.componentPattern {
            return selectComponentSlice(occurrences, pattern: pattern)
        }
        if let choiceType = field.choiceType {
            guard occurrences.allSatisfy({ $0.typeCode != nil }) else {
                return .unresolved
            }
            return .known(occurrences.filter { $0.typeCode == choiceType })
        }
        return .known(occurrences)
    }

    static func selectComponentSlice(_ occurrences: [Occurrence], pattern: ComponentPattern) -> ReadResult {
        let names = GeneratedProfileValidation.inheritedInvariantShapes[pattern.shape].knownNames
        var selected: [Occurrence] = []
        for occurrence in occurrences {
            let members = occurrence.members
            guard occurrence.representation == .object, members.count <= 512,
                  members.keys.allSatisfy(names.contains), members["_modifierExtension"] == nil else {
                return .unresolved
            }
            switch pattern.selection(members) {
            case .member:
                selected.append(occurrence)
            case .nonmember:
                continue
            case .unresolved:
                return .unresolved
            }
        }
        return .known(selected)
    }

    /// The signed selector still checks all original non-extension fields. Only an established
    /// Extension collection can be ignored for the selection of that same collection.
    static func selectIdentifierExtensionSlice(
        _ occurrences: [Occurrence],
        selector: RequiredBindingEvaluator.IdentifierSlice,
        extensionMember: Member,
        remaining: inout Int
    ) -> ReadResult {
        guard extensionMember.logical == "extension", !extensionMember.choice,
              extensionMember.arms.count == 1, let arm = extensionMember.arms.first,
              arm.typeCode == "Extension", arm.member.repeating else {
            return .unresolved
        }
        var selected: [Occurrence] = []
        for occurrence in occurrences {
            guard occurrence.representation == .object,
                  case .known = extensionMember.read(occurrence.members, remaining: &remaining, allowEmptyObject: true) else {
                return .unresolved
            }
            var discriminatorMembers = occurrence.members
            discriminatorMembers.removeValue(forKey: "extension")
            switch selector.selection(discriminatorMembers) {
            case .member:
                selected.append(occurrence)
            case .nonmember:
                continue
            case .unresolved:
                return .unresolved
            }
        }
        return .known(selected)
    }

    /// All physical occurrences must have an unambiguous literal discriminator.
    static func selectURLSlice(_ located: [Located], url: String) -> LocatedResult {
        var selected: [Located] = []
        for occurrence in located {
            let members = occurrence.occurrence.members
            guard occurrence.occurrence.representation == .object, members["_url"] == nil,
                  let written = members["url"]?.string, literalAbsoluteURL(written) else {
                return .unresolved
            }
            if written.utf8.elementsEqual(url.utf8) {
                selected.append(occurrence)
            }
        }
        return .known(selected)
    }

    static func isLiteralUntypedIdentifier(_ members: [String: LosslessJSONValue]) -> Bool {
        guard members.count == 2, let system = members["system"]?.string, literalAbsoluteURL(system),
              let value = members["value"]?.string else {
            return false
        }
        let bytes = value.utf8.prefix(257)
        return !bytes.isEmpty && bytes.count <= 256 && bytes.allSatisfy { (33...126).contains($0) }
    }

    static func literalAbsoluteURL(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard (8...4096).contains(bytes.count) else {
                return false
            }
            var index: Int
            if bytes.starts(with: "https://".utf8) {
                index = 8
            } else if bytes.starts(with: "http://".utf8) {
                index = 7
            } else {
                return false
            }
            guard let hostEnd = literalHostEnd(in: bytes, start: index) else {
                return false
            }
            return hasLiteralURLSuffix(in: bytes, start: hostEnd)
        }
    }

    private static func literalHostEnd(in bytes: UnsafeBufferPointer<UInt8>, start: Int) -> Int? {
        var index = start
        // Each dot-separated host label starts and ends with an ASCII alphanumeric.
        var previous: UInt8 = 46
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 47 || byte == 63 || byte == 35 { break }
            if !asciiAlphanumeric(byte) {
                guard (byte == 45 && previous != 46) || (byte == 46 && asciiAlphanumeric(previous)) else {
                    return nil
                }
            }
            previous = byte
            index += 1
        }
        return asciiAlphanumeric(previous) ? index : nil
    }

    private static func hasLiteralURLSuffix(in bytes: UnsafeBufferPointer<UInt8>, start: Int) -> Bool {
        var index = start
        var hasFragment = false
        while index < bytes.count {
            switch bytes[index] {
            case 35: // #
                guard !hasFragment else {
                    return false
                }
                hasFragment = true
            case 48...57, 65...90, 97...122, // ASCII alphanumerics
                 33, 36, 38...47, 58, 59, 61, 63, 64, 95, 126: // Allowed URI punctuation
                break
            default:
                return false
            }
            index += 1
        }
        return true
    }

    private static func asciiAlphanumeric(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
    }
}
