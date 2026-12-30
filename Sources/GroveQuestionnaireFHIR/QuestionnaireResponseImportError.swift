//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation


/// Why a FHIR `QuestionnaireResponse` could not be read back into Grove answers.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum QuestionnaireResponseImportError: Error, Equatable, Sendable, LocalizedError {
    /// The response names a different questionnaire than the one it is imported against.
    case questionnaireMismatch(expected: String, actual: String?)
    /// An item's `linkId` names neither a question nor a group of the questionnaire.
    case unknownLinkId(String)
    /// The same `linkId` appears more than once.
    case duplicateLinkId(String)
    /// An answer's value does not match the question it belongs to.
    case answerMismatch(linkId: String, reason: String)
    /// The response carries a modifier extension Grove does not interpret.
    case unsupportedModifierExtension(String)
    /// A custom question kind can export its answers but cannot read them back.
    case customKindNotImportable(String)

    public var errorDescription: String? {
        switch self {
        case let .questionnaireMismatch(expected, actual):
            "The response answers '\(actual ?? "no questionnaire")', not '\(expected)'."
        case let .unknownLinkId(linkId):
            "The response item '\(linkId)' is not a question or group of this questionnaire."
        case let .duplicateLinkId(linkId):
            "The response states the item '\(linkId)' more than once."
        case let .answerMismatch(linkId, reason):
            "The answer to '\(linkId)' cannot be read: \(reason)."
        case let .unsupportedModifierExtension(url):
            "The response carries the modifier extension '\(url)', which changes its meaning."
        case let .customKindNotImportable(linkId):
            "The custom question '\(linkId)' has no way to read its FHIR answers back."
        }
    }
}
