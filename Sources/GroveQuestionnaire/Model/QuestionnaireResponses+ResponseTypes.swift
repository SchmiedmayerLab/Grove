//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable missing_docs file_length

public import Foundation
public import GroveFoundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// Storage container for task responses.
    ///
    /// This type stores response values collected for Tasks within a ``Questionnaire``.
    ///
    /// While a ``QuestionnaireResponses`` instance represents an entire questionnaire, within that there exist multiple ``Responses`` objects: one for each.
    /// For example, the root-level instance (``QuestionnaireResponses/responses``) represents the responses collected for root-level tasks within the questionnaire.
    /// If a task contains nested follow-up tasks, the task's ``Response`` will contain a nested ``Responses`` object, representing the responses to the nested, inner tasks.
    ///
    /// ## Topics
    ///
    /// ### Initializers
    /// - ``init()``
    ///
    /// ### Subscripts
    /// - ``subscript(_:)-(Questionnaire.Task.ID)->QuestionnaireResponses.Response``
    /// - ``subscript(_:)-(QuestionnaireResponses.ResponsePath)->QuestionnaireResponses.Response``
    /// - ``subscript(_:)-(QuestionnaireResponses.ResponsesPath)->QuestionnaireResponses.Responses``
    ///
    /// ### See Also
    /// - ``Response``
    public struct Responses: Hashable, Sendable {
        fileprivate var storage: Storage = [:]
        
        /// Creates an empty responses container.
        public init() {}
        
        /* private-but-testable */ init(_ entries: Storage) {
            self.storage = entries
        }
        
        /// Returns a new  ``Responses`` instance, with all empty fields and values removed, and whether anything was removed.
        ///
        /// A response without a value goes with its nested responses, and a container that holds nothing goes as well. The
        /// containers and responses still to visit are kept in an array, so that deep nesting cannot overflow the stack;
        /// whether anything changed is recorded on the way, since comparing the trees would follow their depth.
        func sanitized() -> (responses: Responses, isChanged: Bool) {
            /// A container whose responses are visited in turn, or a response whose nested containers are, with what
            /// remains of those visited so far.
            struct Frame {
                /// The response's key in its container and its value; `nil` for a container.
                let response: (key: Questionnaire.Task.ID, value: Response.Value)?
                let entries: [(key: Questionnaire.Task.ID, value: Response)]
                let nested: [(key: Response.NestedResponseIdentifier, value: Responses)]
                var index = 0
                var keptEntries: Storage = [:]
                var keptNested: [Response.NestedResponseIdentifier: Responses] = [:]
            }
            var stack = [Frame(response: nil, entries: Array(storage), nested: [])]
            var result = Responses()
            var isChanged = false
            while let top = stack.indices.last {
                if let response = stack[top].response {
                    guard stack[top].index < stack[top].nested.count else {
                        let sanitized = Response(value: response.value, nestedResponses: stack[top].keptNested)
                        stack.removeLast()
                        stack[stack.count - 1].keptEntries[response.key] = sanitized
                        continue
                    }
                    let container = stack[top].nested[stack[top].index].value
                    stack.append(Frame(response: nil, entries: Array(container.storage), nested: []))
                } else {
                    guard stack[top].index < stack[top].entries.count else {
                        let kept = stack[top].keptEntries
                        stack.removeLast()
                        if let parent = stack.indices.last {
                            // The container was the nested one at the parent's index.
                            let option = stack[parent].nested[stack[parent].index].key
                            stack[parent].keptNested[option] = kept.isEmpty ? nil : Responses(kept)
                            isChanged = isChanged || kept.isEmpty
                            stack[parent].index += 1
                        } else {
                            result = Responses(kept)
                        }
                        continue
                    }
                    let (key, response) = stack[top].entries[stack[top].index]
                    stack[top].index += 1
                    if !response.value.isEmpty {
                        // A response with a value has to be kept; its nested containers are visited first.
                        stack.append(Frame(response: (key, response.value), entries: [], nested: Array(response.nestedResponses)))
                    } else {
                        isChanged = true
                    }
                }
            }
            return (result, isChanged)
        }
        
        /// Accesses the response for a task within the questionnaire.
        public subscript(key: Questionnaire.Task.ID) -> Response {
            get {
                storage[key] ?? .init(value: .none)
            }
            set {
                if newValue.value.isEmpty {
                    storage[key] = nil
                } else {
                    storage[key] = newValue
                }
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses.Responses: Collection {
    @_documentation(visibility: internal)
    public typealias Storage = [Questionnaire.Task.ID: QuestionnaireResponses.Response]
    public typealias Element = Storage.Element
    public typealias Index = Storage.Index
    
    public var startIndex: Index {
        storage.startIndex
    }
    public var endIndex: Index {
        storage.endIndex
    }
    
    public func index(after idx: Index) -> Index {
        storage.index(after: idx)
    }
    
    public subscript(position: Index) -> Element {
        storage[position]
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// A custom value collected in response to a question within a questionnaire.
    public protocol CustomResponseValueProtocol: Hashable, Sendable, SendableMetatype {
        /// Whether the value currently does not contain a response.
        var isEmpty: Bool { get }
        
        /// Creates a new, empty instance of the type.
        init()
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// A response that was collected for some task within a questionnaire.
    ///
    /// ## Topics
    ///
    /// ### Instance Properties
    /// - ``value``
    /// - ``nestedResponses``
    ///
    /// ### Supporting Types
    /// - ``Value``
    /// - ``NestedResponseIdentifier``
    public struct Response: Hashable, Sendable {
        /// The actual value of a response (or the lack thereof)
        ///
        /// ## Topics
        ///
        /// ### Value Kinds
        /// - ``none``
        /// - ``string(_:)``
        /// - ``bool(_:)``
        /// - ``date(_:)``
        /// - ``number(_:)``
        /// - ``choice(_:)``
        /// - ``attachments(_:)``
        /// - ``custom(_:)``
        public enum Value: Hashable, Sendable {
            /// The lack of a response
            case none
            case string(String)
            case bool(Bool)
            /// A date, a time of day, or both, in the Gregorian calendar of FHIR's `date`, `time` and `dateTime`,
            /// whichever calendar the participant reads dates in. A date and time may carry the `timeZone` it was
            /// given in; one without reads in the device's zone.
            ///
            /// `secondFraction` holds the digits after the second's decimal point as written, trailing zeros included,
            /// as a FHIR answer states them; when it is empty, the nanosecond of the components states the fraction.
            /// Only a value with a time of day has a fraction: a time with an hour, or a date and time with a full date
            /// and an hour. Digits given for another value make it no answer FHIR can write; a nanosecond there is left
            /// out.
            case date(DateComponents, secondFraction: String = "")
            case number(Double)
            /// A number paired with the participant-chosen unit code (FHIR `unitOption`).
            case quantity(Double, unitCode: String)
            case choice(ChoiceResponse)
            case attachments([CollectedAttachment])
            case custom(any CustomResponseValueProtocol)
            
            public static func == (lhs: Self, rhs: Self) -> Bool { // swiftlint:disable:this cyclomatic_complexity
                switch lhs {
                case .none:
                    return switch rhs {
                    case .none: true
                    default: false
                    }
                case .string(let lhs):
                    return switch rhs {
                    case .string(lhs): true
                    default: false
                    }
                case .bool(let lhs):
                    return switch rhs {
                    case .bool(lhs): true
                    default: false
                    }
                case let .date(lhs, lhsFraction):
                    return switch rhs {
                    case .date(lhs, lhsFraction): true
                    default: false
                    }
                case .number(let lhs):
                    return switch rhs {
                    case .number(lhs): true
                    default: false
                    }
                case let .quantity(lhsValue, lhsUnit):
                    return switch rhs {
                    case .quantity(lhsValue, lhsUnit): true
                    default: false
                    }
                case .choice(let lhs):
                    return switch rhs {
                    case .choice(lhs): true
                    default: false
                    }
                case .attachments(let lhs):
                    return switch rhs {
                    case .attachments(lhs): true
                    default: false
                    }
                case .custom(let lhs):
                    return switch rhs {
                    case .custom(let rhs):
                        lhs.isEqual(to: rhs)
                    default:
                        false
                    }
                }
            }
            
            public func hash(into hasher: inout Hasher) {
                switch self {
                case .none:
                    hasher.combine(ObjectIdentifier(Never.self))
                case .string(let value):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    hasher.combine(value)
                case .bool(let value):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    hasher.combine(value)
                case let .date(value, secondFraction):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    hasher.combine(value)
                    hasher.combine(secondFraction)
                case .number(let value):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    hasher.combine(value)
                case let .quantity(value, unitCode):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    hasher.combine(value)
                    hasher.combine(unitCode)
                case .choice(let value):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    hasher.combine(value)
                case .attachments(let value):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    hasher.combine(value)
                case .custom(let value):
                    hasher.combine(ObjectIdentifier(type(of: value)))
                    value.hash(into: &hasher)
                }
            }
        }
        
        /// Specifies a nested responses container's context.
        ///
        /// For example, for a multiple-choice question with nested follow-up questions, this would associate each option's follow-up responses with the option identifier.
        public enum NestedResponseIdentifier: Hashable, Sendable {
            case choiceOption(Questionnaire.Task.Kind.ChoiceConfig.Option.ID)
        }
        
        /// The response's value.
        public var value: Value
        
        /// Nested responses that were collected for sub-tasks nested within this task.
        ///
        /// - Important: This property may only be used if ``value`` is not ``Value/none``
        public var nestedResponses: [NestedResponseIdentifier: Responses]
        
        package init(value: Value, nestedResponses: [NestedResponseIdentifier: Responses] = [:]) {
            self.value = value
            self.nestedResponses = nestedResponses
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    public struct ChoiceResponse: Hashable, Sendable {
        public typealias Option = Questionnaire.Task.Kind.ChoiceConfig.Option
        
        /// The currently selected options.
        public private(set) var selectedOptions: Set<Option.ID>
        public package(set) var freeTextOtherResponse: String?
        
        var isEmpty: Bool {
            selectedOptions.isEmpty && freeTextOtherResponse == nil
        }
        
        package var didSelectFreeTextOtherOption: Bool {
            get {
                freeTextOtherResponse != nil
            }
            set {
                switch (didSelectFreeTextOtherOption, newValue) {
                case (false, false), (true, true):
                    return
                case (true, false):
                    freeTextOtherResponse = nil
                case (false, true):
                    freeTextOtherResponse = ""
                }
            }
        }
        
        package init(selectedOptions: Set<Option.ID>, freeTextOtherResponse: String? = nil) {
            self.selectedOptions = selectedOptions
            self.freeTextOtherResponse = freeTextOtherResponse
        }
        
        package func didSelect(_ optionId: Option.ID) -> Bool {
            selectedOptions.contains(optionId)
        }
        
        package mutating func select(_ optionId: Option.ID) {
            if !selectedOptions.contains(optionId) {
                selectedOptions.insert(optionId)
            }
        }

        /// Selects an option, applying `questionnaire-optionExclusive` semantics:
        /// selecting an exclusive option clears all other selections (and the free-text
        /// "other" response); selecting any option clears exclusive selections. A selected token counts as the option it
        /// names, such as by its code, and an answer listed twice is exclusive as its first option states.
        package mutating func select(_ optionId: Option.ID, in config: Questionnaire.Task.Kind.ChoiceConfig) {
            let tokens = ChoiceOptionTokens(config.options)
            func isExclusive(_ token: String) -> Bool {
                if case .option(let position) = tokens.match(token) { config.options[position].isExclusive } else { false }
            }
            if isExclusive(optionId) {
                selectedOptions = [optionId]
                freeTextOtherResponse = nil
            } else {
                selectedOptions = selectedOptions.filter { !isExclusive($0) }
                selectedOptions.insert(optionId)
            }
        }

        package mutating func deselect(_ optionId: Option.ID) {
            selectedOptions.remove(optionId)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses.Responses {
    /// The responses along a valid path: after each task the response, after each option the container.
    private enum Step {
        case container(QuestionnaireResponses.Responses)
        case response(QuestionnaireResponses.Response)
    }

    /// Reads the responses along the path in a loop, so that a deep path cannot overflow the stack; an absent response is
    /// one without a value, and an absent container is empty.
    private func steps(along path: some Collection<QuestionnaireResponses.ResponsePathComponent>) -> [Step] {
        var steps = [Step.container(self)]
        for component in path {
            switch (component, steps[steps.count - 1]) {
            case let (.task(taskId), .container(responses)):
                steps.append(.response(responses[taskId]))
            case let (.choiceOption(optionId), .response(response)):
                steps.append(.container(response.nestedResponses[.choiceOption(optionId), default: .init()]))
            default:
                fatalError("Invalid path \(Array(path))")
            }
        }
        return steps
    }

    /// Replaces what the path leads to with `last` and writes each changed step back into the one before it, in a loop.
    private mutating func replace(along path: some Collection<QuestionnaireResponses.ResponsePathComponent>, with last: Step) {
        var steps = steps(along: path)
        steps[steps.count - 1] = last
        for component in path.reversed() {
            // Each step is taken out before it changes, so that it is not copied.
            let changed = steps.removeLast()
            switch (component, steps.removeLast(), changed) {
            case let (.task(taskId), .container(responses), .response(response)):
                var responses = responses
                responses[taskId] = response
                steps.append(.container(responses))
            case let (.choiceOption(optionId), .response(response), .container(responses)):
                var response = response
                response.nestedResponses[.choiceOption(optionId)] = responses
                steps.append(.response(response))
            default:
                fatalError("Invalid path \(Array(path))")
            }
        }
        guard case .container(let responses) = steps[0] else {
            fatalError("Invalid path \(Array(path))")
        }
        self = responses
    }

    /// Accesses a nested ``QuestionnaireResponses/Responses`` instance, at the specified path.
    public subscript(path: QuestionnaireResponses.ResponsesPath) -> QuestionnaireResponses.Responses {
        get { self[responsesPath: path] }
        set { self[responsesPath: path] = newValue }
    }
    
    /// Accesses a nested ``QuestionnaireResponses/Response`` instance, at the specified path.
    public subscript(path: QuestionnaireResponses.ResponsePath) -> QuestionnaireResponses.Response {
        get { self[responsePath: path] }
        set { self[responsePath: path] = newValue }
    }
    
    fileprivate subscript(responsesPath path: some Collection<QuestionnaireResponses.ResponsesPath.Element>) -> QuestionnaireResponses.Responses {
        get {
            guard case .container(let responses) = steps(along: path).last else {
                fatalError("Invalid path \(Array(path))")
            }
            return responses
        }
        set {
            replace(along: path, with: .container(newValue))
        }
    }

    fileprivate subscript(responsePath path: some Collection<QuestionnaireResponses.ResponsePath.Element>) -> QuestionnaireResponses.Response {
        get {
            guard case .response(let response) = steps(along: path).last else {
                fatalError("Invalid path \(Array(path))")
            }
            return response
        }
        set {
            replace(along: path, with: .response(newValue))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses.Response.Value {
    public var boolValue: Bool? { // swiftlint:disable:this discouraged_optional_boolean
        get { if case .bool(let value) = self { value } else { nil } }
        set { self = newValue.map { Self.bool($0) } ?? .none }
    }
    
    public var stringValue: String? {
        get { if case .string(let value) = self { value } else { nil } }
        set { self = newValue.map { Self.string($0) } ?? .none }
    }
    
    /// The components of a date, with the nanosecond of its fraction; digits beyond the ninth are left out.
    public var dateValue: DateComponents? {
        get { if case let .date(value, secondFraction) = self { value.withNanosecond(of: secondFraction) } else { nil } }
        set { self = newValue.map { Self.date($0) } ?? .none }
    }
    
    public var numberValue: Double? {
        get {
            switch self {
            case .number(let value):
                value
            case .quantity(let value, unitCode: _):
                value
            default:
                nil
            }
        }
        set { self = newValue.map { Self.number($0) } ?? .none }
    }

    /// The number and participant-chosen unit code of a ``quantity(_:unitCode:)`` response.
    public var quantityValue: (value: Double, unitCode: String)? {
        get { if case let .quantity(value, unitCode) = self { (value, unitCode) } else { nil } }
        set { self = newValue.map { Self.quantity($0.value, unitCode: $0.unitCode) } ?? .none }
    }
    
    /// - Important: Assigning this property will unconditionally turn this `ResponseValue` into a choice question response value,
    ///     regardless of the actual kind of the task to which the response belongs.
    public var choiceValue: QuestionnaireResponses.ChoiceResponse {
        get { if case .choice(let value) = self { value } else { .init(selectedOptions: []) } }
        set { self = .choice(newValue) }
    }
    
    public var attachmentsValue: [QuestionnaireResponses.CollectedAttachment]? { // swiftlint:disable:this discouraged_optional_collection
        get { if case .attachments(let value) = self { value } else { nil } }
        set { self = newValue.map { Self.attachments($0) } ?? .none }
    }
    
    public subscript<T: QuestionnaireResponses.CustomResponseValueProtocol>(
        asCustomTypeA type: T.Type
    ) -> T? {
        get { if case .custom(let value) = self { value as? T } else { nil } }
        set { self = newValue.map { Self.custom($0) } ?? .none }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses.Response.Value {
    public var isEmpty: Bool {
        switch self {
        case .none:
            true
        case .string(let string):
            string.isEmpty
        case .bool:
            false
        case let .date(components, secondFraction):
            // Digits of a fraction without any field are a value FHIR cannot write, which is refused, not dropped.
            secondFraction.isEmpty && [Calendar.Component.year, .month, .day, .hour, .minute, .second].allSatisfy {
                components.value(for: $0) == nil
            }
        case .number, .quantity:
            false
        case .choice(let choiceResponse):
            choiceResponse.isEmpty
        case .attachments(let attachments):
            attachments.isEmpty
        case .custom(let value):
            value.isEmpty
        }
    }
}


// MARK: File Attachments

@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    public final class CollectedAttachment: Hashable, Identifiable, Sendable {
        private static let tmpDir = URL.temporaryDirectory.appending(path: "org.grovealliance.questionnaire.tmpAttachment")
        
        public let id = UUID()
        public let filename: String
        /// A temporary file url where the attachment is stored.
        ///
        /// - Important: This file will automatically be deleted when the attachment object gets deallocated.
        public let url: URL
        /// The attachment's file size, in bytes
        public let size: UInt64?
        
        /// The attachment's MIME type, as carried by a FHIR `Attachment.contentType`.
        public let contentType: MIMEType?

        /// Creates a new attachment by copying the file at a URL.
        ///
        /// - Parameter contentType: The attachment's MIME type. Defaults to the type recorded for the file
        ///   by the platform, which only Apple platforms can supply — pass it explicitly off-platform.
        package init(url inputUrl: URL, contentType: MIMEType? = nil) throws {
            #if canImport(Darwin)
            // A picked file arrives security-scoped; only Apple platforms have the scope to claim.
            let needsToReleaseScopedResourceThing = inputUrl.startAccessingSecurityScopedResource()
            defer {
                if needsToReleaseScopedResourceThing {
                    inputUrl.stopAccessingSecurityScopedResource()
                }
            }
            #endif
            self.filename = inputUrl.lastPathComponent
            self.url = Self.tmpDir
                .appending(component: id.uuidString)
                .appendingPathExtension(inputUrl.pathExtension)
            try FileManager.default.createDirectory(at: Self.tmpDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: inputUrl, to: self.url)
            self.size = try FileManager.default.attributesOfItem(atPath: self.url.path)[FileAttributeKey.size] as? UInt64
            self.contentType = contentType ?? Self.recordedContentType(of: inputUrl)
        }

        private static func recordedContentType(of url: URL) -> MIMEType? {
            #if canImport(UniformTypeIdentifiers)
            (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType.flatMap(MIMEType.init)
            #else
            nil
            #endif
        }

        public static func == (lhs: CollectedAttachment, rhs: CollectedAttachment) -> Bool {
            lhs.id == rhs.id
        }
        
        public func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
        
        deinit {
            try? FileManager.default.removeItem(at: url)
        }
    }
}


extension Equatable {
    internal func isEqual(to other: Any) -> Bool {
        if let other = other as? Self {
            self == other
        } else {
            false
        }
    }
}
