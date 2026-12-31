//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


import Foundation
import SwiftDiagnostics
public import SwiftSyntax
public import SwiftSyntaxMacros


/// Turns a property into one that reads and writes a value in the user info of a task.
public enum UserInfoEntryMacro {
    /// The key in the argument of the macro, or the name of the property.
    private static func key(in node: AttributeSyntax, for name: TokenSyntax) throws -> String {
        guard case .argumentList(let arguments) = node.arguments, let argument = arguments.first(where: { $0.label?.text == "key" }),
              !argument.expression.is(NilLiteralExprSyntax.self) else {
            let key = name.identifier?.name ?? name.text
            guard isValid(key) else {
                throw error(name, "The name isn't a valid key, because it contains more than ASCII characters. Set a key with 'key:'.")
            }
            return key
        }
        guard let key = argument.expression.as(StringLiteralExprSyntax.self)?.representedLiteralValue else {
            throw error(argument.expression, "The key has to be a text without interpolations.")
        }
        guard isValid(key) else {
            throw error(argument.expression, "A key can only contain ASCII characters without spaces.")
        }
        return key
    }

    /// The scheduler refuses other keys when the task is registered.
    private static func isValid(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }

    private static func error(_ syntax: some SyntaxProtocol, _ message: String) -> DiagnosticsError {
        DiagnosticsError(syntax: syntax, message: message, id: .invalidSyntax)
    }
}


extension UserInfoEntryMacro: AccessorMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        guard let variable = declaration.as(VariableDeclSyntax.self), variable.bindingSpecifier.tokenKind == .keyword(.var),
              let binding = variable.bindings.first, variable.bindings.count == 1,
              let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier else {
            throw error(declaration, "'@UserInfoEntry' can only be applied to a single 'var'.")
        }
        guard context.lexicalContext.first?.is(ExtensionDeclSyntax.self) == true else {
            throw error(declaration, "'@UserInfoEntry' can only be applied to a 'var' in an extension of 'TaskDefinition.UserInfo'.")
        }
        guard let type = binding.typeAnnotation?.type else {
            throw error(binding, "The property needs a type.")
        }
        let contentType: TypeSyntax
        if let optional = type.as(OptionalTypeSyntax.self) {
            contentType = optional.wrappedType.trimmed
        } else if binding.initializer != nil {
            contentType = type.trimmed
        } else {
            throw error(binding, "The property needs a type that ends with '?', or a default value.")
        }
        let value: ExprSyntax = "self[\(literal: try key(in: node, for: name)), as: (\(contentType)).self]"
        let getter: AccessorDeclSyntax = if let defaultValue = binding.initializer?.value.trimmed {
            """
            get {
            if let value = \(value) {
            return value
            }
            return \(defaultValue)
            }
            """
        } else {
            """
            get {
            \(value)
            }
            """
        }
        return [
            getter,
            """
            set {
            \(value) = newValue
            }
            """
        ]
    }
}
