//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import ModelsR4


extension Reference {
    /// A Reference that names no target and carries only `reason`: its extension with its code.
    package convenience init(dataAbsent reason: DataAbsentReasonContract) {
        self.init(extension: [Extension(url: reason.extensionURL, value: .code(reason.code.asFHIRStringPrimitive()))])
    }

    /// The code of the data-absent reason this Reference states when it carries nothing but one `url` extension with a
    /// code, or `nil` for any other Reference.
    package func dataAbsentReasonCode(extension url: FHIRPrimitive<FHIRURI>) -> String? {
        guard reference == nil, identifier == nil, type == nil, display == nil, id == nil,
              let extensions = self.extension, extensions.count == 1, let reason = extensions.first,
              reason.id == nil, reason.extension == nil, reason.url == url,
              case .code(let code)? = reason.value, code.id == nil, code.extension == nil else {
            return nil
        }
        return code.value?.string
    }
}


extension DataAbsentReferencePolicy {
    /// Whether `reference`, at this policy's path of a resource claiming `profiles`, is a data-absent reference the
    /// policy admits: the resource claims one of its profiles and the Reference carries only one of its reasons.
    package func admits(_ reference: Reference, profiles claimed: [FHIRPrimitive<Canonical>]) -> Bool {
        guard profiles.contains(where: claimed.contains), let code = reference.dataAbsentReasonCode(extension: extensionURL) else {
            return false
        }
        return codes.contains(code)
    }
}
