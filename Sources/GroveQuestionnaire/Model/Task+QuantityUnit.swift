//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


/// The unit of a FHIR `Quantity` as a response or an enableWhen condition records it: coding system, code and text.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct RecordedQuantityUnit: Hashable, Sendable {
    package let system: URL?
    package let code: String?
    package let text: String?

    /// Whether the unit has a computable identity: a code and the system that defines it.
    private var isCoded: Bool {
        system != nil && code != nil
    }

    /// qty-3: a `Quantity` with a code also has a system, so a code without a system is recorded as text.
    package init(system: URL?, code: String?, text: String?) {
        self.system = system
        self.code = system == nil ? nil : code
        self.text = text ?? code
    }

    /// FHIR compares strings by their characters as written, without Unicode normalization.
    private static func isSameText(_ left: String?, _ right: String?) -> Bool {
        left.map { Array($0.utf8) } == right.map { Array($0.utf8) }
    }

    /// Whether equal values in this unit and in `other` are equal quantities, as the Questionnaire Exchange guide decides.
    ///
    /// Units are not converted. Coded units are the same when code and system are, whatever their text. Units without
    /// a code are the same when their text is, also when both have none. A coded unit is never the same as an uncoded one.
    package func isSame(as other: Self) -> Bool {
        if isCoded, other.isCoded {
            return system == other.system && Self.isSameText(code, other.code)
        }
        return system == nil && other.system == nil && Self.isSameText(text, other.text)
    }

    /// Whether a quantity in this unit is less than, equal to or greater than one in `other`. Only quantities in the
    /// same coded unit have an order: a text does not identify a unit, and units are not converted.
    package func orders(with other: Self) -> Bool {
        isCoded && isSame(as: other)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Kind.NumericTaskConfig {
    /// The unit an answer is recorded in: the unit option with `chosenCode`, or the question's fixed unit.
    package func recordedUnit(ofAnswerIn chosenCode: String?) -> RecordedQuantityUnit {
        let fixedText = unit.base.isEmpty ? nil : unit.base
        guard let chosenCode else {
            return RecordedQuantityUnit(system: unitSystem, code: unitCode, text: fixedText ?? unitCode)
        }
        let option = unitOptions.first { $0.code == chosenCode }
        return RecordedQuantityUnit(
            system: option?.system ?? unitSystem,
            code: chosenCode,
            text: option?.display.base ?? fixedText ?? chosenCode
        )
    }

    /// The unit a condition value is recorded in; a code without a system takes the system the question gives it.
    package func recordedUnit(ofConditionWith system: URL?, code: String?, text: String?) -> RecordedQuantityUnit {
        let system = system ?? code.flatMap { code in unitOptions.first { $0.code == code }?.system ?? unitSystem }
        return RecordedQuantityUnit(system: system, code: code, text: text)
    }
}
