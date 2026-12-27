//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Keeps a FHIR resource behind a reference.
///
/// A resource takes up about 2 KB, because it has a field for everything that FHIR defines. Lists of tasks and occurrences are copied and sorted
/// often, which is much faster if they only contain a reference.
struct SharedResource<Resource: Hashable & Sendable>: Sendable {
    private final class Storage: Sendable {
        let resource: Resource

        init(_ resource: Resource) {
            self.resource = resource
        }
    }

    private let storage: Storage

    var resource: Resource {
        storage.resource
    }

    init(_ resource: Resource) {
        storage = Storage(resource)
    }
}


extension SharedResource: Hashable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.storage === rhs.storage || lhs.resource == rhs.resource
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(resource)
    }
}
