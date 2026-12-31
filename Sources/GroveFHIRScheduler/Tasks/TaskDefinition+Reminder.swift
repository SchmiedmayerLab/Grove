//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// When a device reminds the user of an open occurrence.
    public enum Reminder: Hashable, Sendable {
        /// When the occurrence starts. If it takes the whole day, this is at 9:00, unless the app has chosen another time.
        case atStart
        /// At a certain time on the date of the occurrence.
        case at(LocalTime)
    }
}
