//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// The kind of a task, for example to choose an icon.
    public struct Category: Hashable, Sendable {
        /// Answering questions.
        public static let questionnaire = Category(system: SchedulerFormat.categorySystem, code: "questionnaire")
        /// Measuring something, such as the blood pressure.
        public static let measurement = Category(system: SchedulerFormat.categorySystem, code: "measurement")
        /// Taking a medication.
        public static let medication = Category(system: SchedulerFormat.categorySystem, code: "medication")
        /// Reading an article.
        public static let article = Category(system: SchedulerFormat.categorySystem, code: "article")
        /// Walking for a certain time, such as in a six-minute walk test.
        public static let walkingTest = Category(system: SchedulerFormat.categorySystem, code: "walking-test")
        /// Running for a certain time.
        public static let runningTest = Category(system: SchedulerFormat.categorySystem, code: "running-test")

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
}
