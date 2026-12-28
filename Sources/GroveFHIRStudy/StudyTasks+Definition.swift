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


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// Turns a schedule of a study into a task.
    ///
    /// - Throws: `StudyTasks.Omission` if the schedule can't have a task, or an error if a file of the study can't be read.
    init(_ schedule: StudyDefinition.ComponentSchedule, of study: StudyBundle, for enrollment: StudyTasks.Enrollment) throws {
        guard let component = study.studyDefinition.component(withId: schedule.componentId), let category = Category(component) else {
            throw StudyTasks.Omission.hasNoComponent
        }
        let (title, instructions) = try Self.texts(of: component, in: study)
        self.init(
            id: StudyTaskID(enrollment: enrollment.number, study: study.id, schedule: schedule).value,
            title: title,
            instructions: instructions,
            category: category,
            schedule: try TaskSchedule(schedule.scheduleDefinition, for: enrollment),
            completionPolicy: CompletionPolicy(schedule.completionPolicy),
            reminder: try Reminder(schedule.notifications),
            component: "urn:uuid:" + component.id.lowercase
        )
        do {
            try validate()
        } catch {
            throw StudyTasks.Omission.isInvalid(error.description)
        }
    }

    private static func texts(of component: StudyDefinition.Component, in study: StudyBundle) throws -> (title: Text, instructions: Text?) {
        #if canImport(Darwin)
        if case .timedWalkingTest(let component) = component {
            // The title comes from a string catalog, so it may be a different one on other platforms.
            return (Text(localized: component.test.displayTitle), nil)
        }
        #endif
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
        _ definition: StudyDefinition.ComponentSchedule.ScheduleDefinition,
        for enrollment: StudyTasks.Enrollment
    ) throws(StudyTasks.Omission) {
        switch definition {
        case let .repeated(pattern, offset):
            try self.init(pattern, starting: try enrollment.start.adding(offset), until: enrollment.end)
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
        until end: LocalDate?
    ) throws(StudyTasks.Omission) {
        let (rhythm, time): (Rhythm, LocalTime) = switch pattern {
        case let .daily(interval, hour, minute, second):
            (.daily(every: interval), try LocalTime(orOmit: hour, minute, second))
        case let .weekly(interval, weekday, hour, minute, second):
            (.weekly(every: interval, weekdays: weekday.map { [$0] } ?? []), try LocalTime(orOmit: hour, minute, second))
        case let .monthly(interval, day, hour, minute, second):
            (.monthly(every: interval, day: day), try LocalTime(orOmit: hour, minute, second))
        }
        self.init(rhythm: rhythm, times: [time], start: .on(start), end: end.map { .on($0.adding(days: -1)) } ?? .never)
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
            let date = enrollment.start.adding(days: offsetInDays)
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
        let (years, months, days) = (offset.year ?? 0, offset.month ?? 0, offset.day ?? 0)
        let weeks = (offset.weekOfYear ?? 0) + (offset.weekOfMonth ?? 0)
        let limit = 1_000_000
        guard [years, months, weeks, days].allSatisfy({ (-limit...limit).contains($0) }), let date = adding(months: years * 12 + months) else {
            throw .isInvalid("The offset is too large: \(offset)")
        }
        return date.adding(days: weeks * 7 + days)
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
