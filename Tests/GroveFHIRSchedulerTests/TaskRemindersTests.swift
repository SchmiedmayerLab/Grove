//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import Grove
@testable import GroveFHIRScheduler
import GroveNotifications
import Testing
import UserNotifications


@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TaskRemindersTests {
    private enum SlowResult: CaseIterable {
        case isPending
        case isDelivered
        case fails
    }

    /// Keeps the notifications instead of delivering them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private final class Center: ReminderCenter {
        let limit = 64
        var permission = ReminderPermission.granted
        var asked = 0
        var requests: [String: UNNotificationRequest] = [:]
        var visible: [String: UNNotificationContent] = [:]
        /// The identifiers of all notifications that were added.
        var added: [String] = []
        /// What happens to the next notification that is added, after the test has continued it.
        var slowResult: SlowResult?
        var adding: CheckedContinuation<Void, Never>?
        /// Whether the next removal takes until the test continues it.
        var isRemovalSlow = false
        var removing: CheckedContinuation<Void, Never>?
        /// How often the system is asked for time in the background at the moment.
        var numberOfBackgroundTimes = 0

        /// The titles and times of the pending notifications, in the order of their dates.
        var summary: [String] {
            requests.values.map { request in
                let date = (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents
                let time = String(format: "%02d-%02d %02d:%02d", date?.month ?? 0, date?.day ?? 0, date?.hour ?? 0, date?.minute ?? 0)
                return "\(time) \(request.content.title)"
            }
                .sorted()
        }

        func permission() async -> ReminderPermission {
            permission
        }

        func requestQuietPermission() async throws {
            asked += 1
            permission = .granted
        }

        func pending() async -> [UNNotificationRequest] {
            Array(requests.values)
        }

        func delivered() async -> [(id: String, content: UNNotificationContent)] {
            visible.map { ($0.key, $0.value) }
        }

        func add(_ request: UNNotificationRequest) async throws {
            if let slowResult {
                self.slowResult = nil
                await withCheckedContinuation { adding = $0 }
                switch slowResult {
                case .isPending:
                    break
                case .isDelivered:
                    visible[request.identifier] = request.content
                    return
                case .fails:
                    throw CancellationError()
                }
            }
            requests[request.identifier] = request
            added.append(request.identifier)
        }

        func removePending(_ ids: Set<String>) async {
            if isRemovalSlow, !ids.isEmpty {
                isRemovalSlow = false
                await withCheckedContinuation { removing = $0 }
            }
            requests = requests.filter { !ids.contains($0.key) }
        }

        func removeDelivered(_ ids: Set<String>) async {
            visible = visible.filter { !ids.contains($0.key) }
        }

        func beginBackgroundTime() -> @MainActor () -> Void {
            numberOfBackgroundTimes += 1
            return { self.numberOfBackgroundTimes -= 1 }
        }

        /// Delivers the next notification.
        func deliverNext() throws -> TaskOccurrence.ID {
            let request = try #require(requests.values.min { $0.identifier < $1.identifier })
            requests[request.identifier] = nil
            visible[request.identifier] = request.content
            return try #require(TaskOccurrence.ID(reminder: request.content))
        }
    }

    private actor QuietStandard: Standard, TaskRemindersConstraint {
        @MainActor
        func shouldRemind(of occurrence: TaskOccurrence) async -> Bool {
            occurrence.id.task.value != "muted"
        }

        @MainActor
        func prepareReminder(_ content: UNMutableNotificationContent, for occurrence: TaskOccurrence) {
            content.title += "!"
            content.userInfo = [:]
        }
    }

    /// Needs a while to decide, for example because it asks a server.
    private actor SlowStandard: Standard, TaskRemindersConstraint {
        /// All decisions that nobody has made yet, the oldest one first.
        @MainActor var decisions: [CheckedContinuation<Void, Never>] = []

        @MainActor var waiting: CheckedContinuation<Void, Never>? {
            decisions.last
        }

        @MainActor
        func shouldRemind(of occurrence: TaskOccurrence) async -> Bool {
            await withCheckedContinuation { decisions.append($0) }
            return true
        }
    }

    private actor LinkStandard: Standard, TaskRemindersConstraint {
        @MainActor var link = "one"

        @MainActor
        func prepareReminder(_ content: UNMutableNotificationContent, for occurrence: TaskOccurrence) {
            content.userInfo["link"] = link
        }
    }

    private static let set = "https://example.org/set"
    nonisolated private static let timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    private let center: AnyObject

    init() {
        if #available(iOS 18, macOS 15, watchOS 11, *) {
            center = Center()
        } else {
            center = NSNull()
        }
    }

    /// A scheduler on Monday, 4 January 2027, 8:00 in Berlin.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func makeScheduler(_ backend: (any FHIRScheduler.Backend)? = OnDeviceSchedulerBackend(persistence: .inMemory)) -> FHIRScheduler {
        let now = Date(timeIntervalSince1970: 1_799_046_000)
        return FHIRScheduler(
            identifierSystem: "https://example.org/tasks",
            backend: backend,
            environment: FHIRScheduler.Environment(now: { now }, timeZone: { Self.timeZone })
        )
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func task(_ id: String, title: TaskDefinition.Text = "Title", at time: LocalTime = "09:00", count: Int = 3) -> TaskDefinition {
        TaskDefinition(
            id: id,
            title: title,
            instructions: "Instructions",
            category: .questionnaire,
            schedule: .daily(at: time, ending: .after(occurrences: count)),
            completionPolicy: .anytime,
            reminder: .atStart
        )
    }

    /// A text from the string catalog can change although nothing has to be stored.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newTextFromTheStringCatalog() async throws {
        let center = Center()
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        scheduler.use(reminders)
        let catalogs = [try StringCatalog(["en": ["KEY": "Old"]]).text("KEY"), try StringCatalog(["en": ["KEY": "New"]]).text("KEY")]
        var definition = task("a", title: catalogs[0], count: 1)
        definition.instructions = nil
        try await scheduler.register([definition], as: Self.set, revision: 1)
        await reminders.update()
        #expect(center.summary == ["01-04 09:00 Old"])
        // The update that the change of the store has started must not hide a missing one.
        while center.numberOfBackgroundTimes > 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        definition.title = catalogs[1]
        try await scheduler.register([definition], as: Self.set, revision: 1)
        while center.summary != ["01-04 09:00 New"] {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The system can start the app in the background, where it doesn't register its tasks. The stored text can be older than the one in the reminders.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refreshKeepsTextsFromTheStringCatalog() async throws {
        let center = Center()
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        func start(registering title: TaskDefinition.Text?, link: String = "one") async throws {
            let scheduler = makeScheduler(nil)
            let reminders = TaskReminders()
            let standard = LinkStandard()
            standard.link = link
            reminders.start(for: scheduler, with: center, constraint: standard)
            try await scheduler.connect(to: backend)
            if let title {
                var definition = task("a", title: title, count: 2)
                definition.instructions = nil
                try await scheduler.register([definition], as: Self.set, revision: 1)
            }
            await reminders.update()
        }
        let (old, new) = (try StringCatalog(["en": ["KEY": "Old"]]).text("KEY"), try StringCatalog(["en": ["KEY": "New"]]).text("KEY"))
        try await start(registering: old)
        try await start(registering: new)
        #expect(center.summary == ["01-04 09:00 New", "01-05 09:00 New"])
        try await start(registering: nil)
        #expect(center.summary == ["01-04 09:00 New", "01-05 09:00 New"])
        // The app changes something else in the reminders.
        try await start(registering: nil, link: "two")
        #expect(center.summary == ["01-04 09:00 New", "01-05 09:00 New"])
        #expect(center.requests.values.allSatisfy { $0.content.userInfo["link"] as? String == "two" })
        // Another device has changed the task, so the reminders are for another version.
        let other = makeScheduler(backend)
        var definition = task("a", title: "Other", count: 2)
        definition.instructions = nil
        try await other.register([definition], as: Self.set, revision: 2)
        try await start(registering: nil)
        #expect(center.summary == ["01-04 09:00 Other", "01-05 09:00 Other"])
    }

    /// The app registers its tasks while an update with the stored texts is running.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registeringDuringAnUpdate() async throws {
        let center = Center()
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        func startApp() async throws -> (FHIRScheduler, TaskReminders) {
            let (scheduler, reminders) = (makeScheduler(nil), TaskReminders())
            reminders.start(for: scheduler, with: center, constraint: nil)
            try await scheduler.connect(to: backend)
            return (scheduler, reminders)
        }
        func definition(_ title: String) throws -> TaskDefinition {
            var definition = task("a", title: try StringCatalog(["en": ["KEY": title]]).text("KEY"), count: 1)
            definition.instructions = nil
            return definition
        }
        let (first, firstReminders) = try await startApp()
        try await first.register([definition("Old")], as: Self.set, revision: 1)
        try await first.register([definition("New")], as: Self.set, revision: 1)
        await firstReminders.update()
        #expect(center.summary == ["01-04 09:00 New"])

        // The update has to remove this reminder, which takes until the app has registered its tasks.
        try await center.add(UNNotificationRequest(identifier: ReminderFormat.prefix + ".old", content: UNNotificationContent(), trigger: nil))
        center.isRemovalSlow = true
        let (second, secondReminders) = try await startApp()
        let update = Task { await secondReminders.update() }
        while center.removing == nil {
            await Task.yield()
        }
        try await second.register([definition("New")], as: Self.set, revision: 1)
        center.removing?.resume()
        await update.value
        #expect(center.summary == ["01-04 09:00 New"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func contentOfAReminder() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        await reminders.update()
        let request = try #require(center.requests.values.first)
        #expect(center.requests.count == 1)
        #expect(request.content.title == "Title")
        #expect(request.content.body == "Instructions")
        #expect(request.content.sound == .default)
        #expect(request.content.categoryIdentifier == TaskReminders.notificationCategory(for: .questionnaire))
        // The same code can have another meaning in another code system.
        #expect(request.content.categoryIdentifier != TaskReminders.notificationCategory(for: TaskDefinition.Category(system: "https://example.org", code: "questionnaire")))
        #expect(!request.content.threadIdentifier.isEmpty)
        // The other scheduler removes everything with this prefix.
        #expect(!request.identifier.contains(".scheduler.notification"))
        let id = try #require(TaskOccurrence.ID(reminder: request.content))
        #expect(scheduler.occurrence(id)?.title.text == "Title")
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(!trigger.repeats)
        // The reminder stays at its local time if the user travels.
        #expect(trigger.dateComponents.timeZone == nil)
        #expect(trigger.dateComponents.year == 2027)
        #expect(TaskOccurrence.ID(reminder: UNNotificationContent()) == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func remindersFollowTheTasks() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        // As long as nothing is known, reminders from the last start stay.
        let old = UNNotificationRequest(identifier: ReminderFormat.prefix + ".old", content: UNNotificationContent(), trigger: nil)
        try await center.add(old)
        await reminders.update()
        #expect(center.requests.count == 1)
        try await scheduler.register([task("a")], as: Self.set, revision: 1)
        await reminders.update()
        #expect(center.summary == ["01-04 09:00 Title", "01-05 09:00 Title", "01-06 09:00 Title"])
        // Nothing has changed, so nothing is scheduled again.
        let count = center.added.count
        await reminders.update()
        #expect(center.added.count == count)
        let today = try #require(scheduler.occurrences(on: "2027-01-04").first)
        try await scheduler.complete(today)
        await reminders.update()
        #expect(center.summary == ["01-05 09:00 Title", "01-06 09:00 Title"])
        try await scheduler.undoCompletion(of: today)
        await reminders.update()
        #expect(center.summary.count == 3)
        try await scheduler.register([task("a", title: "New", at: "10:00")], as: Self.set, revision: 2)
        await reminders.update()
        #expect(center.summary == ["01-04 10:00 New", "01-05 10:00 New", "01-06 10:00 New"])
        try await scheduler.end(Self.set, run: 1, on: "2027-01-04")
        await reminders.update()
        #expect(center.requests.isEmpty)
    }

    /// A reminder that the user can still see disappears when they have done the task, also on another device.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deliveredReminderDisappears() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        await reminders.update()
        let id = try center.deliverNext()
        center.visible["other"] = UNNotificationContent()
        await reminders.update()
        #expect(center.visible.count == 2)
        try await scheduler.complete(try #require(scheduler.occurrence(id)))
        await reminders.update()
        #expect(Array(center.visible.keys) == ["other"])
    }

    /// The next user must never see the reminders of the one before.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func signingOutRemovesAllReminders() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a")], as: Self.set, revision: 1)
        await reminders.update()
        _ = try center.deliverNext()
        let other = UNNotificationRequest(identifier: "other", content: UNNotificationContent(), trigger: nil)
        try await center.add(other)
        scheduler.disconnect()
        reminders.userDidSignOut()
        // The next user signs in before the reminders are updated, and has no data yet.
        scheduler.startConnecting(to: OnDeviceSchedulerBackend(subject: "Patient/2", persistence: .inMemory))
        await reminders.update()
        #expect(Array(center.requests.keys) == ["other"])
        #expect(center.visible.isEmpty)
    }

    /// The app can need a while to decide about a reminder. The user can sign out in the meantime.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func signingOutDoesNotWaitForTheApp() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        await reminders.update()
        #expect(center.requests.count == 1)
        let standard = SlowStandard()
        reminders.start(for: scheduler, with: center, constraint: standard)
        let update = _Concurrency.Task { await reminders.update() }
        while standard.waiting == nil {
            await _Concurrency.Task.yield()
        }
        scheduler.disconnect()
        reminders.userDidSignOut()
        while !center.requests.isEmpty {
            await _Concurrency.Task.yield()
        }
        let count = center.added.count
        standard.waiting?.resume()
        await update.value
        #expect(center.added.count == count)
        #expect(center.requests.isEmpty)
    }

    /// The system can end the app before the server has answered. The reminders are up to date by then, also if the app was just started.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refreshDoesNotWaitForTheServerToUpdateTheReminders() async throws {
        let center = try #require(center as? Center)
        let backend = ControllableBackend()
        try await makeScheduler(backend).register([task("a")], as: Self.set, revision: 1)
        await backend.hold()
        let scheduler = makeScheduler(backend)
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        scheduler.use(reminders)
        let refresh = _Concurrency.Task { await scheduler.refresh() }
        while center.requests.count != 3 {
            await _Concurrency.Task.yield()
        }
        await backend.release()
        #expect(await refresh.value)
    }

    /// If the server can't be reached, the refresh still ends only after the reminders were updated, because the system ends the app then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func refreshWaitsForTheStoredDataIfTheServerCannotBeReached(hasLostConnection: Bool) async throws {
        let center = try #require(center as? Center)
        let stored = ControllableBackend()
        try await makeScheduler(stored).register([task("a")], as: Self.set, revision: 1)
        let snapshot = try await stored.catchUp()
        let (stream, updates) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let scheduler = makeScheduler(UnreachableBackend(stream: stream))
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        scheduler.use(reminders)
        if hasLostConnection {
            // The stored data can still arrive after that.
            updates.yield(.disconnected(reason: "Lost"))
            try await scheduler.connect(to: UnreachableBackend(stream: stream))
            #expect(scheduler.issues == [.disconnected(reason: "Lost")])
        }
        let refresh = _Concurrency.Task {
            let isCaughtUp = await scheduler.refresh()
            return (isCaughtUp, center.requests.count)
        }
        // The first snapshot arrives after the server has turned out to be unreachable.
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        updates.yield(.snapshot(snapshot))
        #expect(await refresh.value == (false, 3))
    }

    /// The app can remove the scheduler right after it has signed out the user.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func signingOutRemovesTheRemindersWithoutAScheduler() async throws {
        let center = try #require(center as? Center)
        let reminders = TaskReminders()
        do {
            let scheduler = makeScheduler()
            reminders.start(for: scheduler, with: center, constraint: nil)
            try await scheduler.register([task("a")], as: Self.set, revision: 1)
            await reminders.update()
            #expect(center.requests.count == 3)
            scheduler.disconnect()
            reminders.userDidSignOut()
        }
        while !center.requests.isEmpty {
            await _Concurrency.Task.yield()
        }
    }

    /// The system can still be adding a reminder when the user signs out.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: SlowResult.allCases)
    private func reminderThatIsAddedWhileTheUserSignsOutIsRemoved(result: SlowResult) async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a")], as: Self.set, revision: 1)
        center.slowResult = result
        let update = _Concurrency.Task { await reminders.update() }
        while center.adding == nil {
            await _Concurrency.Task.yield()
        }
        scheduler.disconnect()
        reminders.userDidSignOut()
        // The next user has the same task.
        try await scheduler.connect(to: OnDeviceSchedulerBackend(subject: "Patient/2", persistence: .inMemory))
        try await scheduler.register([task("a", title: "New", count: 1)], as: Self.set, revision: 1)
        let next = _Concurrency.Task { await reminders.update() }
        try await _Concurrency.Task.sleep(for: .milliseconds(20))
        center.adding?.resume()
        await update.value
        await next.value
        #expect(center.summary == ["01-04 09:00 New"])
        #expect(center.visible.isEmpty)
    }

    /// The app can also connect the scheduler to the same user again, whose reminders must not get lost then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func remindersStayIfTheSameUserConnectsAgain(isRemovalSlow: Bool) async throws {
        let center = try #require(center as? Center)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let scheduler = makeScheduler(backend)
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        scheduler.use(reminders)
        center.slowResult = isRemovalSlow ? nil : .isPending
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        while isRemovalSlow ? center.requests.isEmpty : center.adding == nil {
            await _Concurrency.Task.yield()
        }
        center.isRemovalSlow = isRemovalSlow
        scheduler.startConnecting(to: backend)
        let refresh = _Concurrency.Task { await scheduler.refresh() }
        while isRemovalSlow, center.removing == nil {
            await _Concurrency.Task.yield()
        }
        try await _Concurrency.Task.sleep(for: .milliseconds(300))
        center.adding?.resume()
        center.removing?.resume()
        #expect(await refresh.value)
        #expect(center.summary == ["01-04 09:00 Title"])
        try await _Concurrency.Task.sleep(for: .milliseconds(300))
        #expect(center.summary == ["01-04 09:00 Title"])
    }

    /// An update of an earlier connection must not continue with the data of the current one, whose newer update it would undo.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func updateOfAnEarlierConnectionEnds() async throws {
        let center = try #require(center as? Center)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let scheduler = makeScheduler(backend)
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        scheduler.use(reminders)
        center.slowResult = .isPending
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        while center.adding == nil {
            await _Concurrency.Task.yield()
        }
        // The first new connection waits until the reminder was added, and is replaced by the second one meanwhile.
        let standard = SlowStandard()
        reminders.start(for: scheduler, with: center, constraint: standard)
        scheduler.startConnecting(to: backend)
        try await _Concurrency.Task.sleep(for: .milliseconds(20))
        scheduler.startConnecting(to: backend)
        while !scheduler.isConnected {
            await _Concurrency.Task.yield()
        }
        center.adding?.resume()
        try await _Concurrency.Task.sleep(for: .milliseconds(100))
        try await scheduler.complete(try #require(scheduler.occurrences(on: "2027-01-04").first))
        // The newest decisions are made first, and the ones of the earlier connection last.
        for _ in 0..<20 {
            standard.decisions.popLast()?.resume()
            try await _Concurrency.Task.sleep(for: .milliseconds(40))
        }
        #expect(standard.decisions.isEmpty)
        #expect(center.requests.isEmpty)
    }

    /// Two different reminders never have the same identifier, whatever the names of the users and tasks are.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func identifiersAreUnambiguous() async throws {
        func identifier(subject: String, system: String) async throws -> String {
            let scheduler = FHIRScheduler(identifierSystem: system, backend: OnDeviceSchedulerBackend(subject: subject, persistence: .inMemory))
            try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
            let occurrence = try #require(scheduler.occurrences(on: LocalDate(.now)).first)
            return ReminderFormat.identifier(of: occurrence)
        }
        let first = try await identifier(subject: "Patient/a.org", system: "example://tasks")
        #expect(try await identifier(subject: "Patient/a", system: "org.example://tasks") != first)
        #expect(try await identifier(subject: "Patient/a.org", system: "example://tasks") == first)
        #expect(ReminderFormat.isReminder(first))
    }

    /// The answer to a refresh is for the user who was signed in when it began.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refreshOfAUserWhoSignsOutIsCancelled() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        let reminders = TaskReminders()
        let standard = SlowStandard()
        reminders.start(for: scheduler, with: center, constraint: standard)
        scheduler.use(reminders)
        let refresh = _Concurrency.Task { await scheduler.refresh() }
        while standard.waiting == nil {
            await _Concurrency.Task.yield()
        }
        // The server has answered by now, but the app is still deciding.
        try await _Concurrency.Task.sleep(for: .milliseconds(50))
        scheduler.disconnect()
        standard.waiting?.resume()
        #expect(await !refresh.value)
    }

    /// The app can need a while to decide about a reminder. The refresh of the next user doesn't wait for a decision about the last one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refreshDoesNotWaitForADecisionAboutTheLastUser() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        let standard = SlowStandard()
        reminders.start(for: scheduler, with: center, constraint: standard)
        scheduler.use(reminders)
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        while standard.waiting == nil {
            await _Concurrency.Task.yield()
        }
        scheduler.disconnect()
        let backend = ControllableBackend("Patient/2")
        try await scheduler.connect(to: backend)
        #expect(await scheduler.refresh())
        #expect(await backend.numberOfCatchUps == 1)
        standard.waiting?.resume()
        #expect(center.requests.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [ReminderPermission.undecided, .granted, .denied], [true, false])
    func permission(permission: ReminderPermission, startsQuietly: Bool) async throws {
        let center = try #require(center as? Center)
        center.permission = permission
        let scheduler = makeScheduler()
        let reminders = TaskReminders(wholeDayTime: "09:00", startsQuietly: startsQuietly)
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([TaskDefinition(id: "a", title: "Title", schedule: .daily())], as: Self.set, revision: 1)
        await reminders.update()
        // Without reminders, there is no reason to ask for anything.
        #expect(center.asked == 0)
        try await scheduler.register([task("a")], as: Self.set, revision: 2)
        await reminders.update()
        let isQuiet = permission == .undecided && startsQuietly
        #expect(center.asked == (isQuiet ? 1 : 0))
        #expect(center.requests.count == (isQuiet || permission == .granted ? 3 : 0))
        // The user allows them later.
        center.permission = .granted
        await reminders.update()
        #expect(center.requests.count == 3)
    }

    /// The system drops notifications above its limit, so there has to be room for those of the rest of the app.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(0, 30), (34, 30), (50, 14), (64, 0), (70, 0)])
    func otherNotificationsKeepTheirPlace(numberOfOthers: Int, expected: Int) async throws {
        let center = try #require(center as? Center)
        for index in 0..<numberOfOthers {
            try await center.add(UNNotificationRequest(identifier: "other \(index)", content: UNNotificationContent(), trigger: nil))
        }
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        reminders.start(for: scheduler, with: center, constraint: nil)
        try await scheduler.register([task("a", count: 100), task("b", count: 100)], as: Self.set, revision: 1)
        for _ in 0..<2 {
            await reminders.update()
            #expect(center.requests.count == numberOfOthers + expected)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func appCanChangeAndLeaveOutReminders() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders(wholeDayTime: "10:30", limit: 2)
        reminders.start(for: scheduler, with: center, constraint: QuietStandard())
        let wholeDay = TaskDefinition(id: "a", title: "Title", schedule: .daily(ending: .after(occurrences: 5)), reminder: .atStart)
        try await scheduler.register([task("muted"), wholeDay], as: Self.set, revision: 1)
        await reminders.update()
        #expect(center.summary == ["01-04 10:30 Title!", "01-05 10:30 Title!"])
        // The app can't remove what the scheduler needs.
        #expect(center.requests.values.allSatisfy { TaskOccurrence.ID(reminder: $0.content) != nil })
    }

    /// Changes update the reminders without the app doing anything.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refreshUpdatesTheReminders() async throws {
        let center = try #require(center as? Center)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let scheduler = makeScheduler(backend)
        try await scheduler.register([task("a")], as: Self.set, revision: 1)
        let other = makeScheduler(backend)
        let reminders = TaskReminders()
        reminders.start(for: other, with: center, constraint: nil)
        other.use(reminders)
        #expect(await other.refresh())
        #expect(center.summary.count == 3)
        // The user completes the task on the first device.
        try await scheduler.complete(try #require(scheduler.occurrences(on: "2027-01-04").first))
        while center.summary.count != 2 {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        // The user can leave the app right after they have completed a task or signed out.
        other.disconnect()
        #expect(center.numberOfBackgroundTimes > 0)
        while !center.requests.isEmpty || center.numberOfBackgroundTimes > 0 {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
    }

    /// The app can change everything in a reminder, also what the user doesn't see.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changesOfTheAppReachScheduledReminders() async throws {
        let center = try #require(center as? Center)
        let scheduler = makeScheduler()
        let reminders = TaskReminders()
        let standard = LinkStandard()
        reminders.start(for: scheduler, with: center, constraint: standard)
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        await reminders.update()
        standard.link = "two"
        await reminders.update()
        #expect(center.requests.values.map { $0.content.userInfo["link"] as? String } == ["two"])
        #expect(center.added.count == 2)
        // The module for notifications adds the current date, which isn't a change.
        for request in center.requests.values {
            let content = try #require(request.content.mutableCopy() as? UNMutableNotificationContent)
            content.userInfo[Notifications.notificationContentUserInfoKeyScheduledDate] = Date.now
            center.requests[request.identifier] = UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger)
        }
        await reminders.update()
        #expect(center.added.count == 2)
    }

    /// The system reads the date in the user's calendar. A calendar in the components would tie the reminder to a time zone.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(Calendar.Identifier.gregorian, 2027), (.buddhist, 2570), (.persian, 1405), (.japanese, 9)])
    func dateInTheCalendarOfTheUser(calendar: Calendar.Identifier, year: Int) async throws {
        let scheduler = makeScheduler()
        try await scheduler.register([task("a", count: 1)], as: Self.set, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-04").first)
        let reminder = PlannedReminder(occurrence: occurrence, date: occurrence.start(in: Self.timeZone))
        let request = UNNotificationRequest(reminder, in: Self.timeZone, calendar: Calendar(identifier: calendar)) { _ in }
        let components = try #require((request.trigger as? UNCalendarNotificationTrigger)?.dateComponents)
        #expect(components.year == year)
        #expect(components.era != nil)
        #expect(components.hour == 9)
        #expect(components.calendar == nil)
        #expect(components.timeZone == nil)
    }

    /// When the system starts the app in the background, an app with accounts doesn't know at once who is signed in.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refreshWaitsForTheConnection() async throws {
        let scheduler = makeScheduler(nil)
        async let isRefreshed = scheduler.refresh()
        try await _Concurrency.Task.sleep(for: .milliseconds(50))
        try await scheduler.connect(to: OnDeviceSchedulerBackend(persistence: .inMemory))
        #expect(await isRefreshed)
        scheduler.disconnect()
        let start = ContinuousClock.now
        #expect(await !scheduler.refresh())
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    /// Shortly before a reminder, the device should learn what the user did elsewhere.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [(nil, 24), (0.5, 1), (1.5, 1), (5, 4), (30, 24)] as [(Double?, Double)])
    func nextBackgroundRefresh(hoursUntilReminder: Double?, expected: Double) {
        let now = Date(timeIntervalSince1970: 1_799_046_000)
        let refresh = TaskReminders.nextRefresh(after: now, before: hoursUntilReminder.map { now.addingTimeInterval($0 * 3600) })
        #expect(refresh == now.addingTimeInterval(expected * 3600))
    }
}
#endif
