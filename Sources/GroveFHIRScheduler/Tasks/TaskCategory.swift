//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// The kind of a task, for example to choose an icon.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskCategory: Hashable, Sendable {
    /// Answering questions.
    public static let questionnaire = TaskCategory(system: SchedulerFormat.categorySystem, code: "questionnaire")
    /// Measuring something, such as the blood pressure.
    public static let measurement = TaskCategory(system: SchedulerFormat.categorySystem, code: "measurement")
    /// Taking a medication.
    public static let medication = TaskCategory(system: SchedulerFormat.categorySystem, code: "medication")

    /// The code system that defines the code.
    public let system: String
    /// The code.
    public let code: String

    /// Creates a category from an app's own code system.
    ///
    /// - Parameters:
    ///   - system: The URL of the code system. It has to be the same on all platforms.
    ///   - code: The code.
    public init(system: String, code: String) {
        self.system = system
        self.code = code
    }
}
