//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import GroveQuestionnaire
import ModelsR4

// Core pair orchestration and response-tree traversal stay together; domain validators live in focused extensions.
// The bound rule table uses a
// three-field tuple to remain visibly aligned with the normative Python implementation.
// swiftlint:disable file_types_order


typealias FHIRJSONObject = [String: Any]


@available(iOS 18, macOS 15, watchOS 11, *)
enum PairRules {
    enum URL {
        static let variable = "http://hl7.org/fhir/StructureDefinition/variable"
        static let targetConstraint = "http://hl7.org/fhir/StructureDefinition/targetConstraint"
        static let enableWhenExpression =
            "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
        static let initialExpression =
            "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression"
        static let calculatedExpression =
            "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-calculatedExpression"
        static let minLength = "http://hl7.org/fhir/StructureDefinition/minLength"
        static let minValue = "http://hl7.org/fhir/StructureDefinition/minValue"
        static let maxValue = "http://hl7.org/fhir/StructureDefinition/maxValue"
        static let minQuantity =
            "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-minQuantity"
        static let maxQuantity =
            "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-maxQuantity"
        static let maxDecimalPlaces = "http://hl7.org/fhir/StructureDefinition/maxDecimalPlaces"
        static let unitOption = "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption"
        static let unitValueSet = "http://hl7.org/fhir/StructureDefinition/questionnaire-unitValueSet"
        static let minOccurs = "http://hl7.org/fhir/StructureDefinition/questionnaire-minOccurs"
        static let maxOccurs = "http://hl7.org/fhir/StructureDefinition/questionnaire-maxOccurs"
        static let mimeType = "http://hl7.org/fhir/StructureDefinition/mimeType"
        static let maxSize = "http://hl7.org/fhir/StructureDefinition/maxSize"
        static let itemControl = "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl"
        static let itemControlSystem = "http://hl7.org/fhir/questionnaire-item-control"
        static let optionExclusive =
            "http://hl7.org/fhir/StructureDefinition/questionnaire-optionExclusive"
    }

    private static let completedStatuses: Set<String> = ["amended", "completed"]
    static let expressionURLs: Set<String> = [
        URL.variable,
        URL.enableWhenExpression,
        URL.initialExpression,
        URL.calculatedExpression
    ]
    static let reservedVariables: Set<String> = [
        "context",
        "definition",
        "loinc",
        "qitem",
        "questionnaire",
        "resource",
        "rootResource",
        "sct",
        "target",
        "ucum"
    ]
    static let literalReferenceTypePattern = try? NSRegularExpression(
        pattern: #"(?:^|/)([A-Z][A-Za-z0-9]*)/[^/?#]+(?:/_history/[^/?#]+)?$"#
    )

    static let answerTypes: [String: Set<String>] = [
        "boolean": ["valueBoolean"],
        "decimal": ["valueDecimal"],
        "integer": ["valueInteger"],
        "date": ["valueDate"],
        "dateTime": ["valueDateTime"],
        "time": ["valueTime"],
        "string": ["valueString"],
        "text": ["valueString"],
        "url": ["valueUri"],
        "choice": ["valueCoding"],
        "open-choice": ["valueCoding", "valueString"],
        "attachment": ["valueAttachment"],
        "quantity": ["valueQuantity"]
    ]
    /// The `answerOption.value[x]` types an answer can carry. An answer has no `valueReference` for a choice.
    private static let optionTypes: Set<String> = ["valueCoding", "valueString", "valueInteger", "valueDate", "valueTime"]

    /// The `value[x]` types an answer of the item can have; empty for an item without answers.
    ///
    /// A choice takes the types its `answerOption` list uses, and a Coding when its options come from a ValueSet
    /// or when it lists none. An open choice also takes a string.
    static func answerTypes(of definition: FHIRJSONObject) -> Set<String> {
        let type = definition["type"] as? String ?? ""
        let types = answerTypes[type] ?? []
        guard ["choice", "open-choice"].contains(type),
              let options = definition["answerOption"] as? [FHIRJSONObject], !options.isEmpty else {
            return types
        }
        var listed = Set(options.flatMap(\.keys)).intersection(optionTypes)
        if definition["answerValueSet"] != nil {
            listed.insert("valueCoding")
        }
        return type == "open-choice" ? listed.union(["valueString"]) : listed
    }

    static func issues(
        questionnaire: ModelsR4.Questionnaire,
        response: ModelsR4.QuestionnaireResponse,
        valueSets: [ModelsR4.ValueSet],
        expressionEvaluator: PairExpressionEvaluator?
    ) -> [ValidationIssue] {
        do {
            return issues(
                questionnaire: try object(questionnaire),
                response: try object(response),
                valueSets: try valueSets.map(object),
                expressionEvaluator: expressionEvaluator
            )
        } catch {
            return [
                .init(
                    code: .serialization,
                    path: "Questionnaire/QuestionnaireResponse",
                    message: "Unable to serialize the FHIR validation inputs: \(error)"
                )
            ]
        }
    }

    static func object(_ resource: some Encodable) throws -> FHIRJSONObject {
        try object(parsing: JSONEncoder().encode(resource))
    }

    static func object(parsing data: Data) throws -> FHIRJSONObject {
        guard case let .object(members) = try LosslessJSONValue(parsing: data, maximumDepth: QuestionnaireEnablement.maximumNesting) else {
            throw ContractError.invalidQuestionnaireCanonical("non-object FHIR JSON")
        }
        return members.mapValues(foundationValue)
    }

    static func foundationValue(_ value: LosslessJSONValue) -> Any {
        switch value {
        case let .object(members):
            members.mapValues(foundationValue)
        case let .array(elements):
            elements.map(foundationValue)
        case let .string(string):
            string
        case let .number(digits):
            NSDecimalNumber(string: digits, locale: Locale(identifier: "en_US_POSIX"))
        case let .boolean(boolean):
            boolean
        case .null:
            NSNull()
        }
    }

    // Validation is accumulated before one deterministic sort so callers can compare reports.
    private static func issues(
        questionnaire: FHIRJSONObject,
        response: FHIRJSONObject,
        valueSets: [FHIRJSONObject],
        expressionEvaluator: PairExpressionEvaluator?
    ) -> [ValidationIssue] {
        validated(questionnaire: questionnaire, response: response, valueSets: valueSets, expressionEvaluator: expressionEvaluator)
            .issues
            .sorted {
                ($0.path, $0.code.rawValue, $0.severity.rawValue, $0.message)
                    < ($1.path, $1.code.rawValue, $1.severity.rawValue, $1.message)
            }
    }

    /// The pair's checks, with their issues in the order they were found.
    static func validated( // swiftlint:disable:this function_body_length
        questionnaire: FHIRJSONObject,
        response: FHIRJSONObject,
        valueSets: [FHIRJSONObject],
        expressionEvaluator: PairExpressionEvaluator?
    ) -> PairContext {
        var issues: [ValidationIssue] = []
        validateProfile(
            in: questionnaire,
            expected: Profile.groveQuestionnaire.value?.url.absoluteString,
            code: .questionnaireProfile,
            path: "Questionnaire.meta.profile",
            issues: &issues
        )
        validateProfile(
            in: response,
            expected: Profile.groveQuestionnaireResponse.value?.url.absoluteString,
            code: .responseProfile,
            path: "QuestionnaireResponse.meta.profile",
            issues: &issues
        )

        let questionnaireURL = questionnaire["url"] as? String ?? ""
        let questionnaireVersion = questionnaire["version"] as? String ?? ""
        let expectedCanonical = "\(questionnaireURL)|\(questionnaireVersion)"
        if !ContractRules.isValidQuestionnaireURL(questionnaireURL)
            || !ContractRules.isSemanticVersion(questionnaireVersion) {
            issues.append(.init(
                code: .questionnaireCanonical,
                path: "Questionnaire.url",
                message: "Questionnaire requires an exact HTTP(S) canonical URL and Semantic Versioning 2.0.0 version."
            ))
        }
        if response["questionnaire"] as? String != expectedCanonical {
            issues.append(.init(
                code: .questionnaireCanonical,
                path: "QuestionnaireResponse.questionnaire",
                message: "Expected the exact versioned canonical '\(expectedCanonical)'."
            ))
        }
        validateSubjectType(questionnaire: questionnaire, response: response, issues: &issues)
        validateLanguage(questionnaire: questionnaire, response: response, issues: &issues)
        if response["status"] as? String == "entered-in-error" {
            issues.append(.init(
                code: .responseEnteredInError,
                path: "QuestionnaireResponse.status",
                message: "An entered-in-error response must not be accepted as answer data."
            ))
        }
        if !isCompleteIdentifier(response["identifier"]) {
            issues.append(.init(
                code: .responseIdentifier,
                path: "QuestionnaireResponse.identifier",
                message: "A complete business identifier with system and value is required."
            ))
        }

        var targetConstraintKeys: Set<String> = []
        validateExpressionScope(
            questionnaire,
            path: "Questionnaire",
            targetConstraintKeys: &targetConstraintKeys,
            issues: &issues
        )
        validateItemExpressionShapes(
            questionnaire["item"] as? [FHIRJSONObject] ?? [],
            path: "Questionnaire.item",
            targetConstraintKeys: &targetConstraintKeys,
            issues: &issues
        )

        let definitions = questionnaire["item"] as? [FHIRJSONObject] ?? []
        let rules = PairEnableWhenRules(definitions: definitions)
        validateCodingSystems(definitions, path: "Questionnaire.item", issues: &issues)
        var allDefinitionIDs: Set<ExactText> = []
        collectDefinitionIDs(definitions, into: &allDefinitionIDs)
        var context = PairContext(
            allDefinitionIDs: allDefinitionIDs,
            allAnswers: questionnaireAnswerValues(response),
            rules: rules,
            occurrences: PairOccurrences(rules: rules.compiled, layout: PairLayout(rules), response: response["item"]) { item, path in
                expressionResult(of: rules.items[item], at: path, using: expressionEvaluator)
            },
            resolver: .init(valueSets: valueSets),
            completed: completedStatuses.contains(response["status"] as? String ?? ""),
            expressionEvaluator: expressionEvaluator,
            issues: issues
        )
        if let limit = context.occurrences.limit {
            let reason = switch limit {
            case .occurrences: "The response places more than \(EnablementBudget.maximumOccurrences) items"
            case .steps, .conditionResults: "Evaluating the enablement of the response takes too much work"
            }
            context.issues.append(.init(
                code: .enableWhenEvaluation,
                path: "QuestionnaireResponse.item",
                message: "\(reason), so its items and constraints are not checked."
            ))
        } else {
            context.validateContainer(
                items: rules.compiled.roots,
                responses: response["item"] as? [FHIRJSONObject] ?? [],
                path: "QuestionnaireResponse.item",
                place: .init(parent: nil, answerIndex: nil)
            )
            context.requireTargetConstraintEvaluation(
                in: questionnaire,
                path: "QuestionnaireResponse"
            )
        }
        return context
    }
}

@available(iOS 18, macOS 15, watchOS 11, *)
struct PairContext {
    let allDefinitionIDs: Set<ExactText>
    let allAnswers: [ExactText: [Any]]
    let rules: PairEnableWhenRules
    let occurrences: PairOccurrences
    let resolver: ValueSetResolver
    let completed: Bool
    let expressionEvaluator: PairExpressionEvaluator?
    var issues: [ValidationIssue]
    /// The linkIds of the items reported as undecidable, in the order they were checked.
    var undecided: [String] = []
    var indexedOptions: [Int: PairRules.InlineOptions] = [:] // By item, for inlineOptions(of:).

    // The explicit recursion mirrors QuestionnaireResponse's group and answer contexts.
    /// - parameter place: The occurrence and answer the items lie beneath; `nil` where they are not evaluated, such as
    ///   beneath an answer that does not count.
    mutating func validateContainer(
        items: [Int],
        responses: [FHIRJSONObject],
        path: String,
        place: PairOccurrences.Place?
    ) {
        let actual = entries(of: items, in: responses, path: path)
        for item in items {
            guard let linkID = rules.items[item].linkID else {
                continue
            }
            let instances = place.map { occurrences.instances(of: item, at: $0) } ?? []
            let entries = actual[ExactText(linkID)] ?? []
            validateEnablement(of: item, linkID: linkID, entries: entries, instances: instances, path: path)
            for (position, entry) in entries.enumerated() {
                // A further instance of a non-repeating item is reported as a duplicate and shares the first instance's state.
                // The items inside a duplicate instance have no occurrence of their own and are not evaluated.
                let shared = position < instances.count ? instances[position] : instances.first
                validateItem(
                    item,
                    response: entry.value,
                    path: entry.path,
                    isEnabled: shared.map { occurrences.state(of: $0) } == .enabled,
                    occurrence: position < instances.count ? instances[position] : nil
                )
            }
            // What lies beneath an omitted item that is not disabled is reported too, such as a failing expression; whether
            // something is missing there only when the response is completed.
            if entries.isEmpty, let instance = instances.first, occurrences.state(of: instance) != .disabled {
                let omitted = PairOccurrences.omittedPath(of: linkID, in: path)
                if rules.items[item].type == "group" {
                    validateContainer(
                        items: rules.compiled.items[item].children,
                        responses: [],
                        path: "\(omitted).item",
                        place: .init(parent: instance, answerIndex: nil)
                    )
                } else {
                    validateDisplays(of: item, path: omitted, occurrence: instance)
                }
            }
        }
    }

    /// The response items by their linkId, reporting each that does not belong here or appears too often.
    private mutating func entries(
        of items: [Int],
        in responses: [FHIRJSONObject],
        path: String
    ) -> [ExactText: [(value: FHIRJSONObject, path: String)]] {
        var expected: [ExactText: FHIRJSONObject] = [:]
        for item in items {
            if let linkID = rules.items[item].linkID.map(ExactText.init), expected[linkID] == nil {
                expected[linkID] = rules.items[item].definition
            }
        }
        var actual: [ExactText: [(value: FHIRJSONObject, path: String)]] = [:]
        for (index, response) in responses.enumerated() {
            let itemPath = "\(path)[\(index)]"
            guard let linkID = (response["linkId"] as? String).map(ExactText.init),
                  expected[linkID] != nil else {
                let linkID = response["linkId"] as? String ?? ""
                issues.append(.init(
                    code: allDefinitionIDs.contains(ExactText(linkID)) ? .itemMisplaced : .itemUnknown,
                    path: "\(itemPath).linkId",
                    message: "Item '\(linkID)' is not valid in this response context."
                ))
                continue
            }
            actual[linkID, default: []].append((response, itemPath))
        }

        // A repeating group is represented by one response item for each of its instances.
        for (linkID, entries) in actual where entries.count > 1
            && !(expected[linkID]?["type"] as? String == "group" && expected[linkID]?["repeats"] as? Bool == true) {
            issues.append(.init(
                code: .itemDuplicate,
                path: path,
                message: "Item '\(entries[0].value["linkId"] as? String ?? "")' appears more than once in one response context."
            ))
        }
        return actual
    }

    /// Omitted text is never an issue: a response rendered in a translation leaves it out.
    private mutating func validateText(definition: FHIRJSONObject, response: FHIRJSONObject, path: String) {
        if let text = response["text"] as? String, text != definition["text"] as? String {
            issues.append(.init(
                code: .itemText,
                path: "\(path).text",
                message: "Response text must equal the Questionnaire item's base text."
            ))
        }
    }

    private mutating func validateItem(
        _ item: Int,
        response: FHIRJSONObject,
        path: String,
        isEnabled: Bool,
        occurrence: Int?
    ) {
        let definition = rules.items[item].definition
        validateText(definition: definition, response: response, path: path)
        let itemType = definition["type"] as? String ?? ""
        let answers = response["answer"] as? [FHIRJSONObject] ?? []
        if ["group", "display"].contains(itemType), !answers.isEmpty {
            issues.append(.init(
                code: .answerType,
                path: "\(path).answer",
                message: "A \(itemType) item cannot carry answers."
            ))
        } else if PairRules.answerTypes[itemType] != nil {
            validateAnswerConstraints(definition: definition, inlineOptions: inlineOptions(of: item), answers: answers, path: path)
            if completed,
               definition["required"] as? Bool == true,
               isEnabled,
               answers.isEmpty {
                issues.append(.init(
                    code: .requiredItem,
                    path: path,
                    message: "A required enabled item must carry an answer."
                ))
            }
        }

        let directChildren = response["item"] as? [FHIRJSONObject] ?? []
        if !directChildren.isEmpty, itemType != "group" {
            issues.append(.init(
                code: .itemNesting,
                path: "\(path).item",
                message: "Question children belong beneath the answer that supplies their context."
            ))
        }
        validateChildren(of: item, response: response, path: path, occurrence: occurrence)
    }

    private mutating func validateChildren(of item: Int, response: FHIRJSONObject, path: String, occurrence: Int?) {
        let children = rules.compiled.items[item].children
        if rules.items[item].type == "group" {
            validateContainer(
                items: children,
                responses: response["item"] as? [FHIRJSONObject] ?? [],
                path: "\(path).item",
                place: occurrence.map { .init(parent: $0, answerIndex: nil) }
            )
        } else {
            var counted = (occurrence.map { occurrences.countedAnswers(of: $0) } ?? [])[...]
            var answerIndex = 0
            for (index, answer) in (response["answer"] as? [FHIRJSONObject] ?? []).enumerated() {
                var place: PairOccurrences.Place?
                if counted.first == index {
                    counted.removeFirst()
                    place = .init(parent: occurrence, answerIndex: answerIndex)
                    answerIndex += 1
                }
                validateContainer(
                    items: children,
                    responses: answer["item"] as? [FHIRJSONObject] ?? [],
                    path: "\(path).answer[\(index)].item",
                    place: place
                )
            }
            if answerIndex == 0, let occurrence, occurrences.state(of: occurrence) != .disabled {
                validateDisplays(of: item, path: path, occurrence: occurrence)
            }
        }
    }

    /// Reports the displays beneath a question without a counted answer: a display is shown with its question while its
    /// own conditions hold, so its enablement does not wait for an answer. They lie in the question's one slot.
    private mutating func validateDisplays(of item: Int, path: String, occurrence: Int) {
        let place = PairOccurrences.Place(parent: occurrence, answerIndex: 0)
        for display in rules.compiled.items[item].children where rules.items[display].type == "display" {
            guard let linkID = rules.items[display].linkID else {
                continue
            }
            // A display is never answered, so it is not reported as missing here, where it was not checked before.
            validateEnablement(
                of: display,
                linkID: linkID,
                entries: [],
                instances: occurrences.instances(of: display, at: place),
                path: "\(path).answer.item",
                reportsMissing: false
            )
        }
    }
}
