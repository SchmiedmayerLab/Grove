//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import GroveFoundation


/// The user to whom an ``Outcome`` belongs. Only outcomes of earlier users have one.
@available(iOS 18, macOS 15, watchOS 11, *)
enum OutcomeOwner: OutcomeStorageKey {
    typealias Value = String

    static let identifier = "groveMovedTasksOwner"
    static let coding = UserStorageCoding.propertyList
}


extension String {
    /// Whether both texts are written with the same characters. Swift also treats texts as equal that write "é" in different ways.
    func isIdentical(to other: String) -> Bool {
        utf8.elementsEqual(other.utf8)
    }
}
#endif
