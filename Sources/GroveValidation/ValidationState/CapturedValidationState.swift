//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2023 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


/// A momentary snapshot of the current validation state of a view.
///
/// This structure provides context to a particular ``ValidationEngine`` instance by capturing it's input
/// and optionally a [FocusState](https://developer.apple.com/documentation/SwiftUI/FocusState) value.
///
/// This particularly allows to run a validation from the outside of a view.
@available(iOS 18, macOS 15, watchOS 11, *)
@dynamicMemberLookup
@MainActor
public struct CapturedValidationState {
    nonisolated private let engine: ValidationEngine
    nonisolated private let input: String
    private let focusState: FocusState<Bool>.Binding

    /// Indicates if the captured input passes the ``ValidationEngine/validationRules`` of the engine.
    ///
    /// This checks the captured input itself, whereas ``ValidationEngine/inputValid`` reports the last validation the engine ran,
    /// which may still be pending (debounced), or may belong to a previous input.
    /// Empty input on an engine that never ran counts as no input
    /// (see ``ValidationEngine/Configuration-swift.struct/considerNoInputAsValid``).
    public var inputValid: Bool {
        engine.isValid(input)
    }

    init(engine: ValidationEngine, input: String, focus focusState: FocusState<Bool>.Binding) {
        self.engine = engine
        self.input = input
        self.focusState = focusState
    }

    /// Moves focus to this field.
    func moveFocus() {
        focusState.wrappedValue = true
    }

    /// Execute the validation engine for the current state of the captured view.
    @MainActor public func runValidation() {
        engine.runValidation(input: input)
    }

    /// Access properties of the underlying ``ValidationEngine``.
    /// - Parameter keyPath: The key path into the validation engine.
    /// - Returns: The value of the property.
    public subscript<Value>(dynamicMember keyPath: KeyPath<ValidationEngine, Value>) -> Value {
        engine[keyPath: keyPath]
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension CapturedValidationState: Equatable, Sendable {
    nonisolated public static func == (lhs: CapturedValidationState, rhs: CapturedValidationState) -> Bool {
        lhs.engine === rhs.engine && lhs.input == rhs.input
    }
}
