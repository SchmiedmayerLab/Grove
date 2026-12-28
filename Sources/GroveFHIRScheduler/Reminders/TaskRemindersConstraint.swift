//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
public import Grove
public import UserNotifications


/// Lets the app's `Standard` leave out or change single reminders.
@available(iOS 18, macOS 15, watchOS 11, *)
public protocol TaskRemindersConstraint: Standard {
    /// Decides whether the device reminds the user of an occurrence, for example because the user has turned off the reminders for its task.
    ///
    /// The scheduler asks whenever it updates the reminders. If the answer changes, call ``TaskReminders/update()``. By default, there are no exceptions.
    ///
    /// - Parameter occurrence: The occurrence, whose task has a reminder.
    @MainActor
    func shouldRemind(of occurrence: TaskOccurrence) async -> Bool

    /// Changes a reminder before it is scheduled.
    ///
    /// - Parameters:
    ///   - content: The reminder with the title and the instructions of the task.
    ///   - occurrence: The occurrence that the user is reminded of.
    @MainActor
    func prepareReminder(_ content: UNMutableNotificationContent, for occurrence: TaskOccurrence)
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskRemindersConstraint {
    /// Reminds the user of all occurrences.
    @MainActor
    public func shouldRemind(of occurrence: TaskOccurrence) async -> Bool {
        true
    }

    /// Leaves the reminder as it is.
    @MainActor
    public func prepareReminder(_ content: UNMutableNotificationContent, for occurrence: TaskOccurrence) {}
}
#endif
