//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
import Testing


/// Tests "Texts and translations" in `docs/fhir-scheduler/behavior.md`.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CatalogTextTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private typealias Text = TaskDefinition.Text

    private static let set = "https://example.org/my-app/tasks/task-sets/main"
    private static let english = "Measure your blood pressure"

    /// The app on one device. A later release of the app is another one with the same backend.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func makeScheduler(_ backend: any FHIRScheduler.Backend, today: LocalDate = "2027-01-05") async throws -> FHIRScheduler {
        let now = try Date("\(today)T12:00:00Z", strategy: .iso8601)
        let environment = FHIRScheduler.Environment(now: { now }, timeZone: { .gmt }, connectionTimeout: .milliseconds(50))
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", environment: environment)
        try await scheduler.connect(to: backend)
        return scheduler
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func task(_ title: Text, instructions: Text? = nil, _ schedule: TaskSchedule = .daily()) -> TaskDefinition {
        TaskDefinition(id: "bp", title: title, instructions: instructions, schedule: schedule, completionPolicy: .anytime)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func catalog(german: String) throws -> StringCatalog {
        try StringCatalog(["en": [:], "de": [english: german]])
    }

    // MARK: Reading a catalog

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func allLanguagesAreRead() throws {
        let catalog = try StringCatalog([
            "en": ["KEY": "A title", "Empty": "Empty"],
            "de": ["KEY": "Ein Titel", Self.english: "Blutdruck messen", "Empty": ""],
            "pt-BR": [Self.english: "Meça sua pressão"],
            "zh-Hans": [Self.english: "测量血压"],
            "en_GB": ["KEY": "A British title"],
            "Base": ["KEY": "Base"]
        ])
        // Without a translation, there isn't one. It isn't the key or the text in another language.
        let expected = Text(Self.english, language: "en", translations: ["de": "Blutdruck messen", "pt-BR": "Meça sua pressão", "zh-Hans": "测量血压"])
        #expect(catalog.text("Measure your blood pressure") == expected)
        #expect(catalog.text("KEY") == Text("A title", language: "en", translations: ["de": "Ein Titel", "en-GB": "A British title"]))
        #expect(catalog.text("Only in the code") == Text("Only in the code", language: "en"))
        #expect(catalog.text("Empty") == Text("Empty", language: "en"))
        for (languages, text) in [(["de-AT"], "Blutdruck messen"), (["fr", "zh-Hans-SG"], "测量血压"), (["fr"], Self.english)] {
            #expect(catalog.text("Measure your blood pressure").localized(for: languages) == text)
        }
    }

    /// The texts are the same on all devices, so they are written for a language and not for the region of a device.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func valuesAreFormattedForTheLanguage() throws {
        let catalog = try StringCatalog(["en": ["Walk %lld steps": "Walk %lld steps"], "de": ["Walk %lld steps": "%lld Schritte gehen"]])
        #expect(catalog.text("Walk \(12_345) steps") == Text("Walk 12,345 steps", language: "en", translations: ["de": "12.345 Schritte gehen"]))
    }

    /// Every language has its own rules. In Polish, 22 has the same form as 3, but 5 has another one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        (1, "Walk for 1 minute", "1 Minute gehen", "1 minuta marszu"),
        (3, "Walk for 3 minutes", "3 Minuten gehen", "3 minuty marszu"),
        (5, "Walk for 5 minutes", "5 Minuten gehen", "5 minut marszu"),
        (22, "Walk for 22 minutes", "22 Minuten gehen", "22 minuty marszu")
    ])
    func pluralForms(minutes: Int, english: String, german: String, polish: String) throws {
        let key = "Walk for %lld minutes"
        let catalog = try StringCatalog(["fr": ["Other": "Autre"]], plurals: [
            "en": [key: ["one": "Walk for %lld minute", "other": key]],
            "de": [key: ["one": "%lld Minute gehen", "other": "%lld Minuten gehen"]],
            "pl": [key: ["one": "%lld minuta marszu", "few": "%lld minuty marszu", "many": "%lld minut marszu", "other": "%lld minuty marszu"]]
        ])
        #expect(catalog.text("Walk for \(minutes) minutes") == Text(english, language: "en", translations: ["de": german, "pl": polish]))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func otherCatalogsAndLanguages() throws {
        let catalog = try StringCatalog(["de": ["KEY": "Ein Titel"], "en": ["KEY": "A title"]], table: "Tasks", developmentLanguage: "de")
        #expect(catalog.text("KEY", table: "Tasks") == Text("Ein Titel", language: "de", translations: ["en": "A title"]))
        #expect(catalog.text("KEY") == Text("KEY", language: "de"))
        let unknown = try StringCatalog(["de": ["KEY": "Ein Titel"]], developmentLanguage: nil)
        #expect(unknown.text("KEY").translations == ["de": "Ein Titel"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func textsAreComparedWithoutTheirOrigin() throws {
        let text = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        let same = Text(Self.english, language: "en", translations: ["de": "Blutdruck messen"])
        #expect(text == same)
        #expect(text.hashValue == same.hashValue)
        #expect(text.isFromCatalog)
        #expect(!same.isFromCatalog)
    }

    // MARK: Changing a text

    /// A corrected translation shows up without a new revision, also for what the user did before. What is stored stays as it is.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newTextsDoNotNeedANewRevision() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let first = try await Self.makeScheduler(backend)
        let old = try Self.catalog(german: "Blutdruck mesen").text("Measure your blood pressure")
        try await first.register([Self.task(old, instructions: old)], as: .main, revision: 1)
        try await first.complete(try #require(first.occurrences(on: "2027-01-05").first))
        first.disconnect()

        let second = try await Self.makeScheduler(backend, today: "2027-01-06")
        #expect(second.occurrences(on: "2027-01-06").map(\.title) == [old])
        let new = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        #expect(try await second.register([Self.task(new, instructions: new)], as: .main, revision: 1) == .done)
        #expect(second.issues.isEmpty)
        let occurrences = second.occurrences(in: "2027-01-05"..."2027-01-06")
        #expect(occurrences.map(\.state) == [.done, .open])
        #expect(occurrences.map(\.title) == [new, new])
        #expect(occurrences.map(\.instructions) == [new, new])
        #expect(occurrences.map(\.version?.title) == [old, old])
        #expect(try await backend.catchUp().serviceRequests.count == 1)
        // Another snapshot doesn't bring the old text back.
        try await second.complete(try #require(occurrences.last))
        #expect(second.occurrences(on: "2027-01-06").map(\.title) == [new])
    }

    /// With a new revision, the task gets a new version, and what the user did before keeps its text.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newRevisionStoresTheNewText() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let first = try await Self.makeScheduler(backend)
        let old = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        try await first.register([Self.task(old)], as: .main, revision: 1)
        first.disconnect()

        let second = try await Self.makeScheduler(backend, today: "2027-01-06")
        let new = try Self.catalog(german: "Zweimal messen").text("Measure your blood pressure")
        try await second.register([Self.task(new)], as: .main, revision: 2)
        let occurrences = second.occurrences(in: "2027-01-05"..."2027-01-06")
        #expect(occurrences.map(\.title) == [old, new])
        #expect(occurrences.map(\.version?.title) == [old, new])
    }

    /// Until the new version is stored, the old one applies. A completion points to it, so the user has to see its text.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(revision: 2, run: 1), (revision: 1, run: 2)])
    func newRevisionThatWaitsForTheServer(revision: Int, run: Int) async throws {
        let server = TestServer()
        let old = try Self.catalog(german: "Einmal messen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Zweimal messen").text("Measure your blood pressure")
        let first = await ManualServerBackend(server: server)
        let scheduler = try await Self.makeScheduler(first)
        try await scheduler.register([Self.task(old)], as: .main, revision: 1)
        try await scheduler.complete(try #require(scheduler.occurrences(on: "2027-01-05").first))
        await first.send()

        let second = await ManualServerBackend(server: server)
        let updated = try await Self.makeScheduler(second, today: "2027-01-06")
        await second.setOnline(false)
        #expect(try await updated.register([Self.task(new)], as: .main, revision: revision, run: run) == .waiting)
        #expect(updated.occurrences(in: "2027-01-05"..."2027-01-06").map(\.title) == [old, old])
        try await updated.complete(try #require(updated.occurrences(on: "2027-01-06").first))
        #expect(updated.occurrences(on: "2027-01-06").map(\.title) == [old])
    }

    /// The new revision still waits for the server, but the app doesn't use the text any more.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func removedTaskThatWaitsForTheServer() async throws {
        let backend = await ManualServerBackend(server: TestServer())
        let scheduler = try await Self.makeScheduler(backend)
        let old = try Self.catalog(german: "Blutdruck mesen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        try await scheduler.register([Self.task(old)], as: .main, revision: 1)
        await backend.send()
        try await scheduler.register([Self.task(new)], as: .main, revision: 1)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == [new])
        await backend.setOnline(false)
        #expect(try await scheduler.register([], as: .main, revision: 2) == .waiting)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == [old])
    }

    /// A version from an app that was out of date begins later, but it isn't the current one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func lateVersionDoesNotHideTheText() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let old = try Self.catalog(german: "Blutdruck mesen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        try await Self.makeScheduler(backend).register([Self.task(old)], as: .main, revision: 3)
        // An older app has written a version that begins three days later.
        let other = OnDeviceSchedulerBackend(persistence: .inMemory)
        try await Self.makeScheduler(other, today: "2027-01-08").register([Self.task("Late")], as: .main, revision: 2)
        let late = try #require(try await other.catchUp().serviceRequests.first)
        _ = try await backend.save([.create(late)])

        // The server can't be reached, so the late version isn't cleaned up yet.
        let state = SchedulerState(try await backend.catchUp())
        var shown = state
        let revision = FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: 3)
        shown.showCatalogTexts(of: [Self.task(new)], in: revision, system: "https://example.org/my-app/tasks")
        #expect(state.occurrences(in: "2027-01-07"..."2027-01-08").map(\.title) == [old, "Late"])
        #expect(shown.occurrences(in: "2027-01-07"..."2027-01-08").map(\.title) == [new, "Late"])
    }

    /// The task is over, so the app can't have registered it like this.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endedTasksKeepTheirText() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let old = try Self.catalog(german: "Einmal messen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Zweimal messen").text("Measure your blood pressure")
        let schedule = TaskSchedule.daily(ending: .on("2027-01-06"))
        try await Self.makeScheduler(backend).register([Self.task(old, schedule)], as: .main, revision: 1)
        let scheduler = try await Self.makeScheduler(backend, today: "2027-01-08")
        try await scheduler.end(.main, run: 1, on: "2027-01-08")
        try await scheduler.register([Self.task(new, schedule)], as: .main, revision: 1)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == [old])
    }

    /// The scheduler still reports every other change without a new revision, and shows what is stored then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func otherChangesNeedANewRevision() async throws {
        let old = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Messen").text("Measure your blood pressure")
        let changes = [
            Self.task(new, .daily(at: "09:00")),
            Self.task(new, instructions: new),
            Self.task("Measure"),
            Self.task(Text(Self.english, language: "en", translations: ["de": "Messen"]))
        ]
        for change in changes {
            let scheduler = try await Self.makeScheduler(OnDeviceSchedulerBackend(persistence: .inMemory))
            try await scheduler.register([Self.task(old)], as: .main, revision: 1)
            try await scheduler.register([change], as: .main, revision: 1)
            #expect(scheduler.issues == [.revisionNotIncreased(task: TaskIdentifier(system: scheduler.identifierSystem, value: "bp"), revision: 1)])
            #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == [old])
        }
    }

    /// The text that a newer app has stored belongs to what it has changed.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func olderAppShowsTheTextOfANewerOne() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let old = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Zweimal messen").text("Measure your blood pressure")
        let scheduler = try await Self.makeScheduler(backend)
        try await scheduler.register([Self.task(new)], as: .main, revision: 2)
        try await scheduler.register([Self.task(old)], as: .main, revision: 1)
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == [new])
        #expect(scheduler.issues.isEmpty)
    }

    /// Only what the app has registered last, for the current user and for this task set, matters.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func textsBelongToARegistration() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let old = try Self.catalog(german: "Blutdruck mesen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        let scheduler = try await Self.makeScheduler(backend)
        var titles: [Text] { scheduler.occurrences(on: "2027-01-05").map(\.title) }
        try await scheduler.register([Self.task(old)], as: .main, revision: 1)
        try await scheduler.register([Self.task(new)], as: .main, revision: 1)
        #expect(titles == [new])
        // The task can't move to another set, so the text from there doesn't count.
        try await scheduler.register([Self.task("Other")], as: .init("https://example.org/other"), revision: 1)
        #expect(titles == [new])
        try await scheduler.register([Self.task(old)], as: .init("https://example.org/other"), revision: 1)
        #expect(titles == [new])
        // The app doesn't use the catalog any more.
        try await scheduler.register([Self.task(Text(Self.english, language: "en", translations: ["de": "Blutdruck mesen"]))], as: .main, revision: 1)
        #expect(titles == [old])
        try await scheduler.register([Self.task(new)], as: .main, revision: 1)
        #expect(titles == [new])
        // The next user hasn't registered anything yet.
        try await scheduler.connect(to: backend)
        #expect(titles == [old])
    }

    /// The app can register its tasks before it knows the user, and while the server can't be reached.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func textsAreShownBeforeTheRegistrationIsDone() async throws {
        let old = try Self.catalog(german: "Blutdruck mesen").text("Measure your blood pressure")
        let new = try Self.catalog(german: "Blutdruck messen").text("Measure your blood pressure")
        let server = TestServer()
        let first = await ManualServerBackend(server: server)
        try await Self.makeScheduler(first).register([Self.task(old)], as: .main, revision: 1)
        await first.send()

        let scheduler = FHIRScheduler(
            identifierSystem: "https://example.org/my-app/tasks",
            environment: FHIRScheduler.Environment(connectionTimeout: .milliseconds(50))
        )
        #expect(try await scheduler.register([Self.task(new)], as: .main, revision: 1) == .waiting)
        try await scheduler.connect(to: await ManualServerBackend(server: server))
        #expect(scheduler.occurrences(on: "2027-01-05").map(\.title) == [new])
    }
}
