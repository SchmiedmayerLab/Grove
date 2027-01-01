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

    /// qty-3: a `Quantity` with a code also has a system, so a code without a system is recorded as text.
    package init(system: URL?, code: String?, text: String?) {
        self.system = system
        self.code = system == nil ? nil : code
        self.text = text ?? code
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Kind.NumericTaskConfig {
    /// The unit an answer is recorded in: the unit option with exactly `chosenCode`, or the question's fixed unit.
    package func recordedUnit(ofAnswerIn chosenCode: String?) -> RecordedQuantityUnit {
        recordedUnit(ofAnswerIn: chosenCode, option: chosenCode.flatMap(unitOption(withCode:)))
    }

    /// The first unit option with exactly the code `code`; one in another Unicode normalization is another unit.
    private func unitOption(withCode code: String) -> UnitOption? {
        unitOptions.first { $0.code.utf8.elementsEqual(code.utf8) }
    }

    /// The unit an answer is recorded in, with `option`, the first unit option whose code is `chosenCode`.
    package func recordedUnit(ofAnswerIn chosenCode: String?, option: UnitOption?) -> RecordedQuantityUnit {
        let fixedText = unit.base.isEmpty ? nil : unit.base
        guard let chosenCode else {
            return RecordedQuantityUnit(system: unitSystem, code: unitCode, text: fixedText ?? unitCode)
        }
        return RecordedQuantityUnit(
            system: option?.system ?? unitSystem,
            code: chosenCode,
            text: option?.display.base ?? fixedText ?? chosenCode
        )
    }

    /// The unit a condition value is recorded in; a code without a system takes the system the question gives it.
    package func recordedUnit(ofConditionWith system: URL?, code: String?, text: String?) -> RecordedQuantityUnit {
        recordedUnit(ofConditionWith: system, code: code, text: text, option: code.flatMap(unitOption(withCode:)))
    }

    /// The unit a condition value is recorded in, with `option`, the first unit option whose code is `code`.
    package func recordedUnit(ofConditionWith system: URL?, code: String?, text: String?, option: UnitOption?) -> RecordedQuantityUnit {
        let system = system ?? code.flatMap { _ in option?.system ?? unitSystem }
        return RecordedQuantityUnit(system: system, code: code, text: text)
    }
}
