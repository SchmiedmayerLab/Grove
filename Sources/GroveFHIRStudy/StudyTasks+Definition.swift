//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
public import GroveFHIRScheduler
import GroveScheduler
public import GroveStudyDefinition


#if !canImport(Darwin)
/// The reason why a study with a walking or running test can't be registered on this platform.
struct TitleIsUnavailable: Error, CustomStringConvertible {
    let test: TimedWalkingTestConfiguration

    var description: String {
        "The titles of walking and running tests are only available on Apple platforms."
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// Turns a schedule of a study into a task.
    ///
    /// - Throws: `StudyTasks.Omission` if the schedule can't have a task, or an error if a file of the study can't be read.
    init(_ schedule: StudyDefinition.ComponentSchedule, of study: StudyBundle, for enrollment: StudyTasks.Enrollment) throws {
        guard let component = study.studyDefinition.component(withId: schedule.componentId) else {
            throw StudyTasks.Omission.hasNoComponent
        }
        guard let category = Category(component) else {
            throw StudyTasks.Omission.isHealthData
        }
        let (title, instructions) = try Self.texts(of: component, in: study)
        let origin = StudyTaskOrigin(schedule, of: study.id, enrollment: enrollment.number)
        self.init(
            id: origin.taskID,
            title: title,
            instructions: instructions,
            category: category,
            schedule: try TaskSchedule(schedule, of: study.studyDefinition, for: enrollment),
            completionPolicy: CompletionPolicy(schedule.completionPolicy),
            reminder: try Reminder(schedule.notifications),
            component: component.id.canonicalURL,
            userInfo: origin.userInfo
        )
        isEndPartOfRevision = false
        do {
            try validate()
        } catch {
            // This is logged. The id of the task would say how often the user has started over.
            throw StudyTasks.Omission.isInvalid(error.reason)
        }
    }

    private static func texts(of component: StudyDefinition.Component, in study: StudyBundle) throws -> (title: Text, instructions: Text?) {
        if case .timedWalkingTest(let component) = component {
            #if canImport(Darwin)
            // The title comes from a string catalog, so it may be a different one on other platforms.
            return (Text(localized: component.test.displayTitle), nil)
            #else
            // Leaving out the task would end it on the user's other devices.
            throw TitleIsUnavailable(test: component.test)
            #endif
        }
        guard let texts = try study.texts(for: component), let title = texts.title else {
            throw StudyTasks.Omission.hasNoTitle
        }
        let instructions = texts.instructions
        return (
            Text(title.text, language: texts.language, translations: title.translations),
            instructions.map { Text($0.text, language: texts.language, translations: $0.translations) }
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Category {
    /// The kind of a study component, or `nil` if the user doesn't have to do anything for it.
    fileprivate init?(_ component: StudyDefinition.Component) {
        switch component {
        case .questionnaire:
            self = .questionnaire
        case .informational:
            self = .article
        case .timedWalkingTest(let component):
            self = switch component.test.kind {
            case .walking: .walkingTest
            case .running: .runningTest
            }
        case .customActiveTask(let component):
            self = .activeTask(component.activeTask)
        case .healthDataCollection:
            return nil
        }
    }

    /// The kind of a custom active task of a study.
    public static func activeTask(_ activeTask: StudyDefinition.CustomActiveTaskComponent.ActiveTask) -> Self {
        TaskDefinition.Category(system: "https://grovealliance.org/fhir/study/CodeSystem/active-task", code: activeTask.identifier)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.CompletionPolicy {
    fileprivate init(_ policy: AllowedCompletionPolicy) {
        self = switch policy {
        case .anytime: .anytime
        case .sameDay: .sameDay
        case .afterStart: .afterStart
        case .sameDayAfterStart: .sameDayAfterStart
        case .duringEvent: .during
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Reminder {
    fileprivate init?(_ notifications: StudyDefinition.ComponentSchedule.NotificationsConfig) throws(StudyTasks.Omission) {
        switch notifications {
        case .disabled:
            return nil
        case .enabled(_, nil):
            self = .atStart
        case .enabled(_, let time?):
            self = .at(try LocalTime(orOmit: time.hour, time.minute, time.second))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskSchedule {
    fileprivate init(
        _ schedule: StudyDefinition.ComponentSchedule,
        of study: StudyDefinition,
        for enrollment: StudyTasks.Enrollment
    ) throws(StudyTasks.Omission) {
        let end: End = enrollment.end.map { .on($0.adding(days: -1)) } ?? .never
        switch schedule.scheduleDefinition {
        case let .repeated(pattern, offset):
            try self.init(pattern, starting: try enrollment.start.adding(offset), ending: end)
        case let .once(.event(.completedTask(component), offsetInDays, time)):
            let triggers = Self.triggers(of: schedule, after: component, days: offsetInDays, in: study, for: enrollment)
            let id = StudyTaskOrigin.taskID(of: schedule.id, enrollment: enrollment.number)
            guard triggers.contains(where: { $0.task != id }) else {
                throw .hasNoTrigger
            }
            let times = try time.map { time throws(StudyTasks.Omission) in [try LocalTime(orOmit: time.hour, time.minute, time.second)] } ?? []
            self.init(rhythm: .once, times: times, start: .after(triggers), end: end)
        case .once(let schedule):
            let (date, time) = try Self.dateAndTime(of: schedule, for: enrollment)
            if let end = enrollment.end, date >= end {
                throw .isAfterEnd
            }
            self = .once(on: date, at: time)
        }
    }

    private init(
        _ pattern: StudyDefinition.ComponentSchedule.ScheduleDefinition.RepetitionPattern,
        starting start: LocalDate,
        ending end: End
    ) throws(StudyTasks.Omission) {
        let (rhythm, time): (Rhythm, LocalTime) = switch pattern {
        case let .daily(interval, hour, minute, second):
            (.daily(every: interval), try LocalTime(orOmit: hour, minute, second))
        case let .weekly(interval, weekday, hour, minute, second):
            (.weekly(every: interval, weekdays: weekday.map { [$0] } ?? []), try LocalTime(orOmit: hour, minute, second))
        case let .monthly(interval, day, hour, minute, second):
            (.monthly(every: interval, day: day), try LocalTime(orOmit: hour, minute, second))
        }
        self.init(rhythm: rhythm, times: [time], start: .on(start), end: end)
    }

    /// All tasks of a component, which another one follows. It can also follow itself, so that the user does it again and again.
    ///
    /// This includes tasks that aren't registered, for example because they are due after the user has left. Otherwise, the end would change the definition.
    private static func triggers(
        of schedule: StudyDefinition.ComponentSchedule,
        after component: StudyDefinition.Component.ID,
        days: Int,
        in study: StudyDefinition,
        for enrollment: StudyTasks.Enrollment
    ) -> [Trigger] {
        var ids: Set<UUID> = []
        return study.componentSchedules
            // Only the first one with an id has a task.
            .filter { ids.insert($0.id).inserted }
            .filter { $0.componentId == component && ($0.id != schedule.id || days > 0) }
            .map { Trigger(task: StudyTaskOrigin.taskID(of: $0.id, enrollment: enrollment.number), days: days) }
    }

    /// The date and the time of a task that is due once. Without a time, it takes the whole day.
    private static func dateAndTime(
        of schedule: StudyDefinition.ComponentSchedule.ScheduleDefinition.OneTimeSchedule,
        for enrollment: StudyTasks.Enrollment
    ) throws(StudyTasks.Omission) -> (LocalDate, LocalTime?) {
        switch schedule {
        case .date(let components):
            // The date applies wherever the user is, so a time zone in the components has no meaning.
            guard let year = components.year, let month = components.month, let day = components.day,
                  let date = LocalDate(year: year, month: month, day: day) else {
                throw .isInvalid("There is no such date: \(components)")
            }
            guard let hour = components.hour else {
                return (date, nil)
            }
            return (date, try LocalTime(orOmit: hour, components.minute ?? 0, components.second ?? 0))
        case let .event(.enrollment, offsetInDays, time), let .event(.activation, offsetInDays, time):
            // The app decides whether a new installation starts a new enrollment, so there is no difference between the two.
            let date = try enrollment.start.adding(DateComponents(day: offsetInDays))
            guard let time else {
                return (date, nil)
            }
            return (date, try LocalTime(orOmit: time.hour, time.minute, time.second))
        case .event:
            throw .unsupportedEvent
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalDate {
    /// Adds a study's offset: first the years and months as one number of months, then the weeks and days as one number of days.
    fileprivate func adding(_ offset: DateComponents) throws(StudyTasks.Omission) -> LocalDate {
        var others = offset
        (others.year, others.month, others.weekOfYear, others.weekOfMonth, others.day) = (nil, nil, nil, nil, nil)
        guard others == DateComponents() else {
            throw .isInvalid("An offset can only have years, months, weeks and days: \(offset)")
        }
        let numbers = [offset.year, offset.month, offset.weekOfYear, offset.weekOfMonth, offset.day].map { Int64($0 ?? 0) }
        // This only prevents an overflow. Far smaller numbers already give a date that doesn't exist.
        guard numbers.allSatisfy({ abs($0 / 1_000_000_000) == 0 }),
              let date = adding(months: numbers[0] * 12 + numbers[1])?.adding(days: (numbers[2] + numbers[3]) * 7 + numbers[4]) else {
            throw .isInvalid("The offset leads to a date that doesn't exist: \(offset)")
        }
        return date
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalTime {
    fileprivate init(orOmit hour: Int, _ minute: Int, _ second: Int) throws(StudyTasks.Omission) {
        guard let time = LocalTime(hour: hour, minute: minute, second: second) else {
            throw .isInvalid("There is no such time: \(hour):\(minute):\(second)")
        }
        self = time
    }
}
