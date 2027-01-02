//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveQuestionnaire
import GroveQuestionnaireFHIR


extension QuestionnaireEnablement.Occurrence {
    /// The state as the fixtures of the guide write it: `nil` when it is unknown.
    var isEnabled: Bool? { // swiftlint:disable:this discouraged_optional_boolean
        switch state {
        case .enabled: true
        case .disabled: false
        case .unknown: nil
        }
    }
}


extension EnablementOutcome {
    /// The outcome as the fixtures of the guide write it: `nil` when it is unknown.
    var holds: Bool? { // swiftlint:disable:this discouraged_optional_boolean
        switch self {
        case .met: true
        case .notMet: false
        case .unknown: nil
        }
    }
}


extension QuestionnaireEnablement.Condition.Outcome {
    /// The outcome as the fixtures of the guide write it: `nil` when it is unknown.
    var holds: Bool? { // swiftlint:disable:this discouraged_optional_boolean
        switch self {
        case .met: true
        case .notMet: false
        case .unknown: nil
        }
    }
}
