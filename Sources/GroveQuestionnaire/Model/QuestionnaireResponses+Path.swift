//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    public enum ResponsePathComponent: Hashable, CustomStringConvertible, Sendable {
        case task(Questionnaire.Task.ID)
        case choiceOption(Questionnaire.Task.Kind.ChoiceConfig.Option.ID)
        
        fileprivate enum Kind: Equatable {
            /// A path (component) that, when evaluated, points to a container of multiple responses
            /// (i.e., a ``QuestionnaireResponses/Responses`` instance).
            case responsesContainer
            /// A path (component) that, when evaluated, points to a specific single ``QuestionnaireResponses/Response`` value.
            case singleResponse
        }
        
        public var description: String {
            switch self {
            case .task(let taskId):
                "task(\(taskId))"
            case .choiceOption(let optionId):
                "choiceOption(\(optionId))"
            }
        }
    }
    
    /// A path to a specific responses container within the questionnaire.
    public struct ResponsesPath: Hashable, RandomAccessCollection, Sendable {
        let components: [ResponsePathComponent]
        
        public var startIndex: Int {
            components.startIndex
        }
        public var endIndex: Int {
            components.endIndex
        }

        /// The response and option whose container this is; `nil` for the outermost container.
        package var container: (response: ResponsePath, optionId: Questionnaire.Task.Kind.ChoiceConfig.Option.ID)? {
            guard case .choiceOption(let optionId) = components.last else {
                return nil
            }
            return (ResponsePath(valid: Array(components.dropLast())), optionId)
        }
        
        init() {
            self.init(EmptyCollection())
        }
        
        fileprivate init(_ path: some Collection<ResponsePathComponent>) {
            precondition(QuestionnaireResponses.validate(path: path) == .responsesContainer)
            components = Array(path)
        }

        /// A path known to lead to a container, such as one path with a task and an option appended to another.
        fileprivate init(valid components: [ResponsePathComponent]) {
            self.components = components
        }
        
        package func appending(taskId: Questionnaire.Task.ID) -> ResponsePath {
            ResponsePath(valid: components + [.task(taskId)])
        }
        
        package func appending(_ other: ResponsesPath) -> ResponsesPath {
            ResponsesPath(valid: components + other.components)
        }
        
        public subscript(position: Int) -> ResponsePathComponent {
            components[position]
        }
    }
    
    
    /// A path to a specific response within the questionnaire.
    ///
    /// For a response to a regular task, the path only has a single component: the path's id.
    /// For a response to a follow-up question that is nested within a task, the path consists of the parent task's id and the choice option id.
    public struct ResponsePath: Hashable, RandomAccessCollection, Sendable {
        let components: [ResponsePathComponent]
        
        public var startIndex: Int {
            components.startIndex
        }
        public var endIndex: Int {
            components.endIndex
        }

        /// The container that holds the response.
        package var container: ResponsesPath {
            ResponsesPath(valid: Array(components.dropLast()))
        }
        
        package init(taskId: Questionnaire.Task.ID) {
            self.init(CollectionOfOne(.task(taskId)))
        }
        
        fileprivate init(_ path: some Collection<ResponsePathComponent>) {
            precondition(QuestionnaireResponses.validate(path: path) == .singleResponse)
            components = Array(path)
        }

        /// A path known to lead to a response, such as a container's path with a task appended.
        fileprivate init(valid components: [ResponsePathComponent]) {
            self.components = components
        }
        
        package func appending(choiceOption optionId: Questionnaire.Task.Kind.ChoiceConfig.Option.ID) -> ResponsesPath {
            ResponsesPath(valid: components + [.choiceOption(optionId)])
        }
        
        public subscript(position: Int) -> ResponsePathComponent {
            components[position]
        }
    }
    
    
    /// What the path leads to: a task selects a response from a container, and an option selects a nested container from a
    /// response. The components are checked in a loop, so that a deep path cannot overflow the stack.
    private static func validate(path: some Collection<ResponsePathComponent>) -> ResponsePathComponent.Kind {
        var current = ResponsePathComponent.Kind.responsesContainer
        for component in path {
            switch (current, component) {
            case (.responsesContainer, .task):
                current = .singleResponse
            case (.singleResponse, .choiceOption):
                // Valid only if the response is one of a choice task, which is not checked here.
                current = .responsesContainer
            case (.responsesContainer, .choiceOption):
                preconditionFailure("Invalid path: choiceOption can only be used within a task! (\(Array(path)))")
            case (.singleResponse, .task):
                preconditionFailure("Invalid path: task can only be used within a responses container! (\(Array(path)))")
            }
        }
        return current
    }
}
