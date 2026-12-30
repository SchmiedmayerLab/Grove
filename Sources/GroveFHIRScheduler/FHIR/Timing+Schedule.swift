//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
import ModelsR4


/// A schedule as it is stored in a `Timing`: with an active period, and with a start date or triggers.
@available(iOS 18, macOS 15, watchOS 11, *)
struct StoredSchedule: Hashable, Sendable {
    /// Another task that makes this one due.
    struct Trigger: Hashable, Sendable {
        let task: TaskIdentifier
        let days: Int64
    }

    let rhythm: TaskSchedule.Rhythm
    let times: [LocalTime]
    let duration: Swift.Duration?
    /// The start date, if it is written down. Otherwise, the schedule counts from the start of the active period.
    let statedStartDate: LocalDate?
    /// The tasks that this one follows. If there are any, the schedule has no start date.
    let triggers: [Trigger]
    let period: ActivePeriod

    /// The start date, or `nil` if the task follows others.
    var startDate: LocalDate? {
        triggers.isEmpty ? statedStartDate ?? period.firstDay : nil
    }

    /// The dates on which the task is due, or `nil` if they depend on what the user has done.
    var dueDates: DueDates? {
        startDate.map { DueDates(rhythm: rhythm, startDate: $0) }
    }

    /// The times of the occurrences on each due day. One that takes the whole day has no time.
    var occurrenceTimes: [LocalTime?] {
        times.isEmpty ? [nil] : times
    }

    /// Whether the schedule can have an occurrence in its active period.
    var canHaveOccurrence: Bool {
        guard let dueDates else {
            // Nobody knows yet when the user does the other tasks.
            return true
        }
        guard let first = dueDates.first(notBefore: period.firstDay) else {
            return false
        }
        return period.contains(first)
    }
}


// MARK: Reading

@available(iOS 18, macOS 15, watchOS 11, *)
extension StoredSchedule {
    /// Reads a schedule from a `Timing`, which may only contain what "Supported schedules" in `docs/fhir-scheduler/occurrences.md` lists.
    init(_ timing: Timing) throws(UnsupportedFormat) {
        guard timing.code == nil, timing.event == nil, timing.id == nil, timing.extension == nil, timing.modifierExtension == nil,
              let timing = timing.repeat else {
            throw UnsupportedFormat("The schedule contains something other than 'repeat'.")
        }
        guard timing.countMax == nil, timing.durationMax == nil, timing.frequencyMax == nil, timing.periodMax == nil,
              timing.offset == nil, timing.when == nil, timing.id == nil else {
            throw UnsupportedFormat("The schedule contains fields that aren't supported.")
        }
        self.period = try Self.activePeriod(of: timing)
        self.times = try Self.times(of: timing)
        self.duration = try Self.duration(of: timing)
        if duration != nil, times.isEmpty {
            throw UnsupportedFormat("The schedule has a duration, but no time.")
        }
        let supportedExtensions = [SchedulerFormat.Extension.start, SchedulerFormat.Extension.trigger, SchedulerFormat.Extension.dayOfMonth]
        guard timing.extension?.allSatisfy({ supportedExtensions.contains($0.url) }) ?? true else {
            throw UnsupportedFormat("The schedule contains an extension that isn't supported.")
        }
        self.triggers = try Self.triggers(of: timing)
        let start = try timing.onlyExtension(SchedulerFormat.Extension.start)
        self.statedStartDate = if let start { try Self.startDate(from: start) } else { nil }
        guard triggers.isEmpty || statedStartDate == nil else {
            throw UnsupportedFormat("A task that follows others has no start date.")
        }
        self.rhythm = try Self.rhythm(of: timing, numberOfTimes: max(times.count, 1))
        guard triggers.isEmpty || rhythm == .once else {
            throw UnsupportedFormat("Only a task that is due once can follow another one.")
        }
    }

    private static func activePeriod(of timing: TimingRepeat) throws(UnsupportedFormat) -> ActivePeriod {
        guard case .period(let period) = timing.bounds, period.id == nil, period.extension == nil, let start = period.start else {
            throw UnsupportedFormat("The schedule has no active period.")
        }
        _ = try start.plainValue("The start of the active period")
        _ = try period.end?.plainValue("The end of the active period")
        guard let period = ActivePeriod(period) else {
            throw UnsupportedFormat("The active period isn't made of complete dates, or ends before it starts.")
        }
        return period
    }

    private static func times(of timing: TimingRepeat) throws(UnsupportedFormat) -> [LocalTime] {
        var times: [LocalTime] = []
        for time in timing.timeOfDay ?? [] {
            guard let time = LocalTime(try time.plainValue("A time of day")) else {
                throw UnsupportedFormat("A time of day isn't in the form 09:00:00.")
            }
            times.append(time)
        }
        guard Set(times).count == times.count else {
            throw UnsupportedFormat("A time of day appears twice.")
        }
        return times.sorted()
    }

    private static func duration(of timing: TimingRepeat) throws(UnsupportedFormat) -> Swift.Duration? {
        guard timing.duration != nil || timing.durationUnit != nil else {
            return nil
        }
        guard let value = try timing.duration?.plainValue("The duration").decimal,
              let unit = try timing.durationUnit?.plainValue("The unit of the duration").string,
              let duration = Swift.Duration(value: value, fhirUnit: unit), duration >= TaskSchedule.shortestDuration else {
            throw UnsupportedFormat("The duration isn't a number of seconds, minutes or hours, or is shorter than a millisecond.")
        }
        return duration
    }

    private static func startDate(from start: ModelsR4.Extension) throws(UnsupportedFormat) -> LocalDate {
        guard case .date(let date) = start.value, start.extension == nil, start.id == nil,
              let date = LocalDate(try date.plainValue("The start date")) else {
            throw UnsupportedFormat("The start date isn't a complete date.")
        }
        return date
    }

    private static func triggers(of timing: TimingRepeat) throws(UnsupportedFormat) -> [Trigger] {
        let parts = [SchedulerFormat.Part.task, SchedulerFormat.Part.days]
        var triggers: [Trigger] = []
        for trigger in timing.extensions(named: SchedulerFormat.Extension.trigger) {
            guard trigger.value == nil, trigger.id == nil, let urls = trigger.extension?.map(\.url), urls == parts || urls == parts.reversed(),
                  let task = try trigger.onlyExtension(SchedulerFormat.Part.task), case .identifier(let identifier) = task.value,
                  let days = try trigger.onlyExtension(SchedulerFormat.Part.days), case .unsignedInt(let number) = days.value,
                  [task, days].allSatisfy({ $0.extension == nil && $0.id == nil }), let task = TaskIdentifier(identifier),
                  // Anything else can mean something that this release doesn't know.
                  task.fhirIdentifier == identifier else {
                throw UnsupportedFormat("A trigger is something other than another task and a number of days.")
            }
            try task.checkCharacters()
            guard !triggers.contains(where: { $0.task == task }) else {
                throw UnsupportedFormat("The schedule names the same task twice.")
            }
            triggers.append(Trigger(task: task, days: Int64(try number.plainValue("The number of days").integer)))
        }
        return triggers
    }

    private static func dayOfMonth(of timing: TimingRepeat) throws(UnsupportedFormat) -> Int? {
        guard let dayOfMonth = try timing.onlyExtension(SchedulerFormat.Extension.dayOfMonth) else {
            return nil
        }
        guard case .positiveInt(let day) = dayOfMonth.value, dayOfMonth.extension == nil, dayOfMonth.id == nil,
              case let day = Int(try day.plainValue("The day of the month").integer), (1...31).contains(day) else {
            throw UnsupportedFormat("The day of the month isn't a number from 1 to 31.")
        }
        return day
    }

    private static func weekdays(of timing: TimingRepeat) throws(UnsupportedFormat) -> Set<Locale.Weekday> {
        var weekdays: Set<Locale.Weekday> = []
        for weekday in timing.dayOfWeek ?? [] {
            guard weekdays.insert(Locale.Weekday(try weekday.plainValue("A day of the week"))).inserted else {
                throw UnsupportedFormat("A day of the week appears twice.")
            }
        }
        return weekdays
    }

    private static func rhythm(of timing: TimingRepeat, numberOfTimes: Int) throws(UnsupportedFormat) -> TaskSchedule.Rhythm {
        let weekdays = try weekdays(of: timing)
        let dayOfMonth = try dayOfMonth(of: timing)
        if let count = timing.count {
            guard try count.plainValue("The count").integer == 1, timing.frequency == nil, timing.period == nil, timing.periodUnit == nil,
                  weekdays.isEmpty, dayOfMonth == nil, numberOfTimes == 1 else {
                throw UnsupportedFormat("A count is only supported for tasks that are due once.")
            }
            return .once
        }
        let interval = try interval(of: timing)
        guard let unit = try timing.periodUnit?.plainValue("The unit of the period").string,
              let frequency = try timing.frequency?.plainValue("The frequency").integer else {
            throw UnsupportedFormat("The schedule has no unit or no frequency.")
        }
        guard weekdays.isEmpty || unit == "wk", dayOfMonth == nil || unit == "mo" else {
            throw UnsupportedFormat("The schedule names days that don't fit its unit.")
        }
        guard Int(frequency) == max(weekdays.count, 1) * numberOfTimes else {
            throw UnsupportedFormat("The frequency doesn't match the number of days and times.")
        }
        return switch unit {
        case "d": .daily(every: interval)
        case "wk": .weekly(every: interval, weekdays: weekdays)
        case "mo": .monthly(every: interval, day: dayOfMonth)
        case "a": .yearly(every: interval)
        default: throw UnsupportedFormat("The unit '\(unit)' isn't supported.")
        }
    }

    private static func interval(of timing: TimingRepeat) throws(UnsupportedFormat) -> Int {
        guard let period = try timing.period?.plainValue("The period").decimal, period >= 1, period <= Decimal(TaskSchedule.largestInterval),
              case let interval = (period as NSDecimalNumber).intValue, Decimal(interval) == period else {
            throw UnsupportedFormat("The period isn't a positive whole number.")
        }
        return interval
    }
}


// MARK: Writing

@available(iOS 18, macOS 15, watchOS 11, *)
extension Timing {
    init(_ schedule: StoredSchedule) {
        let numberOfTimes = max(schedule.times.count, 1)
        var timing = TimingRepeat(
            bounds: .period(Period(
                end: schedule.period.lastDay.map { FHIRPrimitive(DateTime(date: FHIRDate($0))) },
                start: FHIRPrimitive(DateTime(date: FHIRDate(schedule.period.firstDay)))
            )),
            timeOfDay: schedule.times.isEmpty ? nil : schedule.times.map { FHIRPrimitive(FHIRTime($0)) }
        )
        if let date = schedule.statedStartDate {
            timing.append(Extension(url: SchedulerFormat.Extension.start, value: .date(FHIRPrimitive(FHIRDate(date)))), to: \.extension)
        }
        for trigger in schedule.triggers {
            let parts = [
                Extension(url: SchedulerFormat.Part.task, value: .identifier(trigger.task.fhirIdentifier)),
                Extension(url: SchedulerFormat.Part.days, value: .unsignedInt(FHIRPrimitive(FHIRUnsignedInteger(Int32(clamping: trigger.days)))))
            ]
            timing.append(Extension(extension: parts, url: SchedulerFormat.Extension.trigger), to: \.extension)
        }
        if let duration = schedule.duration {
            let (value, unit) = duration.fhirValue
            timing.duration = FHIRPrimitive(FHIRDecimal(value))
            timing.durationUnit = FHIRPrimitive(FHIRString(unit))
        }
        func repeats(every interval: Int, _ unit: String, daysPerPeriod: Int = 1) {
            timing.frequency = FHIRPrimitive(FHIRPositiveInteger(Int32(clamping: daysPerPeriod * numberOfTimes)))
            timing.period = FHIRPrimitive(FHIRDecimal(Decimal(interval)))
            timing.periodUnit = FHIRPrimitive(FHIRString(unit))
        }
        switch schedule.rhythm {
        case .once:
            timing.count = FHIRPrimitive(1)
        case .daily(let interval):
            repeats(every: interval, "d")
        case let .weekly(interval, weekdays):
            repeats(every: interval, "wk", daysPerPeriod: max(weekdays.count, 1))
            if !weekdays.isEmpty {
                timing.dayOfWeek = Locale.Weekday.mondayFirst.filter(weekdays.contains).map { FHIRPrimitive($0.fhirCode) }
            }
        case let .monthly(interval, day):
            repeats(every: interval, "mo")
            if let day {
                let value = FHIRPrimitive(FHIRPositiveInteger(Int32(clamping: day)))
                timing.append(Extension(url: SchedulerFormat.Extension.dayOfMonth, value: .positiveInt(value)), to: \.extension)
            }
        case .yearly(let interval):
            repeats(every: interval, "a")
        }
        self.init(repeat: timing)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRDate {
    init(_ date: LocalDate) {
        self.init(year: date.year, month: UInt8(date.month), day: UInt8(date.day))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRTime {
    /// Creates a FHIR time from its text. When FHIRModels has to write the text itself, it uses the digits of the device's region.
    init(_ time: LocalTime) {
        self.init(stringLiteral: time.description)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Locale.Weekday {
    fileprivate var fhirCode: DaysOfWeek {
        switch self {
        case .monday: .mon
        case .tuesday: .tue
        case .wednesday: .wed
        case .thursday: .thu
        case .friday: .fri
        case .saturday: .sat
        case .sunday: .sun
        @unknown default: .mon
        }
    }

    fileprivate init(_ code: DaysOfWeek) {
        self = switch code {
        case .mon: .monday
        case .tue: .tuesday
        case .wed: .wednesday
        case .thu: .thursday
        case .fri: .friday
        case .sat: .saturday
        case .sun: .sunday
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Swift.Duration {
    private static let secondsPerUnit: [(unit: String, seconds: Decimal)] = [("h", 3600), ("min", 60), ("s", 1)]
    private static let attosecondsPerSecond = Decimal(sign: .plus, exponent: 18, significand: 1)

    /// The duration in the largest unit in which it is a whole number, or else in seconds.
    fileprivate var fhirValue: (value: Decimal, unit: String) {
        let seconds = Decimal(components.seconds) + Decimal(components.attoseconds) / Self.attosecondsPerSecond
        for (unit, secondsPerUnit) in Self.secondsPerUnit where components.attoseconds == 0 {
            if components.seconds.isMultiple(of: (secondsPerUnit as NSDecimalNumber).int64Value) {
                return (seconds / secondsPerUnit, unit)
            }
        }
        return (seconds, "s")
    }

    fileprivate init?(value: Decimal, fhirUnit unit: String) {
        guard let secondsPerUnit = Self.secondsPerUnit.first(where: { $0.unit == unit })?.seconds else {
            return nil
        }
        let seconds = value * secondsPerUnit
        let wholeSeconds = seconds.roundedDown
        // Only whole numbers can be converted to integers. `Decimal` returns arbitrary ones for others.
        let attoseconds = ((seconds - wholeSeconds) * Self.attosecondsPerSecond).roundedDown
        guard !seconds.isNaN, abs(wholeSeconds) < Decimal(Int32.max) else {
            return nil
        }
        self.init(
            secondsComponent: (wholeSeconds as NSDecimalNumber).int64Value,
            attosecondsComponent: (attoseconds as NSDecimalNumber).int64Value
        )
    }
}
