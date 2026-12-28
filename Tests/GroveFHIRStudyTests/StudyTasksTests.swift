//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRScheduler
@testable import GroveFHIRStudy
import GroveLocalization
@testable import GroveStudyDefinition
import Testing


@Suite
struct StudyTasksTests {
    private typealias Definition = StudyDefinition.ComponentSchedule.ScheduleDefinition

    /// The id of the task that a schedule has.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func taskID(_ schedule: Int, of component: Int, enrollment: Int = 1) -> String {
        "study.\(enrollment)." + [TestStudy.id, TestStudy.uuid(component), TestStudy.uuid(schedule)].map { $0.uuidString.lowercased() }.joined(separator: ".")
    }

    /// The tasks of a study with one component and one schedule for each definition.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func tasks(_ definitions: Definition..., joinedOn date: LocalDate = "2027-01-05", until end: LocalDate? = nil) throws -> StudyTasks {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Title", nil)])
        for (index, definition) in definitions.enumerated() {
            study.addSchedule(100 + index, of: 1, definition)
        }
        return try tasks(of: study, for: StudyParticipation(joinedOn: date, until: end))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func tasks(
        of study: TestStudy,
        for participation: StudyParticipation = StudyParticipation(joinedOn: "2027-01-05"),
        today: LocalDate = "2027-06-01"
    ) throws -> StudyTasks {
        try StudyTasks(of: study.bundle(), for: StudyTasks.Enrollment(of: participation), today: today)
    }

    // MARK: Identifiers and revision

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func identifiers() throws {
        var study = TestStudy()
        study.revision = 50
        try study.addArticle(1, ["en-US": ("Title", nil)])
        study.addSchedule(2, of: 1, .repeated(.daily(hour: 9)))
        study.addSchedule(3, of: 1, .once(.event(.enrollment)))
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        let tasks = try tasks(of: study, for: participation)
        #expect(tasks.definitions.map(\.id) == [
            "study.1.abcdef00-0000-4000-8000-0000000000ab.abcdef00-0000-4000-8000-000000000001.abcdef00-0000-4000-8000-000000000002",
            "study.1.abcdef00-0000-4000-8000-0000000000ab.abcdef00-0000-4000-8000-000000000001.abcdef00-0000-4000-8000-000000000003"
        ])
        #expect(tasks.definitions.map(\.component) == Array(repeating: "urn:uuid:abcdef00-0000-4000-8000-000000000001", count: 2))
        #expect(tasks.revision == 1_000_050)
        #expect(StudyTasks.set(of: TestStudy.id) == "https://grovealliance.org/fhir/study/task-sets/abcdef00-0000-4000-8000-0000000000ab")
        #expect(tasks.newIDs == [
            "studyComponentTask.ABCDEF00-0000-4000-8000-0000000000AB.ABCDEF00-0000-4000-8000-000000000001.ABCDEF00-0000-4000-8000-000000000002":
                tasks.definitions[0].id,
            "studyComponentTask.ABCDEF00-0000-4000-8000-0000000000AB.ABCDEF00-0000-4000-8000-000000000001.ABCDEF00-0000-4000-8000-000000000003":
                tasks.definitions[1].id
        ])

        participation.rejoin(on: "2027-05-01", .startOver)
        #expect(try self.tasks(of: study, for: participation).definitions[0].id.hasPrefix("study.2.abcdef00"))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func readingAnIdentifier() throws {
        let value = "study.3.abcdef00-0000-4000-8000-0000000000ab.abcdef00-0000-4000-8000-000000000001.abcdef00-0000-4000-8000-000000000002"
        let id = try #require(StudyTaskID(TaskIdentifier(system: "https://example.org", value: value)))
        #expect(id.enrollment == 3)
        #expect(id.study == TestStudy.id)
        #expect(id.component == TestStudy.uuid(1))
        #expect(id.schedule == TestStudy.uuid(2))
        for invalid in ["bp", value.uppercased(), value + ".1", value.replacing("study.3", with: "study.03"), value.replacing("study.3", with: "study.0")] {
            #expect(StudyTaskID(TaskIdentifier(system: "https://example.org", value: invalid)) == nil, "\(invalid)")
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func largestRevision() throws {
        var study = TestStudy()
        study.revision = 999_999
        #expect(try tasks(of: study).revision == 1_999_999)
        study.revision = 1_000_000
        #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
            try tasks(of: study)
        }
    }

    // MARK: Schedules

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func repeatingSchedules() throws {
        let tasks = try tasks(
            .repeated(.daily(interval: 2, hour: 9, minute: 30, second: 1), offset: DateComponents(day: 4)),
            .repeated(.weekly(interval: 2, weekday: .friday, hour: 6)),
            .repeated(.weekly(weekday: nil, hour: 6), offset: DateComponents(day: 1)),
            .repeated(.monthly(interval: 3, day: 15, hour: 9)),
            .repeated(.monthly(day: nil, hour: 9), offset: DateComponents(day: -5))
        )
        #expect(tasks.definitions.map(\.schedule) == [
            .daily(every: 2, at: "09:30:01", starting: .on("2027-01-09")),
            .weekly(every: 2, on: .friday, at: "06:00", starting: .on("2027-01-05")),
            .weekly(at: "06:00", starting: .on("2027-01-06")),
            .monthly(every: 3, onDay: 15, at: "09:00", starting: .on("2027-01-05")),
            .monthly(at: "09:00", starting: .on("2026-12-31"))
        ])
        #expect(tasks.omissions.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func schedulesThatAreDueOnce() throws {
        let tasks = try tasks(
            .once(.event(.enrollment)),
            .once(.event(.activation, offsetInDays: 6, time: .init(hour: 6))),
            .once(.date(DateComponents(year: 2027, month: 3, day: 1))),
            // A time zone doesn't matter.
            .once(.date(DateComponents(timeZone: TimeZone(identifier: "Asia/Tokyo"), year: 2027, month: 3, day: 1, hour: 20, minute: 15)))
        )
        #expect(tasks.definitions.map(\.schedule) == [
            .once(on: "2027-01-05"),
            .once(on: "2027-01-11", at: "06:00"),
            .once(on: "2027-03-01"),
            .once(on: "2027-03-01", at: "20:15")
        ])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        ("2027-01-31", DateComponents(month: 1, day: 3), "2027-03-03"),
        ("2028-01-31", DateComponents(month: 1), "2028-02-29"),
        // Years and months are one number. Adding the year first would give 28 March.
        ("2028-02-29", DateComponents(year: 1, month: 1), "2029-03-29"),
        ("2027-03-31", DateComponents(month: -1, day: -1), "2027-02-27"),
        ("2027-01-31", DateComponents(day: 1, weekOfYear: 2), "2027-02-15")
    ])
    func offsets(start: String, offset: DateComponents, expected: String) throws {
        let tasks = try tasks(.repeated(.daily(hour: 9), offset: offset), joinedOn: #require(LocalDate(start)))
        #expect(tasks.definitions.first?.schedule.start == .on(try #require(LocalDate(expected))))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resumingKeepsTheFirstDay() throws {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Title", nil)])
        study.addSchedule(2, of: 1, .repeated(.weekly(interval: 2, weekday: nil, hour: 6)))
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        participation.leave(on: "2027-02-01")
        participation.rejoin(on: "2027-05-01", .resume)
        #expect(try tasks(of: study, for: participation).definitions.map(\.schedule.start) == [.on("2027-01-05")])
        participation.rejoin(on: "2027-05-20", .startOver)
        #expect(try tasks(of: study, for: participation).definitions.map(\.schedule.start) == [.on("2027-05-20")])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func knownEnd() throws {
        let tasks = try tasks(
            .repeated(.daily(hour: 9)),
            .once(.event(.enrollment, offsetInDays: 8)),
            .once(.event(.enrollment, offsetInDays: 9)),
            .once(.event(.enrollment, offsetInDays: 10)),
            until: "2027-01-14"
        )
        #expect(tasks.definitions.map(\.schedule) == [.daily(at: "09:00", starting: .on("2027-01-05"), ending: .on("2027-01-13")), .once(on: "2027-01-13")])
        #expect(tasks.omissions == [TestStudy.uuid(102): .isAfterEnd, TestStudy.uuid(103): .isAfterEnd])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUps() throws {
        var study = TestStudy()
        for number in 1...3 {
            try study.addArticle(number, ["en-US": ("Title", nil)])
        }
        func after(_ component: Int, days: Int = 0, time: StudyDefinition.ComponentSchedule.Time? = nil) -> Definition {
            .once(.event(.completedTask(componentId: TestStudy.uuid(component)), offsetInDays: days, time: time))
        }
        study.addSchedule(10, of: 1, .once(.event(.enrollment)))
        study.addSchedule(11, of: 1, after(1, days: 5, time: .noon))
        // It would be due again right away, so it only follows the others.
        study.addSchedule(12, of: 1, after(1))
        // The first one with an id counts.
        study.addSchedule(10, of: 2, .repeated(.daily(hour: 9)))
        study.addSchedule(20, of: 2, after(1, days: 1))
        // Nothing starts these two.
        study.addSchedule(21, of: 2, after(9, days: 1))
        study.addSchedule(30, of: 3, after(3, days: 1))
        study.addSchedule(31, of: 1, after(2, days: -1))
        let tasks = try tasks(of: study)
        func start(_ schedules: [Int], days: Int) -> TaskSchedule.Start {
            .after(schedules.map { TaskSchedule.Trigger(task: Self.taskID($0, of: 1), days: days) })
        }
        #expect(tasks.definitions.map(\.id) == [Self.taskID(10, of: 1), Self.taskID(11, of: 1), Self.taskID(12, of: 1), Self.taskID(20, of: 2)])
        #expect(tasks.definitions.dropFirst().map(\.schedule) == [
            .once(at: "12:00", starting: start([10, 11, 12, 31], days: 5)),
            .once(starting: start([10, 11, 31], days: 0)),
            .once(starting: start([10, 11, 12, 31], days: 1))
        ])
        #expect(tasks.omissions[TestStudy.uuid(21)] == .hasNoTrigger)
        #expect(tasks.omissions[TestStudy.uuid(30)] == .hasNoTrigger)
        guard case .isInvalid(let reason) = tasks.omissions[TestStudy.uuid(31)] else {
            Issue.record("A negative number of days isn't possible.")
            return
        }
        #expect(reason.hasSuffix("A task can't start -1 days after another one."))
        #expect(tasks.newIDs.count == 4)
    }

    /// Whether the user leaves doesn't change what a task follows, because that would be another definition.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpsEndWhenTheUserLeaves() throws {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Title", nil)])
        study.addSchedule(10, of: 1, .once(.event(.enrollment, offsetInDays: 30)))
        study.addSchedule(11, of: 1, .once(.event(.completedTask(componentId: TestStudy.uuid(1)), offsetInDays: 5)))
        let participation = StudyParticipation(joinedOn: "2027-01-05")
        var leaving = participation
        leaving.leave(on: "2027-01-10")
        let before = try StudyTasks(of: try study.bundle(), for: StudyTasks.Enrollment(of: participation), today: "2027-01-06").definitions
        let after = try StudyTasks(of: try study.bundle(), for: StudyTasks.Enrollment(of: leaving), today: "2027-01-06")
        #expect(after.omissions == [TestStudy.uuid(10): .isAfterEnd])
        #expect(before.map(\.schedule.end) == [.never, .never])
        #expect(after.definitions.map(\.schedule.end) == [.on("2027-01-09")])
        #expect(after.definitions.map(\.schedule.start) == [before[1].schedule.start])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func oneInvalidScheduleDoesNotAffectTheOthers() throws {
        let tasks = try tasks(
            .repeated(.daily(interval: 0, hour: 9)),
            .repeated(.daily(hour: 24)),
            .repeated(.monthly(day: 32, hour: 9)),
            .repeated(.daily(hour: 9), offset: DateComponents(hour: 12)),
            .repeated(.daily(hour: 9), offset: DateComponents(year: 8000)),
            .repeated(.daily(hour: 9), offset: DateComponents(day: -800_000)),
            .repeated(.daily(hour: 9), offset: DateComponents(month: 2_000_000_000)),
            .once(.event(.enrollment, offsetInDays: 10_000_000)),
            .once(.date(DateComponents(year: 2027, month: 2, day: 30))),
            .once(.date(DateComponents(year: 2027, month: 2))),
            .once(.event(.studyEnd)),
            .once(.event(.unenrollment)),
            .once(.event(.enrollment, time: .init(hour: 24))),
            .repeated(.daily(hour: 10))
        )
        #expect(tasks.definitions.map(\.schedule) == [.daily(at: "10:00", starting: .on("2027-01-05"))])
        #expect(tasks.omissions.count == 13)
        #expect(tasks.omissions.values.count { $0 == .unsupportedEvent } == 2)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func schedulesWithTheSameID() throws {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Title", nil)])
        study.addSchedule(2, of: 1, .repeated(.daily(hour: 9)))
        study.addSchedule(2, of: 1, .repeated(.daily(hour: 10)))
        let tasks = try tasks(of: study)
        #expect(tasks.definitions.map(\.schedule.times) == [["09:00"]])
        #expect(tasks.omissions == [TestStudy.uuid(2): .isDuplicate])
    }

    /// If a device can't register the tasks on the day on which the user joined, they still have to see what was due then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func firstDay() throws {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Title", nil)])
        study.addSchedule(2, of: 1, .once(.event(.enrollment)))
        #expect(try tasks(of: study, today: "2027-01-05").definitions.map(\.firstDay) == ["2027-01-05"])
        #expect(try tasks(of: study, today: "2027-01-11").definitions.map(\.firstDay) == ["2027-01-05"])
        #expect(try tasks(of: study, today: "2027-01-12").definitions.map(\.firstDay) == [nil])

        // After a break, the days on which the user didn't take part aren't missed.
        var participation = StudyParticipation(joinedOn: "2027-01-05")
        participation.leave(on: "2027-01-06")
        participation.rejoin(on: "2027-01-08", .resume)
        #expect(try tasks(of: study, for: participation, today: "2027-01-08").definitions.map(\.firstDay) == [nil])
        participation.rejoin(on: "2027-01-09", .startOver)
        #expect(try tasks(of: study, for: participation, today: "2027-01-10").definitions.map(\.firstDay) == ["2027-01-09"])
    }

    // MARK: Other properties

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func categoriesPoliciesAndReminders() throws {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Article", "Read it")])
        try study.addQuestionnaire(2, ["en-US": ("Questionnaire", "Answer it")])
        let activeTask = StudyDefinition.CustomActiveTaskComponent.ActiveTask(identifier: "org.example.ecg", title: [.enUS: "ECG"], subtitle: [.enUS: "Record it"])
        study.components += [
            .customActiveTask(.init(id: TestStudy.uuid(3), activeTask: activeTask)),
            .healthDataCollection(.init(id: TestStudy.uuid(4), sampleTypes: [], optionalSampleTypes: [], historicalDataCollection: .disabled))
        ]
        study.addSchedule(10, of: 1, .repeated(.daily(hour: 9)), completionPolicy: .sameDay)
        study.addSchedule(20, of: 2, .repeated(.daily(hour: 9)), completionPolicy: .duringEvent, notifications: .enabled(thread: .task))
        study.addSchedule(
            30,
            of: 3,
            .repeated(.daily(hour: 9)),
            completionPolicy: .sameDayAfterStart,
            notifications: .enabled(thread: .task, time: .init(hour: 8, minute: 30))
        )
        study.addSchedule(40, of: 4, .repeated(.daily(hour: 9)))
        let tasks = try tasks(of: study)
        #expect(tasks.definitions.map(\.title.text) == ["Article", "Questionnaire", "ECG"])
        #expect(tasks.definitions.map(\.instructions?.text) == ["Read it", "Answer it", "Record it"])
        #expect(tasks.definitions.map(\.category) == [.article, .questionnaire, .activeTask(activeTask)])
        #expect(tasks.definitions.map(\.completionPolicy) == [.sameDay, .during, .sameDayAfterStart])
        #expect(tasks.definitions.map(\.reminder) == [nil, .atStart, .at("08:30")])
        #expect(tasks.omissions == [TestStudy.uuid(40): .hasNoComponent])
    }

    // MARK: Texts

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func textsInAllLanguages() throws {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Welcome", "Start here"), "de-DE": ("Willkommen", "Hier beginnen"), "es-US": ("Welcome", "Empieza aquí")])
        try study.addQuestionnaire(2, ["en-GB": ("GAD-7", "About your worries"), "de-DE": ("GAD-7", "Über deine Sorgen")])
        study.addSchedule(10, of: 1, .repeated(.daily(hour: 9)))
        study.addSchedule(20, of: 2, .repeated(.daily(hour: 9)))
        let tasks = try tasks(of: study).definitions
        #expect(tasks[0].title == TaskDefinition.Text("Welcome", language: "en-US", translations: ["de-DE": "Willkommen", "es-US": "Welcome"]))
        #expect(tasks[0].instructions == TaskDefinition.Text(
            "Start here",
            language: "en-US",
            translations: ["de-DE": "Hier beginnen", "es-US": "Empieza aquí"]
        ))
        // The title and the instructions have the same language, also if the title isn't translated. The bundle doesn't keep translations of a questionnaire
        // that are the same as the text.
        #expect(tasks[1].title == TaskDefinition.Text("GAD-7", language: "en-GB"))
        #expect(tasks[1].instructions == TaskDefinition.Text("About your worries", language: "en-GB", translations: ["de-DE": "Über deine Sorgen"]))
    }

    /// Swift itself writes some of these languages differently.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func languagesWithAScript() throws {
        var study = TestStudy()
        let titles = ["en-US": "Welcome", "zh-TW": "歡迎", "zh-HK": "歡迎你", "zh-Hans-HK": "欢迎", "zh-CN": "欢迎你", "sr-Latn-RS": "Dobrodošli"]
        try study.addArticle(1, titles.mapValues { ($0, nil) })
        try study.addQuestionnaire(2, titles.mapValues { ($0, nil) })
        var title = LocalizationsDictionary<String>()
        for (language, text) in titles {
            title[try #require(LocalizationKey(language))] = text
        }
        study.components.append(.customActiveTask(.init(id: TestStudy.uuid(3), activeTask: .init(identifier: "test", title: title))))
        for number in 1...3 {
            study.addSchedule(number * 10, of: number, .repeated(.daily(hour: 9)))
        }
        let expected = TaskDefinition.Text("Welcome", language: "en-US", translations: titles.filter { $0.key != "en-US" })
        #expect(try tasks(of: study).definitions.map(\.title) == [expected, expected, expected])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missingTexts() throws {
        var study = TestStudy()
        // Without US English, the first language in alphabetical order that has a title counts.
        try study.addArticle(1, ["fr-FR": ("Bienvenue", ""), "es-ES": ("Bienvenido", " \t"), "de-DE": ("", "Hier beginnen")])
        try study.addArticle(2, ["en-US": ("Title", nil), "es-US": ("Título", "Solo en español")])
        try study.addArticle(3, ["en-US": (nil, "Without a title")])
        // Platforms don't agree on what else is a space.
        try study.addArticle(4, ["en-US": ("  Spaces around it ", "\t\u{A0}and here\u{A0}  ")])
        for number in 1...4 {
            study.addSchedule(number * 10, of: number, .repeated(.daily(hour: 9)))
        }
        let tasks = try tasks(of: study)
        #expect(tasks.definitions.map(\.title) == [
            TaskDefinition.Text("Bienvenido", language: "es-ES", translations: ["fr-FR": "Bienvenue"]),
            TaskDefinition.Text("Title", language: "en-US", translations: ["es-US": "Título"]),
            TaskDefinition.Text("Spaces around it", language: "en-US")
        ])
        #expect(tasks.definitions.map(\.instructions) == [nil, nil, TaskDefinition.Text("\u{A0}and here\u{A0}", language: "en-US")])
        #expect(tasks.omissions == [TestStudy.uuid(30): .hasNoTitle])
    }

    #if canImport(Darwin)
    /// The number is written in each language, whatever the language of the device is.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func titlesOfWalkingTests() throws {
        var study = TestStudy()
        study.components = [
            .timedWalkingTest(.init(id: TestStudy.uuid(1), test: .sixMinuteWalkTest)),
            .timedWalkingTest(.init(id: TestStudy.uuid(2), test: .twelveMinuteRunTest)),
            .timedWalkingTest(.init(id: TestStudy.uuid(3), test: .init(duration: .seconds(150), kind: .walking)))
        ]
        for number in 1...3 {
            study.addSchedule(number * 10, of: number, .repeated(.daily(hour: 9)))
        }
        let tasks = try tasks(of: study).definitions
        #expect(tasks.map(\.title) == [
            TaskDefinition.Text("Six-Minute Walk Test", language: "en", translations: ["es": "Prueba de la marcha de Seis minutos"]),
            TaskDefinition.Text("12-Minute Run Test", language: "en", translations: ["es": "Prueba de carrera de 12 minutos"]),
            TaskDefinition.Text("2.5-Minute Walk Test", language: "en", translations: ["es": "Prueba de la marcha de 2,5 minutos"])
        ])
        #expect(tasks.map(\.category) == [.walkingTest, .runningTest, .walkingTest])
        for test in [TimedWalkingTestConfiguration.sixMinuteWalkTest] {
            for locale in ["en_US", "es_ES", "de_DE"] {
                #expect(TaskDefinition.Text(localized: test.displayTitle(in: Locale(identifier: locale))) == tasks[0].title)
            }
            #expect(String(localized: test.displayTitle(in: Locale(identifier: "es_ES"))) == "Prueba de la marcha de Seis minutos")
        }
    }
    #endif

    /// The task would end on all devices if this one left it out.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: ["article/Article1+en-US.md", "questionnaire/Questionnaire2+en-US.json"], [true, false])
    func fileThatCannotBeRead(path: String, isMissing: Bool) throws {
        var study = TestStudy()
        try study.addArticle(1, ["en-US": ("Title", nil)])
        try study.addQuestionnaire(2, ["en-US": ("Title", nil)])
        study.addSchedule(10, of: 1, .repeated(.daily(hour: 9)))
        study.addSchedule(20, of: 2, .repeated(.daily(hour: 9)))
        let bundle = try study.bundle()
        let url = bundle.bundleUrl.appending(path: path)
        if isMissing {
            try FileManager.default.removeItem(at: url)
        } else {
            // This is neither UTF-8 nor JSON.
            try Data([0xFF, 0xFE, 0x00]).write(to: url)
        }
        #expect(throws: (any Error).self) {
            try StudyTasks(of: bundle, for: StudyTasks.Enrollment(of: StudyParticipation(joinedOn: "2027-01-05")), today: "2027-01-05")
        }
    }
}
