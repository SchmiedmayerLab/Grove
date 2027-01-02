//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
import Testing


/// What one test's endless follow-up tasks were asked.
private final class EndlessRecord: Hashable, @unchecked Sendable {
    var deepestAsked = 0
    var timesAsked = 0

    static func == (lhs: EndlessRecord, rhs: EndlessRecord) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

/// Follow-up tasks without end, each a level deeper, recording the deepest level asked for in `record`; with
/// `startsEmpty`, the first task has none the first time it is asked.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct EndlessConfig: QuestionKindConfig {
    let level: Int
    let record: EndlessRecord
    var startsEmpty = false

    var followUpTasks: [GroveQuestionnaire.Questionnaire.Task] {
        record.deepestAsked = max(record.deepestAsked, level)
        record.timesAsked += 1
        if startsEmpty, record.timesAsked == 1 {
            return []
        }
        let next = EndlessConfig(level: level + 1, record: record)
        return [.init(id: "q\(level + 1)", title: "", kind: .custom(EndlessKind.self, config: next))]
    }
}

@available(iOS 18, macOS 15, watchOS 11, *)
private struct EndlessKind: QuestionKindDefinition {
    static func validate(
        response: QuestionnaireResponses.Response,
        for config: EndlessConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        .ok
    }
}

@Instrument
@available(iOS 18, macOS 15, watchOS 11, *)
private enum Screener {
    static let consent = BooleanQuestion("consented", "Happy to continue?")
    static let symptoms = Group("symptoms", title: "Symptoms") {
        cough
    }
    static let cough = BooleanQuestion("cough", "Any cough?")
    static let followUp = TextQuestion("cough-detail", "Tell us more")
        .enabledWhen(cough.isTrue)
        .optional()

    static let questionnaire = GroveQuestionnaire.Questionnaire(
        url: URL(string: "https://example.org/fhir/Questionnaire/screener")!,
        version: "1.0.0",
        language: "en-US",
        title: "Screener"
    ) {
        Section("intake", title: "Intake") {
            consent
            symptoms
            followUp
        }
    }
}


/// What `@Instrument` and the model's integrity check buy at the boundary where the
/// compiler stops: a named declaration, and a questionnaire that can be checked against it.
@Suite
struct InstrumentDeclarationTests {
    /// The macro publishes the instrument's linkIds under their Swift names, in declaration
    /// order, so a linkId is written once and read everywhere else through the compiler.
    @Test
    func theMacroPublishesDeclaredLinkIDs() {
        #expect(Screener.declaredLinkIDs == ["consented", "symptoms", "cough", "cough-detail"])
        #expect(Screener.LinkID.followUp.rawValue == "cough-detail")
        #expect(Screener.LinkID.allCases.map(\.rawValue) == Screener.declaredLinkIDs)
    }

    @Test
    func aQuestionnaireMatchesItsOwnDeclaration() throws {
        try Screener.questionnaire.checkDeclaration(of: Screener.self)
    }

    /// The case the check exists for: a questionnaire that came from somewhere else and no
    /// longer carries an item the app's typed handles read.
    @Test
    func aDriftedQuestionnaireReportsWhatIsMissing() throws {
        let drifted = GroveQuestionnaire.Questionnaire(
            url: try #require(URL(string: "https://example.org/fhir/Questionnaire/screener")),
            version: "1.0.0",
            language: "en-US",
            title: "Screener"
        ) {
            Section("intake", title: "Intake") {
                Screener.consent
                Screener.cough
                BooleanQuestion("added-by-the-server", "New question?")
            }
        }
        let mismatch = #expect(throws: GroveQuestionnaire.Questionnaire.DeclarationMismatch.self) {
            try drifted.checkDeclaration(of: Screener.self)
        }
        #expect(mismatch?.missing == ["cough-detail", "symptoms"])
        #expect(mismatch?.unexpected.contains("added-by-the-server") == true)
    }

    /// A declared linkId matches only the linkId written with the same characters: one in another Unicode normalization
    /// is reported missing, since typed access and drafts name the task as declared.
    @Test
    func aLinkIdInAnotherNormalizationIsMissing() throws {
        enum Declared: DeclaredInstrument {
            static let declaredLinkIDs = ["caf\u{e9}"]
        }
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "declared", url: nil, title: "Declared", explainer: "")
        func questionnaire(_ id: String) -> GroveQuestionnaire.Questionnaire {
            GroveQuestionnaire.Questionnaire(metadata: metadata, sections: [.init(id: "section", tasks: [.init(id: id, title: "", kind: .boolean)])])
        }
        try questionnaire("caf\u{e9}").checkDeclaration(of: Declared.self)
        let mismatch = #expect(throws: GroveQuestionnaire.Questionnaire.DeclarationMismatch.self) {
            try questionnaire("cafe\u{301}").checkDeclaration(of: Declared.self)
        }
        #expect(mismatch?.missing.map { Array($0.utf8) } == [Array("caf\u{e9}".utf8)])
        #expect(mismatch?.unexpected.contains { $0.utf8.elementsEqual("cafe\u{301}".utf8) } == true)
    }

    /// Hostile content used to trip a `precondition` and take the app with it.
    @Test
    func collidingIdentifiersAreReportedRatherThanTrapped() throws {
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(
            id: "collision",
            url: nil,
            title: "Collision",
            explainer: ""
        )
        let task = GroveQuestionnaire.Questionnaire.Task(id: "q1", title: "First?", kind: .boolean)
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.duplicateTask(id: "q1")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(
                metadata: metadata,
                sections: [.init(id: "a", tasks: [task]), .init(id: "b", tasks: [task])]
            )
        }
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.duplicateSection(id: "a")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(
                metadata: metadata,
                sections: [.init(id: "a", tasks: [task]), .init(id: "a", tasks: [])]
            )
        }
    }

    /// A task nested beneath a task its list does not hold, or beneath itself through another task, would never be placed
    /// in the form, so the questionnaire is refused with the task named.
    @Test
    func unresolvedParentsAreReported() throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        typealias IntegrityError = GroveQuestionnaire.Questionnaire.IntegrityError
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "parents", url: nil, title: "Parents", explainer: "")
        func validate(_ sections: [GroveQuestionnaire.Questionnaire.Section]) throws {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
        }
        let valid = Task(id: "valid", title: "Valid", kind: .boolean)
        let nested = Task(id: "nested", title: "Nested", kind: .boolean, parentTaskId: "valid")
        let orphan = Task(id: "orphan", title: "Orphan", kind: .boolean, parentTaskId: "absent")
        let first = Task(id: "first", title: "First", kind: .boolean, parentTaskId: "second")
        let second = Task(id: "second", title: "Second", kind: .boolean, parentTaskId: "first")
        #expect(throws: IntegrityError.unresolvedParent(taskId: "orphan", parentId: "absent")) {
            try validate([.init(id: "a", tasks: [valid, orphan])])
        }
        #expect(throws: IntegrityError.unresolvedParent(taskId: "first", parentId: "second")) {
            try validate([.init(id: "a", tasks: [first, second])])
        }
        // A task in another section is not in the list.
        #expect(throws: IntegrityError.unresolvedParent(taskId: "nested", parentId: "valid")) {
            try validate([.init(id: "a", tasks: [valid]), .init(id: "b", tasks: [nested])])
        }
        try validate([.init(id: "a", tasks: [valid, nested])])
    }

    /// A display holds no items, so a task nested beneath an instructional task is refused with both named; an instructional
    /// task beneath a question stays valid.
    @Test
    func tasksBeneathAnInstructionalTaskAreRefused() throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        typealias IntegrityError = GroveQuestionnaire.Questionnaire.IntegrityError
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "displays", url: nil, title: "Displays", explainer: "")
        func validate(_ tasks: [Task]) throws {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "a", tasks: tasks)])
        }
        let display = Task(id: "d", title: "Note", kind: .instructional(""))
        #expect(throws: IntegrityError.taskBeneathInstructionalTask(taskId: "c", parentId: "d")) {
            try validate([display, Task(id: "c", title: "Confirm", kind: .boolean, parentTaskId: "d")])
        }
        let question = Task(id: "q", title: "Question", kind: .boolean, isOptional: true)
        try validate([question, Task(id: "help", title: "Help", kind: .instructional(""), parentTaskId: "q")])
    }

    /// The tasks of a follow-up list are not nested beneath each other, so such a questionnaire is refused with the task
    /// named.
    @Test
    func nestedFollowUpTasksAreReported() throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "follow-ups", url: nil, title: "Follow-ups", explainer: "")
        func pick(_ followUps: [Task]) -> [GroveQuestionnaire.Questionnaire.Section] {
            let kind = Task.Kind.choice(.init(options: [.init(id: "yes", title: "Yes")], allowsMultipleSelection: false, followUpTasks: followUps))
            return [.init(id: "a", tasks: [.init(id: "pick", title: "Pick", kind: kind)])]
        }
        let parent = Task(id: "parent", title: "Parent", kind: .boolean)
        let child = Task(id: "child", title: "Child", kind: .boolean, parentTaskId: "parent")
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.nestedFollowUpTask(taskId: "child", parentId: "parent")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: pick([parent, child]))
        }
        _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: pick([parent]))
        let grouped = Task(id: "grouped", title: "Grouped", kind: .boolean, groupPath: [.init(id: "g", title: "Group")])
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.groupedFollowUpTask(taskId: "grouped", groupId: "g")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: pick([parent, grouped]))
        }
    }

    /// A task may lie as deep as the nesting limit, counting the tasks it is nested beneath, the groups it is placed in and
    /// the tasks whose follow-up it is; one level deeper is refused. A task nested beneath another is placed inside the
    /// groups of that task, also when it names none of them. A section with a condition is a FHIR group and a level.
    @Test(arguments: ["parent", "group", "follow-up", "parent in groups", "conditional section"], [0, 1])
    func tasksNestAsDeepAsTheLimit(kind: String, beyond: Int) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let levels = GroveQuestionnaire.Questionnaire.maximumItemNesting + beyond
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "deep", url: nil, title: "Deep", explainer: "")
        let tasks: [Task] = switch kind {
        case "parent":
            [Task(id: "t1", title: "", kind: .boolean)]
                + (2...levels).map { Task(id: "t\($0)", title: "", kind: .boolean, parentTaskId: "t\($0 - 1)") }
        case "group":
            [Task(id: "t\(levels)", title: "", kind: .boolean, groupPath: (1..<levels).map { Task.Group(id: "g\($0)") })]
        case "conditional section":
            [Task(id: "t2", title: "", kind: .boolean)]
                + (3...levels).map { Task(id: "t\($0)", title: "", kind: .boolean, parentTaskId: "t\($0 - 1)") }
        case "parent in groups":
            [
                Task(id: "parent", title: "", kind: .boolean, groupPath: (2..<levels).map { Task.Group(id: "g\($0)") }),
                Task(id: "t\(levels)", title: "", kind: .boolean, parentTaskId: "parent")
            ]
        default:
            [
                (1..<levels).reversed().reduce(Task(id: "t\(levels)", title: "", kind: .boolean)) { child, level in
                    Task(id: "t\(level)", title: "", kind: .choice(.init(
                        options: [.init(id: "yes", title: "Yes")],
                        allowsMultipleSelection: false,
                        followUpTasks: [child]
                    )))
                }
            ]
        }
        let sections: [GroveQuestionnaire.Questionnaire.Section] = kind == "conditional section"
            ? [
                .init(id: "gate", tasks: [Task(id: "t1", title: "", kind: .boolean)]),
                .init(id: "section", enabledCondition: .hasResponse(taskId: "t1"), tasks: tasks)
            ]
            : [.init(id: "section", tasks: tasks)]
        if beyond > 0 {
            #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.taskNestedTooDeeply(taskId: "t\(levels)")) {
                _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
            }
        } else {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
        }
    }

    /// A task nested beneath another is placed in that task's groups: its group path is empty or starts with all of them,
    /// declared alike.
    @Test(arguments: [
        ([String](), true), (["g", "k"], true), (["g", "k", "h"], true), (["g"], false), (["h"], false), (["g*", "k"], false)
    ])
    func aNestedTaskStaysInTheGroupsOfItsParent(path: [String], isAccepted: Bool) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "groups", url: nil, title: "Groups", explainer: "")
        // `g*` is `g` with a condition of its own.
        let groups = path.map { id in
            Task.Group(id: id == "g*" ? "g" : id, condition: id == "g*" || id == "h" ? .hasResponse(taskId: "gate") : .none)
        }
        let tasks = [
            Task(id: "gate", title: "", kind: .boolean),
            Task(id: "P", title: "", kind: .boolean, groupPath: [Task.Group(id: "g"), Task.Group(id: "k")]),
            Task(id: "C", title: "", kind: .boolean, groupPath: groups, parentTaskId: "P")
        ]
        let sections = [GroveQuestionnaire.Questionnaire.Section(id: "section", tasks: tasks)]
        if isAccepted {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
        } else {
            #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.groupPathOutsideParent(taskId: "C", parentId: "P")) {
                _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
            }
        }
    }

    /// A group is one group of the export: tasks in it are next to each other and declare it alike, and a section's group
    /// and a footer's help item have linkIds of their own.
    @Test(arguments: ["separate runs", "different definitions", "section group id", "help id", "one run"])
    func aGroupIsOneGroupOfTheExport(kind: String) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "groups", url: nil, title: "Groups", explainer: "")
        let group = Task.Group(id: "g")
        let tasks: [Task] = switch kind {
        case "separate runs":
            [
                Task(id: "A", title: "", kind: .boolean, groupPath: [group]),
                Task(id: "between", title: "", kind: .boolean),
                Task(id: "B", title: "", kind: .boolean, groupPath: [group])
            ]
        case "different definitions":
            [
                Task(id: "A", title: "", kind: .boolean, groupPath: [group]),
                Task(id: "B", title: "", kind: .boolean, groupPath: [Task.Group(id: "g", condition: .hasResponse(taskId: "A"))])
            ]
        case "section group id":
            [Task(id: "g", title: "", kind: .boolean)]
        default:
            [
                Task(id: "A", title: "", kind: .boolean, groupPath: [group]),
                Task(id: "B", title: "", kind: .boolean, groupPath: [group])
            ]
        }
        var sections = [
            GroveQuestionnaire.Questionnaire.Section(id: "section", tasks: tasks, fhirGroupId: kind == "section group id" ? "g" : nil)
        ]
        if kind == "help id" {
            // A conditional section is a group whose linkId is the help item's of the footer of `g`.
            sections = [
                .init(id: "section", tasks: [Task(id: "g", title: "", footer: "Help", kind: .boolean)]),
                .init(id: "g-help", enabledCondition: .hasResponse(taskId: "g"), tasks: [Task(id: "x", title: "", kind: .boolean)])
            ]
        }
        if kind == "one run" {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
        } else {
            let expected: GroveQuestionnaire.Questionnaire.IntegrityError = switch kind {
            case "section group id": .duplicateTask(id: "g")
            case "help id": .duplicateTask(id: "g-help")
            default: .duplicateGroup(id: "g")
            }
            #expect(throws: expected) {
                _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
            }
        }
    }

    /// A question with a footer is exported with a display item beneath it, which needs a level of its own.
    @Test(arguments: [0, 1])
    func aFooterNeedsALevelOfItsOwn(beyond: Int) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "help", url: nil, title: "Help", explainer: "")
        let level = GroveQuestionnaire.Questionnaire.maximumItemNesting - 1 + beyond
        let task = Task(id: "t", title: "", footer: "Help", kind: .boolean, groupPath: (1..<level).map { Task.Group(id: "g\($0)") })
        let sections = [GroveQuestionnaire.Questionnaire.Section(id: "section", tasks: [task])]
        if beyond > 0 {
            #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.taskNestedTooDeeply(taskId: "t")) {
                _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
            }
        } else {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
        }
    }

    /// Follow-up tasks that a custom kind computes without end are refused at the first level beyond the limit, counting
    /// the groups of the first task, without asking for more.
    @Test(arguments: [0, GroveQuestionnaire.Questionnaire.maximumItemNesting - 1])
    func endlessFollowUpTasksAreRefusedAtTheLimit(groups: Int) {
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "endless", url: nil, title: "Endless", explainer: "")
        let record = EndlessRecord()
        let first = GroveQuestionnaire.Questionnaire.Task(
            id: "q1",
            title: "",
            kind: .custom(EndlessKind.self, config: EndlessConfig(level: 1, record: record)),
            groupPath: (0..<groups).map { GroveQuestionnaire.Questionnaire.Task.Group(id: "g\($0)") }
        )
        let deepest = GroveQuestionnaire.Questionnaire.maximumItemNesting - groups + 1
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.taskNestedTooDeeply(taskId: "q\(deepest)")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: [first])])
        }
        // The task beyond the limit is refused before it is asked for its follow-up tasks.
        #expect(record.deepestAsked == deepest - 1)
    }

    /// A custom kind that computes its follow-up tasks anew is asked for them once in validation, at their level, also when
    /// it has none the first time and none without end afterwards, beside a display that the conditions are checked for.
    @Test
    func validationAsksForFollowUpTasksOnce() throws {
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "endless", url: nil, title: "Endless", explainer: "")
        let record = EndlessRecord()
        let tasks = [
            GroveQuestionnaire.Questionnaire.Task(id: "heading", title: "Heading", kind: .instructional("")),
            GroveQuestionnaire.Questionnaire.Task(
                id: "q1",
                title: "",
                kind: .custom(EndlessKind.self, config: EndlessConfig(level: 1, record: record, startsEmpty: true))
            )
        ]
        let questionnaire = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: tasks)])
        #expect(record.timesAsked == 1)
        // The tasks it would compute afterwards are never asked for: the form, the removal, the task lookup and the
        // localization read what validation read, which is none.
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["q1"] = .init(value: .string("Answer"))
        #expect(responses.firstUndecidedItem() == nil)
        #expect(responses.purgeResponsesToDisabledTasks())
        #expect(questionnaire.task(at: ["q1", "q2"]) == nil)
        #expect(questionnaire.allTasks.map(\.id) == ["heading", "q1"])
        #expect(questionnaire.languages.isEmpty)
        #expect(record.timesAsked == 1)
    }

    /// A section that is a group, such as one with a condition, holds a task, beside an ordinary section; the export writes
    /// no empty group, so its condition would be lost.
    @Test(arguments: [true, false])
    func aSectionGroupHoldsATask(isConditional: Bool) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "empty", url: nil, title: "Empty", explainer: "")
        let page = GroveQuestionnaire.Questionnaire.Section(
            id: "page",
            enabledCondition: isConditional ? .expression("1") : .none,
            tasks: [],
            isHidden: !isConditional
        )
        let sections = [page, .init(id: "ordinary", tasks: [Task(id: "asked", title: "", kind: .boolean)])]
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.emptySectionGroup(sectionId: "page")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: sections)
        }
        _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "page", tasks: []), sections[1]])
    }

    /// A condition names a task by its exact characters, as the form reads it: a reference in another normalization of
    /// a display's id is refused as written otherwise, and one as written as a question about the display.
    @Test
    func aReferenceNamesADisplayByItsExactCharacters() throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "exact", url: nil, title: "Exact", explainer: "")
        let tasks = [
            Task(id: "\u{e9}", title: "Heading", kind: .instructional("")),
            Task(id: "asked", title: "", kind: .boolean, enabledCondition: .hasResponse(taskId: "e\u{301}"))
        ]
        let error = #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.self) {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: tasks)])
        }
        // The error names the reference as the condition writes it.
        guard case let .differentlyWrittenReference(reference, owner)? = error else {
            Issue.record("The reference is refused as written otherwise")
            return
        }
        #expect(reference.utf8.elementsEqual("e\u{301}".utf8) && owner == "asked")
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.responseOfInstructionalTask(taskId: "\u{e9}", conditionOn: "asked")) {
            let asked = Task(id: "asked", title: "", kind: .boolean, enabledCondition: .hasResponse(taskId: "\u{e9}"))
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: [tasks[0], asked])])
        }
    }

    /// Identifiers are compared as written, so a valid questionnaire has no two of one kind with the same characters in
    /// another Unicode normalization, no two options with one id for different answers, and names each task and option as
    /// it is written; every lookup then finds the same item, by its characters or by its bytes.
    @Test(arguments: ["task", "group", "option", "repeated option", "parent", "condition task", "condition option"])
    func identifiersInAnotherNormalizationAreRefused(kind: String) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        typealias IntegrityError = GroveQuestionnaire.Questionnaire.IntegrityError
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "written", url: nil, title: "Written", explainer: "")
        let composed = "\u{e9}"
        let decomposed = "e\u{301}"
        let system = try #require(URL(string: "urn:s"))
        func validate(_ tasks: [Task]) throws {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: tasks)])
        }
        func pick(_ options: [Task.Kind.ChoiceConfig.Option]) -> Task {
            Task(id: "pick", title: "", kind: .choice(.init(options: options, allowsMultipleSelection: false)))
        }
        func grouped(_ id: String, in group: String) -> Task {
            Task(id: id, title: "", kind: .boolean, groupPath: [.init(id: group, title: "Group")])
        }
        struct Case {
            let accepted: [Task]
            let refused: [Task]
            let error: IntegrityError
        }
        func asking(_ condition: GroveQuestionnaire.Questionnaire.Condition) -> Task {
            Task(id: "asked", title: "", kind: .boolean, enabledCondition: condition)
        }
        let question = Task(id: composed, title: "", kind: .boolean)
        let coded = Task.Kind.ChoiceConfig.Option(id: "urn:s|50%25", title: "A", fhirCoding: .init(system: system, code: "50%"))
        let testCase: Case = switch kind {
        case "task":
            Case(accepted: [question], refused: [question, Task(id: decomposed, title: "", kind: .boolean)], error: .duplicateTask(id: decomposed))
        case "group":
            Case(
                accepted: [grouped("a", in: composed), grouped("b", in: composed)],
                refused: [grouped("a", in: composed), grouped("b", in: decomposed)],
                error: .duplicateGroup(id: decomposed)
            )
        case "option":
            Case(
                accepted: [pick([.init(id: composed, title: "A")])],
                refused: [pick([.init(id: composed, title: "A"), .init(id: decomposed, title: "B")])],
                error: .duplicateOption(taskId: "pick", optionId: decomposed)
            )
        case "repeated option":
            // The Swift declarations of a code with a system and of its id as a code without one give one id to two answers;
            // one answer listed twice is accepted.
            Case(
                accepted: [pick([coded, .init(id: "urn:s|50%25", title: "Again", fhirCoding: .init(system: system, code: "50%"))])],
                refused: [pick([coded, .init(id: "urn:s|50%25", title: "B")])],
                error: .duplicateOption(taskId: "pick", optionId: "urn:s|50%25")
            )
        case "parent":
            Case(
                accepted: [question, Task(id: "child", title: "", kind: .boolean, parentTaskId: composed)],
                refused: [question, Task(id: "child", title: "", kind: .boolean, parentTaskId: decomposed)],
                error: .unresolvedParent(taskId: "child", parentId: decomposed)
            )
        case "condition task":
            Case(
                accepted: [question, asking(.hasResponse(taskId: composed))],
                refused: [question, asking(.hasResponse(taskId: decomposed))],
                error: .differentlyWrittenReference(reference: decomposed, conditionOn: "asked")
            )
        default:
            Case(
                accepted: [pick([.init(id: composed, title: "A")]), asking(.responseValueComparison(taskId: "pick", operator: .equal, value: .SCMCOption(id: composed)))],
                refused: [pick([.init(id: composed, title: "A")]), asking(.responseValueComparison(taskId: "pick", operator: .equal, value: .SCMCOption(id: decomposed)))],
                error: .differentlyWrittenReference(reference: decomposed, conditionOn: "asked")
            )
        }
        let (accepted, refused, error) = (testCase.accepted, testCase.refused, testCase.error)
        try validate(accepted)
        let thrown = #expect(throws: IntegrityError.self) {
            try validate(refused)
        }
        // Errors compare their identifiers canonically, so the one written is checked by its bytes.
        #expect(thrown == error)
        #expect(thrown.map { String(describing: $0).utf8.elementsEqual(String(describing: error).utf8) } == true)
    }

    /// An option states one answer: with both a coding and another value, the export, the form and a response would each
    /// take one of them, so the check refuses it.
    @Test
    func anOptionWithACodingAndAnotherValueIsRefused() throws {
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "values", url: nil, title: "Values", explainer: "")
        let system = try #require(URL(string: "urn:s"))
        let option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option(
            id: "urn:s|red",
            title: "Red",
            fhirCoding: .init(system: system, code: "red"),
            answerValue: .integer(7)
        )
        let task = GroveQuestionnaire.Questionnaire.Task(id: "c1", title: "", kind: .choice(.init(options: [option], allowsMultipleSelection: false)))
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.conflictingOptionValues(taskId: "c1", optionId: "urn:s|red")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: [task])])
        }
    }

    /// A section's group may have the section's id as written; with the same characters in another Unicode normalization
    /// it is another linkId, which collides with the section's.
    @Test
    func aSectionGroupWrittenOtherwiseThanItsSectionIsRefused() throws {
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "written", url: nil, title: "Written", explainer: "")
        let task = GroveQuestionnaire.Questionnaire.Task(id: "q", title: "", kind: .boolean)
        func validate(groupId: String) throws {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "\u{e9}", tasks: [task], fhirGroupId: groupId)])
        }
        try validate(groupId: "\u{e9}")
        let thrown = #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.self) {
            try validate(groupId: "e\u{301}")
        }
        #expect(thrown.map { String(describing: $0).utf8.elementsEqual("Multiple items for group id 'e\u{301}'".utf8) } == true)
    }

    /// Every task that names a group declares it with the same characters wherever the export writes them: a code, a title,
    /// an observation category or a relation in another Unicode normalization would be dropped with the later declaration,
    /// so it is refused.
    @Test(arguments: ["same", "code", "title", "category", "relation"])
    func aGroupDeclaredInOtherCharactersIsRefused(difference: String) throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "groups", url: nil, title: "Groups", explainer: "")
        func group(_ kind: String) -> Task.Group {
            func text(_ written: String) -> String {
                kind == written ? "\u{212A}" : "K"
            }
            return Task.Group(
                id: "g",
                title: .init(text("title")),
                codes: [.init(system: URL(string: "urn:panels"), code: text("code"))],
                observationExtraction: .init(
                    marking: .relation(text("relation")),
                    categories: [.init(codes: [.init(system: URL(string: "urn:categories"), code: text("category"))])]
                )
            )
        }
        let first = group("same")
        let second = group(difference)
        #expect(first == second)
        let tasks = [
            Task(id: "a", title: "", kind: .boolean, groupPath: [first]),
            Task(id: "b", title: "", kind: .boolean, groupPath: [second])
        ]
        guard difference != "same" else {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: tasks)])
            return
        }
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.duplicateGroup(id: "g")) {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: tasks)])
        }
    }

    /// A display holds no answer: an instructional task cannot be calculated, and no condition, also one nested in others,
    /// asks whether it has a response. This holds for the conditions of sections as well.
    @Test
    func displaysHoldNoAnswer() throws {
        typealias Task = GroveQuestionnaire.Questionnaire.Task
        let metadata = GroveQuestionnaire.Questionnaire.Metadata(id: "displays", url: nil, title: "Displays", explainer: "")
        func validate(_ tasks: [Task]) throws {
            _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [.init(id: "section", tasks: tasks)])
        }
        let heading = Task(id: "heading", title: "Heading", kind: .instructional(""))
        let calculated = Task(id: "heading", title: "Heading", kind: .instructional(""), calculatedExpression: "true")
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.calculatedInstructionalTask(taskId: "heading")) {
            try validate([calculated])
        }
        let gated = Task(id: "gated", title: "Gated", kind: .boolean, enabledCondition: .not(.any([.isMissingResponse(taskId: "heading"), false])))
        #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.responseOfInstructionalTask(taskId: "heading", conditionOn: "gated")) {
            try validate([heading, gated])
        }
        try validate([heading, Task(id: "asked", title: "Asked", kind: .boolean)])
        for condition: GroveQuestionnaire.Questionnaire.Condition in [.hasResponse(taskId: "heading"), .isMissingResponse(taskId: "heading")] {
            #expect(throws: GroveQuestionnaire.Questionnaire.IntegrityError.responseOfInstructionalTask(taskId: "heading", conditionOn: "page")) {
                _ = try GroveQuestionnaire.Questionnaire.validated(metadata: metadata, sections: [
                    .init(id: "section", tasks: [heading]),
                    .init(id: "page", enabledCondition: condition, tasks: [Task(id: "asked", title: "Asked", kind: .boolean)])
                ])
            }
        }
    }

    /// The builders take components and nothing else, and every block has to produce one.
    /// None of these compile:
    ///
    /// ```swift
    /// Section("empty") { }                              // no buildBlock() for an empty block
    /// Section("s") { cough.isTrue }                     // a condition belongs on an item
    /// Section("s") { "Some text" }                      // text needs an Instruction
    /// Section("s") { Section("nested") { cough } }      // sections do not nest
    /// Questionnaire(url: …, version: "1.0.0", language: "en-US", title: …) { cough }         // a questionnaire is built from Sections
    /// ```
    @Test
    func buildersTakeComponentsOnly() {
        let tasks = Screener.questionnaire.sections.flatMap(\.tasks)
        #expect(tasks.map(\.id) == ["consented", "cough", "cough-detail"])
        #expect(tasks.first { $0.id == "cough" }?.groupPath.map(\.id) == ["symptoms"])
    }
}
