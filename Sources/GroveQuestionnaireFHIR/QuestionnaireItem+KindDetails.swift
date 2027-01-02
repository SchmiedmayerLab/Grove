//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireItem {
    /// Writes what is specific to the question kind: its bounds, units, options and attachment limits.
    mutating func applyKindDetails(
        of task: GroveQuestionnaire.Questionnaire.Task,
        using context: FHIRExportContext,
        extensions: inout [Extension]
    ) throws {
        switch task.kind.variant {
        case .freeText(let config):
            if let maxLength = config.maxLength {
                self.maxLength = FHIRPrimitive(FHIRInteger(Int32(clamping: maxLength)))
            }
            extensions += config.fhirExtensions()
        case .numeric(let config):
            extensions += try config.fhirExtensions(forTaskWithId: task.id, using: context)
        case .dateTime(let config):
            extensions += try config.boundExtensions(forTaskWithId: task.id)
        case .choice(let config):
            try applyChoiceDetails(config, of: task, extensions: &extensions)
        case .fileAttachment(let config):
            self.repeats = config.allowsMultipleSelection ? FHIRPrimitive(FHIRBool(true)) : nil
            if let maxSize = config.maxSize {
                extensions.append(Extension(
                    url: "http://hl7.org/fhir/StructureDefinition/maxSize",
                    value: .decimal(FHIRPrimitive(FHIRDecimal(Decimal(maxSize))))
                ))
            }
        case .custom(let questionKind, config: _):
            // `itemType(for:)` already refused a kind without FHIR encoding support.
            if let questionKind = questionKind as? any QuestionKindDefinitionWithFHIREncodingSupport.Type {
                extensions += try Self.itemExtensions(of: questionKind, for: task)
            }
        case .instructional, .boolean:
            break
        }
    }

    private mutating func applyChoiceDetails(
        _ config: GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig,
        of task: GroveQuestionnaire.Questionnaire.Task,
        extensions: inout [Extension]
    ) throws {
        self.repeats = config.allowsMultipleSelection ? FHIRPrimitive(FHIRBool(true)) : nil
        // Each initial token selects its option as the form resolves it; one that selects none, or several, is refused.
        var preSelected: Set<Int> = []
        if case .choice(let choice)? = task.initialValue {
            let tokens = ChoiceOptionTokens(config.options)
            for token in choice.selectedOptions {
                guard case .option(let position) = tokens.match(token) else {
                    throw ExportError("The initial choice '\(token)' on '\(task.id)' selects no single option")
                }
                preSelected.insert(position)
            }
        }
        let answerOptions = try config.answerOptions(preSelected: preSelected, on: task.id)
        self.answerOption = answerOptions.isEmpty ? nil : answerOptions
        extensions += config.presentationExtensions()
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task.Kind.FreeTextConfig {
    /// The length, pattern and keyboard constraints a free-text question exports.
    fileprivate func fhirExtensions() -> [Extension] {
        var extensions: [Extension] = []
        if let minLength {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/minLength",
                value: .integer(FHIRPrimitive(FHIRInteger(Int32(clamping: minLength))))
            ))
        }
        if let regex {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/regex",
                value: .string(regex.pattern.asFHIRStringPrimitive())
            ))
        }
        if let keyboard {
            // SDC types this extension's value as a Coding, bound to `keyboardType`.
            extensions.append(Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-keyboard",
                value: .coding(Coding(
                    code: keyboard.rawValue.asFHIRStringPrimitive(),
                    system: "http://hl7.org/fhir/uv/sdc/CodeSystem/keyboardType".asFHIRURIPrimitive()
                ))
            ))
        }
        return extensions
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig {
    /// The precision, bound, slider and unit constraints a numeric question exports.
    fileprivate func fhirExtensions(
        forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID,
        using context: FHIRExportContext
    ) throws -> [Extension] {
        var extensions: [Extension] = []
        if valueKind == .decimal, let maxDecimalPlaces {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/maxDecimalPlaces",
                value: .integer(FHIRPrimitive(FHIRInteger(Int32(clamping: maxDecimalPlaces))))
            ))
        }
        extensions += try boundExtensions(forTaskWithId: taskId, using: context)
        if case .slider(let step) = inputMode {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl",
                value: .codeableConcept(CodeableConcept(coding: [
                    Coding(
                    code: "slider".asFHIRStringPrimitive(),
                    system: "http://hl7.org/fhir/questionnaire-item-control".asFHIRURIPrimitive()
                )
                ]))
            ))
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-sliderStepValue",
                value: .integer(FHIRPrimitive(FHIRInteger(try Int32(exporting: step, of: "slider step", onTaskWithId: taskId))))
            ))
        }
        return extensions + (try unitExtensions(forTaskWithId: taskId))
    }

    private func boundExtensions(
        forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID,
        using context: FHIRExportContext
    ) throws -> [Extension] {
        // A bound must be typed like the answer it bounds: a decimal bound on an
        // integer item fails validation, and only SDC's min/maxQuantity carries a unit.
        func boundExtension(_ value: Double, core: String, quantity: String) throws -> Extension {
            switch valueKind {
            case .integer:
                Extension(
                    url: FHIRPrimitive(FHIRURI(stringLiteral: core)),
                    value: .integer(FHIRPrimitive(FHIRInteger(try Int32(exporting: value, of: "bound", onTaskWithId: taskId))))
                )
            case .decimal:
                Extension(
                    url: FHIRPrimitive(FHIRURI(stringLiteral: core)),
                    value: .decimal(value.shortestFHIRDecimal)
                )
            case .quantity:
                Extension(url: FHIRPrimitive(FHIRURI(stringLiteral: quantity)), value: .quantity(boundQuantity(value)))
            }
        }
        // The bound states its unit as the question displays it, in every language the question offers.
        func boundQuantity(_ value: Double) -> Quantity {
            var quantity = context.quantity(value, unitCode: unitCode, forTaskWithId: taskId)
            if !unit.base.isEmpty {
                quantity.unit = unit.asFHIRStringPrimitive()
            }
            return quantity
        }
        var extensions: [Extension] = []
        if let minimum {
            extensions.append(try boundExtension(
                minimum,
                core: "http://hl7.org/fhir/StructureDefinition/minValue",
                quantity: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-minQuantity"
            ))
        }
        if let maximum {
            extensions.append(try boundExtension(
                maximum,
                core: "http://hl7.org/fhir/StructureDefinition/maxValue",
                quantity: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-maxQuantity"
            ))
        }
        return extensions
    }

    private func unitExtensions(forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID) throws -> [Extension] {
        // qty-3 lets a quantity state a unit code only together with its system, so an answer in a unit without
        // one could not be told apart as one of the options.
        func requireSystem(_ system: URL?, ofUnit code: String) throws {
            guard valueKind != .quantity || system != nil else {
                throw ExportError("The unit '\(code)' of '\(taskId)' needs a coding system, such as UCUM")
            }
        }
        var extensions: [Extension] = []
        if let unitCode {
            try requireSystem(unitSystem, ofUnit: unitCode)
            // `questionnaire-unit` is restricted to integer and decimal items. A
            // quantity item declares its (possibly sole) unit through unitOption.
            let unitExtension = valueKind == .quantity
                ? "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption"
                : "http://hl7.org/fhir/StructureDefinition/questionnaire-unit"
            extensions.append(Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: unitExtension)),
                value: .coding(Coding(
                    code: unitCode.asFHIRStringPrimitive(),
                    display: unit.base.isEmpty ? nil : unit.asFHIRStringPrimitive(),
                    system: unitSystem?.asFHIRURIPrimitive()
                ))
            ))
        }
        for unitOption in unitOptions {
            // An answer in an option without a system takes the question's, and the option states the same one.
            let system = unitOption.system ?? unitSystem
            if valueKind == .quantity, unitCode.map({ unitOption.code.utf8.elementsEqual($0.utf8) }) == true, system == unitSystem {
                continue
            }
            try requireSystem(system, ofUnit: unitOption.code)
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption",
                value: .coding(Coding(
                    code: unitOption.code.asFHIRStringPrimitive(),
                    display: unitOption.display.asFHIRStringPrimitive(),
                    system: system?.asFHIRURIPrimitive()
                ))
            ))
        }
        return extensions
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig {
    /// The `minValue` and `maxValue` a date question exports, typed like its answers.
    fileprivate func boundExtensions(forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID) throws -> [Extension] {
        let bounds = [
            (url: "http://hl7.org/fhir/StructureDefinition/minValue", value: minValue),
            (url: "http://hl7.org/fhir/StructureDefinition/maxValue", value: maxValue)
        ]
        return try bounds.compactMap { bound in
            guard let components = bound.value else {
                return nil
            }
            guard let value = style.fhirValue(of: components) else {
                throw ExportError("Date bound on '\(taskId)' is missing a year")
            }
            return Extension(url: FHIRPrimitive(FHIRURI(stringLiteral: bound.url)), value: value.extensionValue)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig {
    /// Refuses options that are written as answer options an import gives one id, such as a code with a system and its
    /// token as a code without one, unless they are written as the same answer, listed again: the import would refuse the
    /// questionnaire.
    private static func refuseImportedIdCollisions(
        of written: [QuestionnaireItemAnswerOption],
        options: [Option],
        on taskId: GroveQuestionnaire.Questionnaire.Task.ID
    ) throws {
        // The ids are ASCII, so the dictionary's canonical comparison is exact.
        var first: [String: (option: Option, value: QuestionnaireItemAnswerOption.ValueX)] = [:]
        for (answerOption, option) in zip(written, options) {
            guard let id = answerOption.value.importedOptionId else {
                continue
            }
            if let earlier = first[id] {
                guard earlier.value.isSameWrittenAnswer(as: answerOption.value) else {
                    throw ExportError("Choice options '\(earlier.option.id)' and '\(option.id)' on '\(taskId)' are written as answer options with one id")
                }
            } else {
                first[id] = (option, answerOption.value)
            }
        }
    }

    /// The `answerOption` list, each option carrying its pre-selection, by position, exclusivity and weight.
    fileprivate func answerOptions(
        preSelected: Set<Int>,
        on taskId: GroveQuestionnaire.Questionnaire.Task.ID
    ) throws -> [QuestionnaireItemAnswerOption] {
        let written = try options.enumerated().map { position, option in
            var answerOption = QuestionnaireItemAnswerOption(value: try option.answerOptionValue(on: taskId))
            if preSelected.contains(position) {
                answerOption.initialSelected = FHIRPrimitive(FHIRBool(true))
            }
            var optionExtensions: [Extension] = []
            if option.isExclusive {
                optionExtensions.append(Extension(
                    url: "http://hl7.org/fhir/StructureDefinition/questionnaire-optionExclusive",
                    value: .boolean(FHIRPrimitive(FHIRBool(true)))
                ))
            }
            if let weight = option.weight, option.fhirCoding == nil {
                // A coded option carries its weight on the coding; a non-coding value has
                // nowhere to put it but the answerOption element.
                optionExtensions.append(Extension(
                    url: "http://hl7.org/fhir/StructureDefinition/itemWeight",
                    value: .decimal(FHIRPrimitive(FHIRDecimal(weight)))
                ))
            }
            answerOption.extension = optionExtensions.isEmpty ? nil : optionExtensions
            return answerOption
        }
        try Self.refuseImportedIdCollisions(of: written, options: options, on: taskId)
        return written
    }

    /// How the options are laid out, and how many of them may be selected.
    fileprivate func presentationExtensions() -> [Extension] {
        var extensions: [Extension] = []
        if let label = freeTextOtherOptionLabel {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-openLabel",
                value: .string(label.asFHIRStringPrimitive())
            ))
        }
        if orientation == .horizontal {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-choiceOrientation",
                value: .code(FHIRPrimitive(ModelsR4.FHIRString("horizontal")))
            ))
        }
        switch presentation {
        case .dropDown, .autocomplete:
            let code = presentation == .dropDown ? "drop-down" : "autocomplete"
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl",
                value: .codeableConcept(CodeableConcept(coding: [
                    Coding(
                    code: code.asFHIRStringPrimitive(),
                    system: "http://hl7.org/fhir/questionnaire-item-control".asFHIRURIPrimitive()
                )
                ]))
            ))
        case .list:
            break
        }
        if let minSelections {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-minOccurs",
                value: .integer(FHIRPrimitive(FHIRInteger(Int32(clamping: minSelections))))
            ))
        }
        if let maxSelections {
            extensions.append(Extension(
                url: "http://hl7.org/fhir/StructureDefinition/questionnaire-maxOccurs",
                value: .integer(FHIRPrimitive(FHIRInteger(Int32(clamping: maxSelections))))
            ))
        }
        return extensions
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option {
    /// The `answerOption.value[x]` this option is written as, typed to match the value it was read from.
    fileprivate func answerOptionValue(on taskId: GroveQuestionnaire.Questionnaire.Task.ID) throws -> QuestionnaireItemAnswerOption.ValueX {
        guard fhirCoding == nil else {
            var coding = toFHIRCoding(displayed: false)
            coding.display = title.asFHIRStringPrimitive()
            return .coding(coding)
        }
        switch answerValue {
        case .string(let string):
            // A displayed translation of a string value rides on the value itself; the base stays the stored answer.
            // The title stands for the value only with the same characters; a canonically equivalent title is another answer.
            return .string(title.base.utf8.elementsEqual(string.utf8) ? title.asFHIRStringPrimitive() : string.asFHIRStringPrimitive())
        case .integer(let integer):
            guard let value = Int32(exactly: integer) else {
                throw ExportError("Choice option '\(id)' on '\(taskId)' is out of range for a FHIR integer")
            }
            return .integer(FHIRPrimitive(FHIRInteger(value)))
        case .date(let components):
            guard let date = components.optionFHIRDate else {
                throw ExportError("Choice option '\(id)' on '\(taskId)' is missing a year or is not a date of the calendar")
            }
            return .date(FHIRPrimitive(date))
        case .time(let components):
            return .time(FHIRPrimitive(FHIRTime(timeOf: components)))
        case nil:
            throw ExportError("Choice option '\(id)' on '\(taskId)' has neither a coding nor another answer value")
        }
    }
}


extension DateComponents {
    /// The FHIR date of a date answer option: its year, and its month and day if given, a date of the Gregorian calendar;
    /// `nil` when the year is missing or outside 1 to 9999, the month or the day is not in the calendar, or a day is given
    /// without a month.
    var optionFHIRDate: FHIRDate? {
        guard let year, (1...9999).contains(year) else {
            return nil
        }
        guard let month else {
            return day == nil ? FHIRDate(year: year, month: nil, day: nil) : nil
        }
        guard (1...12).contains(month) else {
            return nil
        }
        let isLeapYear = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let days = [31, isLeapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        guard day.map({ (1...days).contains($0) }) ?? true else {
            return nil
        }
        return FHIRDate(year: year, month: UInt8(month), day: day.map { UInt8($0) })
    }
}


extension Int32 {
    /// The integer part of `value`, as an integer item writes it; a value without one in this range is refused.
    init(exporting value: Double, of name: String, onTaskWithId taskId: String) throws {
        guard let integer = Int32(exactly: value.rounded(.towardZero)) else {
            throw ExportError("The \(name) \(value) of '\(taskId)' is not an integer FHIR can write")
        }
        self = integer
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireItem {
    /// The extensions a custom kind writes on its question, refused when their elements nest deeper than
    /// ``FHIRElementNesting/maximumDepth``.
    fileprivate static func itemExtensions(
        of questionKind: any QuestionKindDefinitionWithFHIREncodingSupport.Type,
        for task: GroveQuestionnaire.Questionnaire.Task
    ) throws -> [Extension] {
        let written = try ExportError.naming(task.id) { try questionKind.fhirItemExtensions(for: task) }
        guard !FHIRElementNesting.isTooDeep(written) else {
            throw ExportError("The extensions of '\(task.id)' nest elements deeper than \(FHIRElementNesting.maximumDepth) levels")
        }
        return written
    }
}
