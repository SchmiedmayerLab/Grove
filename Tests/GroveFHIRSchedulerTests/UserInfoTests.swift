//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


import Foundation
import GroveFHIRContract
@testable import GroveFHIRScheduler
import ModelsR4
import Testing


/// Tests "Values of the app" in `docs/fhir-scheduler/data-format.md`.
@Suite
struct UserInfoTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private typealias UserInfo = TaskDefinition.UserInfo

    private static let set = "https://example.org/my-app/task-sets/main"

    /// Lets a planner write a version with these values.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func version(with userInfo: UserInfo) throws -> TaskVersion {
        let definition = TaskDefinition(id: "bp", title: "Title", schedule: .daily(), userInfo: userInfo)
        try definition.validate()
        return try #require(changes(registering: definition, revision: 1, in: ResourceStore()).lazy.compactMap { change in
            if case .create(let resource) = change { try TaskVersion(resource) } else { nil }
        }.first)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func changes(registering definition: TaskDefinition, revision: Int, in store: ResourceStore) throws -> [FHIRScheduler.Change] {
        let planner = RegistrationPlanner(
            subject: "Patient/x",
            identifierSystem: "https://example.org/my-app/tasks",
            today: "2027-01-05",
            now: DateTime("2027-01-05T08:00:00Z")
        )
        let revision = FHIRScheduler.TaskSetRevision(set: set, run: 1, revision: revision)
        return planner.plan(registering: [definition], as: revision, in: SchedulerState(store.snapshot(generation: 0))).units.flatMap(\.self)
    }

    /// What is stored for a value, such as `valueString cuff` or `json {}`.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func storedForm(of value: TaskDefinition.Value) throws -> String {
        let pair = try #require(try version(with: ["key": value]).serviceRequest.extensions(named: SchedulerFormat.Extension.value).first?.extension)
        #expect(pair.count == 2)
        let part = try #require(pair.last)
        let content = switch part.value {
        case .string(let value): "valueString \(value.value?.string ?? "")"
        case .integer(let value): "valueInteger \(value.value?.integer ?? 0)"
        case .decimal(let value): "valueDecimal \(value.value?.decimal ?? 0)"
        case .boolean(let value): "valueBoolean \(value.value?.bool == true)"
        default: "another type"
        }
        return part.url == SchedulerFormat.Part.json ? "json \(content)" : content
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func propertiesComeBackFromTheStoredVersion() throws {
        // The time is stored with milliseconds.
        let date = Date(timeIntervalSince1970: 1_800_000_000.125)
        let plan = UserInfo.DosagePlan(times: ["08:00", "20:00"], dose: 2.5, start: date, note: "ä 😀 \"\n")
        let userInfo = UserInfo { userInfo in
            userInfo.device = .watch
            userInfo.attempts = 5
            userInfo.isUrgent = true
            userInfo.weight = 0.1 + 0.2
            userInfo.link = URL(string: "https://example.org/a?b=c")
            userInfo.deadline = date
            userInfo.action = .showArticle(id: 7)
            userInfo.plan = plan
            userInfo.default = [1, 2]
            userInfo.größe = 180
        }
        let stored = try Self.version(with: userInfo).userInfo
        #expect(stored == userInfo)
        #expect(stored.device == .watch)
        #expect(stored.attempts == 5)
        #expect(stored.isUrgent)
        #expect(stored.weight == 0.1 + 0.2)
        #expect(stored.link?.absoluteString == "https://example.org/a?b=c")
        #expect(stored.deadline == date)
        #expect(stored.action == .showArticle(id: 7))
        #expect(stored.plan == plan)
        #expect(stored.default == [1, 2])
        #expect(stored.größe == 180)
        #expect(stored.map(\.key) == [
            "action", "attempts", "deadline", "default", "device", "dosage-plan", "groesse", "isUrgent", "link", "weight"
        ])
        // All platforms can read these.
        #expect(stored["device"]?.string == "watch")
        #expect(stored["attempts"]?.integer == 5)
        #expect(stored["isUrgent"]?.boolean == true)
        #expect(stored["deadline"]?.string == "2027-01-15T08:00:00.125Z")
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missingValuesHaveTheirDefault() throws {
        let userInfo = try Self.version(with: [:]).userInfo
        #expect(userInfo.isEmpty)
        #expect(userInfo.device == nil)
        #expect(userInfo.attempts == 3)
        // The default isn't stored, but the same value is if the app sets it.
        #expect(UserInfo { $0.attempts = 3 }["attempts"] == 3)
        var changed: UserInfo = ["device": "cuff", "attempts": 4]
        changed.device = nil
        changed["attempts"] = nil
        #expect(changed.isEmpty)
        #expect(changed == UserInfo())
        // It doesn't matter how the type is written.
        changed.retries = 1
        #expect(changed.retries == 1)
        changed.retries = nil
        #expect(changed.isEmpty)
        #expect(changed.retries == 3)
        #expect(UserInfo(dictionaryLiteral: ("retries", .json("null"))).retries == 3)
        #expect(changed.isLate)
        changed.choice = .skip
        #expect(changed["choice"] == .json("null"))
        #expect(changed.choice == .skip)
    }

    /// Another version of the app can have another type for a property.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func valueOfAnotherTypeIsLikeAMissingOne() {
        let userInfo: UserInfo = ["device": "thermometer", "attempts": "many", "dosage-plan": .json(#"{"times": []}"#), "weight": 70, "deadline": "tomorrow"]
        #expect(userInfo.device == nil)
        #expect(userInfo.attempts == 3)
        #expect(userInfo.plan == nil)
        #expect(userInfo.deadline == nil)
        #expect(userInfo.weight == 70)
        #expect(userInfo["device"]?.string == "thermometer")
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        ("cuff", "valueString cuff"), (" ä\t\n", "valueString  ä\t\n"), ("", #"json valueString """#), ("a\u{0}", #"json valueString "a\u0000""#),
        (3, "valueInteger 3"), (-2_147_483_648, "valueInteger -2147483648"), (2_147_483_648, "valueDecimal 2147483648"),
        (1_234_567_890_123_456, "json valueString 1234567890123456"),
        (3.0, "valueInteger 3"), (2.5, "valueDecimal 2.5"), (0.123456789012345, "valueDecimal 0.123456789012345"),
        (.decimal(Decimal(string: "0.1234567890123456") ?? 0), "json valueString 0.1234567890123456"),
        (true, "valueBoolean true"), (false, "valueBoolean false"),
        (.json(#" { "b" : [ 1, null ], "a/ä" : "x" } "#), #"json valueString {"a/ä":"x","b":[1,null]}"#),
        // This isn't more than a simple value either.
        (.json(#""cuff""#), "valueString cuff"), (.json("3.0"), "valueInteger 3"), (.json("null"), "json valueString null"),
        // `Decimal` can't hold these. They must not be rounded, or become zero.
        (.json("1e400"), "json valueString 1e400"), (.json("-1e-400"), "json valueString -1e-400"),
        (.json("0.777777777777777777777777777777777777777777777"), "json valueString 0.777777777777777777777777777777777777777777777")
    ] as [(TaskDefinition.Value, String)])
    func storedForm(value: TaskDefinition.Value, form: String) throws {
        #expect(try Self.storedForm(of: value) == form)
        let stored = try #require(try Self.version(with: ["key": value]).userInfo["key"])
        #expect(stored == value)
        // It doesn't matter in which form a number is stored.
        #expect(stored.integer == value.integer || value == .json("3.0"))
        #expect(stored.decimal == value.decimal || value == .json("3.0"))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func wholeNumbersAreIntegers() {
        #expect(TaskDefinition.Value.decimal(3).integer == 3)
        #expect((2.5 as TaskDefinition.Value).integer == nil)
        #expect(TaskDefinition.Value.decimal(Decimal(sign: .plus, exponent: 30, significand: 1)).integer == nil)
        #expect((3 as TaskDefinition.Value).decimal == 3)
    }

    /// Values are the same if they mean the same, so another platform can write them in another way.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func valuesAreComparedByTheirMeaning() {
        let same: [(TaskDefinition.Value, TaskDefinition.Value)] = [
            (3, .decimal(3)), (.json(#"{"a": 1.0, "b": 2}"#), .json(#"{"b":2.00,"a":1}"#)), (.json(#""x""#), "x"), (.json("true"), true),
            (.json("1e2"), 100), (.json("1e-128"), .json("1.0e-128")), (.json("1e400"), .json("10e399")), (.json(#"["\u00e9"]"#), .json("[\"\u{E9}\"]"))
        ]
        for (first, second) in same {
            #expect(first == second)
            #expect(first.hashValue == second.hashValue, "\(first) \(second)")
        }
        let different: [(TaskDefinition.Value, TaskDefinition.Value)] = [
            (3, "3"), (1, true), (.json("[1, 2]"), .json("[2, 1]")), ("caf\u{E9}", "cafe\u{301}"), (.json("{}"), .json("[]")), (.json("null"), ""),
            (.json(#"{"a": null}"#), .json("{}")), (.json("{\"\u{E9}\": 1}"), .json("{\"e\u{301}\": 1}")), (.json("{"), .json("[")), (.decimal(.nan), 0)
        ]
        for (first, second) in different {
            #expect(first != second)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func otherValuesNeedANewVersion() throws {
        func definition(_ userInfo: UserInfo) -> TaskDefinition {
            TaskDefinition(id: "bp", title: "Title", schedule: .daily(), userInfo: userInfo)
        }
        var store = ResourceStore()
        let plan = UserInfo.DosagePlan(times: ["08:00"], dose: 2, start: Date(timeIntervalSince1970: 0), note: nil)
        try store.apply(Self.changes(registering: definition(UserInfo { $0.plan = plan }), revision: 1, in: store))
        // As another platform could write it.
        let sameContent = #"{"start": "1970-01-01T00:00:00Z", "dose": 2.0, "times": ["08:00"]}"#
        #expect(try Self.changes(registering: definition(["dosage-plan": .json(sameContent)]), revision: 2, in: store).isEmpty)
        var other = plan
        other.dose = 2.5
        #expect(try Self.changes(registering: definition(UserInfo { $0.plan = other }), revision: 2, in: store).count == 2)
    }

    /// Calendars differ for dates before 1582, so the text has to be read in the way in which it was written.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [("1500-01-01T00:00:00Z", -14_831_769_600), ("0001-01-01T00:00:00Z", -62_135_596_800), ("9999-12-31T23:59:59Z", 253_402_300_799)])
    func oldDatesStayTheSame(text: String, seconds: Double) {
        let date = Date(timeIntervalSince1970: seconds)
        let userInfo = UserInfo { $0.deadline = date }
        #expect(userInfo["deadline"]?.string == text)
        #expect(userInfo.deadline == date)
        #expect(UserInfo(dictionaryLiteral: ("deadline", "2027-01-05T09:00:00+01:00")).deadline == Date(timeIntervalSince1970: 1_799_136_000))
        #expect(UserInfo(dictionaryLiteral: ("deadline", "2027-01-05T08:00:00.123456789Z")).deadline == Date(timeIntervalSince1970: 1_799_136_000.123))
        #expect(UserInfo(dictionaryLiteral: ("deadline", "2027-01-05T09:00:59.000000000000000000Z")).deadline == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [Double.infinity, -.infinity, .nan, -1e12, 1e12])
    func dateThatFHIRCannotExpressIsReported(seconds: Double) {
        let userInfo = UserInfo { $0.deadline = Date(timeIntervalSinceReferenceDate: seconds) }
        #expect(userInfo.deadline == nil)
        #expect(userInfo.problem?.contains("'deadline'") == true)
    }

    /// Setting a property can't throw an error, so registering does.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func valueThatCannotBeEncodedIsReported() throws {
        var userInfo = UserInfo { $0.weight = .nan }
        #expect(userInfo.weight == nil)
        #expect(!userInfo.isEmpty)
        let error = #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
            try TaskDefinition(id: "bp", title: "Title", schedule: .daily(), userInfo: userInfo).validate()
        }
        #expect(error?.description.contains("'weight'") == true)
        userInfo.weight = 70
        #expect(throws: Never.self) {
            try TaskDefinition(id: "bp", title: "Title", schedule: .daily(), userInfo: userInfo).validate()
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.UserInfo {
    fileprivate enum Device: String, Codable {
        case cuff
        case watch
    }

    fileprivate enum Action: Codable, Equatable {
        case showArticle(id: Int)
        case takeWalk
    }

    /// It is `null` in JSON, but it isn't `nil`.
    fileprivate enum Choice: Codable, Equatable {
        case answer
        case skip

        init(from decoder: any Decoder) throws {
            self = try decoder.singleValueContainer().decodeNil() ? .skip : .answer
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            if self == .skip {
                try container.encodeNil()
            } else {
                try container.encode(true)
            }
        }
    }

    fileprivate struct DosagePlan: Codable, Equatable {
        var times: [String]
        var dose: Double
        var start: Date
        var note: String?
    }

    @UserInfoEntry fileprivate var device: Device?
    @UserInfoEntry fileprivate var attempts: Int = 3
    @UserInfoEntry fileprivate var isUrgent: Bool = false
    @UserInfoEntry fileprivate var weight: Double?
    @UserInfoEntry fileprivate var link: URL?
    @UserInfoEntry fileprivate var deadline: Date?
    @UserInfoEntry fileprivate var retries: Optional<Int> = 3 // swiftlint:disable:this syntactic_sugar
    @UserInfoEntry fileprivate var choice: Choice = .answer
    @UserInfoEntry fileprivate var isLate: Bool = if _isDebugAssertConfiguration() { true } else { true }
    @UserInfoEntry fileprivate var action: Action?
    @UserInfoEntry(key: "dosage-plan") fileprivate var plan: DosagePlan?
    @UserInfoEntry fileprivate var `default`: [Int] = []
    @UserInfoEntry(key: "groesse") fileprivate var größe: Int?
}
