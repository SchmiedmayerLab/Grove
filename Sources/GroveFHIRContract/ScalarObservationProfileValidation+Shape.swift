//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

extension LosslessJSONValue {
    /// The emitted model content for the profile retention check. Keep the prior Foundation
    /// round trip for encodings outside the audited direct path.
    init(retainedEncoding observation: Observation) throws {
        if let tree = WireJSONEncoder.losslessTree(observation) {
            self = tree
        } else {
            self = try LosslessJSONValue(parsing: ExchangeGraph.wireEncoder.encode(observation))
        }
    }
}

extension ScalarObservationProfileValidation {
    private static let rootMembers: Set<String> = [
        "resourceType", "id", "meta", "identifier", "status", "category", "code", "subject", "effectiveDateTime", "effectivePeriod",
        "issued", "valueQuantity", "dataAbsentReason", "extension", "component", "device", "_effectiveDateTime"
    ]

    static func valueChoices(_ members: [String: LosslessJSONValue]) -> Set<String> {
        Set(members.keys.compactMap { key in
            if key.hasPrefix("value") {
                return key
            }
            if key.hasPrefix("_value") {
                return String(key.dropFirst())
            }
            return nil
        })
    }

    /// ModelsR4 decodes known fields. This separate check of the lossless source prevents an unimplemented optional
    /// field, primitive extension or nested datatype constraint from silently becoming a valid result.
    mutating func validateSimpleShape(
        _ root: [String: LosslessJSONValue],
        observation: Observation,
        adapter: Adapter,
        dateTime: WrittenFHIRInstant.ParseResult,
        period: WrittenFHIRPeriod
    ) {
        let location = "Observation"
        checkMembers(root, allowed: Self.rootMembers, location: location)
        if let id = root["id"]?.string {
            require(
                id.range(of: #"^[A-Za-z0-9\-.]{1,64}$"#, options: .regularExpression) != nil,
                "profile.id",
                location + ".id",
                "Invalid R4 id"
            )
        }
        if let meta = root["meta"]?.object { checkMembers(meta, allowed: ["profile"], location: location + ".meta") }
        if let status = root["status"]?.string {
            let admitted = Self.heartRateFacts.statusCodes.contains(status)
            ruleEvidence?.recordStatus(admitted: admitted, typedStatus: observation.status.value?.rawValue, root: root)
            require(
                admitted,
                "profile.status-binding",
                location + ".status",
                "The status must be in the required R4 value set"
            )
        } else {
            pending("profile.status-primitive", location + ".status")
        }
        for (index, value) in (root["identifier"]?.array ?? []).enumerated() {
            checkIdentifier(value, location: location + ".identifier[\(index)]", requiresRole: true)
        }
        checkMeasurementShape(root)
        checkSubjectAndResultShape(root)
        if let device = observation.device {
            checkReferenceShape(root["device"], reference: device, expected: .device, location: location + ".device")
        }
        checkEffectiveTimezoneShape(root, dateTime: dateTime, period: period)
        checkAbsentShape(root["dataAbsentReason"], location: location + ".dataAbsentReason")
        if adapter == .healthKit { checkMotionComponentShapes(root, components: observation.component ?? []) }
        if !facts.componentSlices.isEmpty { checkPanelComponentShapes(root, components: observation.component ?? []) }
        checkExtensionShapes(root["extension"], typed: observation.extension ?? [], adapter: adapter)
        if let kept = try? LosslessJSONValue(retainedEncoding: observation),
            LosslessJSONValue.object(root).isKept(as: kept) {
            ruleEvidence?.modelPreserved = true
            return
        }
        pending("profile.model-content", location)
    }

    private mutating func checkMeasurementShape(_ root: [String: LosslessJSONValue]) {
        let location = "Observation"
        checkConcept(
            root["code"],
            expected: CodingContract(
                system: measurement.code.system, code: measurement.code.code, display: profile.isHeartRate ? "Heart rate" : measurement.code.display
            ),
            location: location + ".code"
        )
        for (index, value) in (root["category"]?.array ?? []).enumerated() {
            let path = location + ".category[\(index)]"
            if let category = measurement.category {
                checkConcept(value, expected: category, location: path)
            } else {
                pending("profile.category-coverage", path)
            }
        }
    }

    private mutating func checkSubjectAndResultShape(_ root: [String: LosslessJSONValue]) {
        let location = "Observation"
        if let subject = root["subject"]?.object {
            checkMembers(subject, allowed: ["reference", "type", "identifier"], location: location + ".subject")
            if let identifier = subject["identifier"] {
                checkIdentifier(identifier, location: location + ".subject.identifier", requiresRole: false)
            }
            if let reference = subject["reference"]?.string, reference.hasPrefix("Patient/") {
                require(
                    reference.range(of: #"^Patient/[A-Za-z0-9\-.]{1,64}(/_history/[A-Za-z0-9\-.]{1,64})?$"#, options: .regularExpression)
                        != nil,
                    "profile.reference-lexical",
                    location + ".subject.reference",
                    "Invalid relative Patient reference"
                )
            }
        }
        checkPeriodShape(root["effectivePeriod"])
        let effectiveChoices = ["effectiveDateTime", "effectivePeriod", "effectiveTiming", "effectiveInstant"]
        require(
            effectiveChoices.filter { root[$0] != nil }.count <= 1,
            "profile.effective-choice",
            location + ".effective[x]",
            "Multiple effective choices are forbidden"
        )
        let choices = Self.valueChoices(root)
        require(choices.count <= 1, "profile.value-choice", location + ".value[x]", "Multiple value choices are forbidden")
        if facts.value.maximum == 0 {
            require(choices.isEmpty, "profile.panel-top-level-value", location + ".value[x]", "The panel forbids a top-level value")
        }
        if let quantity = root["valueQuantity"]?.object, let valueCard = facts.quantityValue, let unitCard = facts.quantityUnit {
            checkQuantityMembers(
                quantity,
                allowed: ["value", "system", "unit", "code"],
                required: [("value", valueCard.minimum), ("unit", unitCard.minimum), ("system", 1), ("code", 1)],
                location: location + ".valueQuantity"
            )
        }
    }

    mutating func checkQuantityMembers(
        _ quantity: [String: LosslessJSONValue],
        allowed: Set<String>,
        required: [(String, Int)],
        location: String
    ) {
        checkMembers(quantity, allowed: allowed, location: location)
        for (member, minimum) in required {
            require(
                minimum == 0 || quantity[member] != nil || quantity["_" + member] != nil,
                "profile.quantity-required",
                location + "." + member,
                "The imposed quantity requires this element"
            )
        }
    }

    private mutating func checkPeriodShape(_ value: LosslessJSONValue?) {
        let location = "Observation"
        if let period = value?.object {
            checkMembers(period, allowed: ["start", "end", "_start", "_end"], location: location + ".effectivePeriod")
            require(
                facts.periodStart?.minimum != 1 || period["start"] != nil || period["_start"] != nil,
                "profile.period-start",
                location + ".effectivePeriod.start",
                "Mobile requires the period start"
            )
            require(
                facts.periodEnd?.minimum != 1 || period["end"] != nil || period["_end"] != nil,
                "profile.period-end",
                location + ".effectivePeriod.end",
                "The profile requires the period end"
            )
        }
    }

    private mutating func checkMotionComponentShapes(_ root: [String: LosslessJSONValue], components: [ObservationComponent]) {
        let written = root["component"]?.array ?? []
        for (index, component) in components.enumerated() where Self.isMotionContext(component) {
            let path = "Observation.component[\(index)]"
            guard written.indices.contains(index), let component = written[index].object else {
                pending("profile.model-content", path)
                continue
            }
            checkMembers(component, allowed: ["code", "valueCodeableConcept"], location: path)
            checkConcept(component["code"], expected: Self.motionCode, location: path + ".code")
            if let concept = component["valueCodeableConcept"]?.object {
                checkMembers(concept, allowed: ["coding"], location: path + ".valueCodeableConcept")
                for coding in concept["coding"]?.array ?? [] {
                    guard let code = coding.object?["code"]?.string,
                          Self.heartRateFacts.healthKitMotionContextCodes.contains(where: { $0.utf8.elementsEqual(code.utf8) }) else {
                        pending("profile.additional-terminology", path + ".valueCodeableConcept")
                        continue
                    }
                    checkCoding(
                        coding,
                        expected: CodingContract(system: Self.motionSystem, code: code),
                        location: path + ".valueCodeableConcept.coding"
                    )
                }
            }
        }
    }

    mutating func checkMembers(_ members: [String: LosslessJSONValue], allowed: some Collection<String>, location: String) {
        let unexpected = members.compactMap { name, value in
            allowed.contains(name) && !value.isEmptyFHIRElement ? nil : name
        }
        for name in unexpected.sorted() {
            if !allowed.contains(name) { pending("profile.element-coverage", location + "." + name) }
            if members[name]?.isEmptyFHIRElement == true {
                fail("profile.empty-element", location + "." + name, "FHIR JSON elements cannot be empty")
            }
        }
    }

    mutating func checkIdentifier(
        _ value: LosslessJSONValue,
        location: String,
        requiresRole: Bool,
        requiresBusinessIdentifier: Bool = true
    ) {
        guard let identifier = value.object else {
            return
        }
        checkMembers(identifier, allowed: requiresRole ? ["system", "value", "type"] : ["system", "value"], location: location)
        if requiresBusinessIdentifier {
            for key in ["system", "value"] {
                require(
                    identifier[key] != nil || identifier["_" + key] != nil,
                    "profile.identifier-required",
                    location + "." + key,
                    "The identifier requires this element"
                )
            }
        }
        if let system = identifier["system"]?.string,
            system.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:[^\s]+$"#, options: .regularExpression) == nil {
            pending("profile.identifier-uri", location + ".system")
        }
        if requiresRole {
            let codings = identifier["type"]?.object?["coding"]?.array ?? []
            let roles = ["source-record", "source-output", "writer-record"]
            guard codings.count == 1, let role = codings.first?.object?["code"]?.string, roles.contains(role) else {
                pending("profile.identifier-type-coverage", location + ".type")
                return
            }
            checkConcept(
                identifier["type"],
                expected: CodingContract(system: Canonicals.identifierRoleCodeSystemValue, code: role),
                location: location + ".type"
            )
        }
    }

    mutating func checkConcept(_ value: LosslessJSONValue?, expected: CodingContract?, location: String) {
        guard let concept = value?.object, let expected else {
            return
        }
        checkMembers(concept, allowed: ["coding", "text"], location: location)
        for (index, coding) in (concept["coding"]?.array ?? []).enumerated() {
            checkCoding(coding, expected: expected, location: location + ".coding[\(index)]")
        }
    }

    private mutating func checkCoding(_ value: LosslessJSONValue, expected: CodingContract, location: String) {
        guard let coding = value.object else {
            return
        }
        checkMembers(coding, allowed: ["system", "code", "display"], location: location)
        if coding["system"]?.string?.utf8.elementsEqual(expected.system.utf8) != true
            || coding["code"]?.string?.utf8.elementsEqual(expected.code.utf8) != true {
            pending("profile.additional-terminology", location)
        }
        if let display = coding["display"]?.string, expected.display?.utf8.elementsEqual(display.utf8) != true {
            // The exact pinned terminology edition must establish additional designations.
            pending("profile.coding-display", location + ".display")
        }
    }

    mutating func checkAbsentShape(_ value: LosslessJSONValue?, location: String) {
        guard let concept = value?.object else {
            return
        }
        checkMembers(concept, allowed: ["coding", "text"], location: location)
        for coding in concept["coding"]?.array ?? [] {
            guard let code = coding.object?["code"]?.string, Self.absentCodes.contains(code) else {
                pending("profile.additional-terminology", location)
                continue
            }
            checkCoding(coding, expected: CodingContract(system: Self.absentSystem, code: code), location: location + ".coding")
        }
    }

    private mutating func checkExtensionShapes(_ value: LosslessJSONValue?, typed: [ModelsR4.Extension], adapter: Adapter) {
        let extensions = value?.array ?? []
        let gateway = Canonicals.gatewayDevice.value?.url.absoluteString
        let metadata = HealthKitContract.metadataExtensionURL
        for (index, extensionValue) in extensions.enumerated() {
            let location = "Observation.extension[\(index)]"
            guard let members = extensionValue.object, let url = members["url"]?.string else {
                pending("profile.extension-coverage", location)
                continue
            }
            guard typed.indices.contains(index), typed[index].url.value?.url.absoluteString == url else {
                pending("profile.model-content", location)
                continue
            }
            checkExtensionShape(members, typed: typed[index], url: url, adapter: adapter, location: location)
        }
        for url in [gateway].compactMap({ $0 }) + (adapter == .healthKit ? [metadata] : []) {
            require(
                extensions.filter { $0.object?["url"]?.string == url }.count <= 1,
                "profile.extension-slice",
                "Observation.extension",
                "An identified singleton extension is repeated"
            )
        }
    }

    private mutating func checkExtensionShape(
        _ members: [String: LosslessJSONValue], typed: ModelsR4.Extension, url: String, adapter: Adapter, location: String
    ) {
        let valueKeys = Set(
            members.keys.compactMap { key -> String? in
                if key.hasPrefix("value") {
                    return key
                }
                if key.hasPrefix("_value") {
                    return String(key.dropFirst())
                }
                return nil
            }
        )
        require(
            valueKeys.count <= 1 && (valueKeys.isEmpty || members["extension"] == nil),
            "ext-1",
            location,
            "An extension cannot contain both a value and child extensions"
        )
        require(
            !valueKeys.isEmpty || members["extension"] != nil,
            "ext-1",
            location,
            "An extension requires a value or child extension"
        )
        let isSourceMarker =
            (adapter == .healthKit && url == Canonicals.healthKitSourceTypeExtension.value?.url.absoluteString)
            || (adapter == .withings
                && [Canonicals.providerExtension, Canonicals.providerSourceTypeExtension].contains {
                    $0.value?.url.absoluteString == url
                })
        if isSourceMarker {
            checkMembers(members, allowed: ["url", "valueCode"], location: location)
        } else if url == Canonicals.gatewayDevice.value?.url.absoluteString || url == Canonicals.researchStudy.value?.url.absoluteString {
            checkReferenceExtension(members, typed: typed, gateway: url == Canonicals.gatewayDevice.value?.url.absoluteString, location: location)
        } else if url == Canonicals.recordingMethod.value?.url.absoluteString {
            checkRecordingMethod(members, location: location)
        } else {
            pending("profile.extension-coverage", location)
        }
    }

    private mutating func checkRecordingMethod(_ members: [String: LosslessJSONValue], location: String) {
        checkMembers(members, allowed: ["url", "valueCoding"], location: location)
        require(members["extension"] == nil, "profile.extension-nested", location, "Recording method forbids child extensions")
        if let coding = members["valueCoding"], let code = coding.object?["code"]?.string {
            let system = GeneratedProfileValidation.recordingMethodSystem
            let display = GeneratedProfileValidation.recordingMethodPreferredDisplay(for: code)
            require(
                coding.object?["system"]?.string?.utf8.elementsEqual(system.utf8) == true && display != nil,
                "profile.recording-method-binding",
                location,
                "The recording-method Coding is bound to its declared code system"
            )
            checkCoding(coding, expected: CodingContract(system: system, code: code, display: display), location: location + ".valueCoding")
        } else if members["valueCoding"] == nil {
            fail("profile.extension-value", location, "Recording method requires valueCoding")
        } else {
            pending("profile.extension-value", location)
        }
    }
}
extension LosslessJSONValue {
    fileprivate var isEmptyFHIRElement: Bool {
        switch self {
        case .null: true
        case .array(let values): values.isEmpty
        case .object(let fields): fields.isEmpty
        case .string(let text): text.isEmpty
        case .number, .boolean: false
        }
    }

    var object: [String: LosslessJSONValue]? { // swiftlint:disable:this discouraged_optional_collection
        if case .object(let value) = self { value } else { nil }
    }
    var array: [LosslessJSONValue]? { // swiftlint:disable:this discouraged_optional_collection
        if case .array(let value) = self { value } else { nil }
    }
    var string: String? { if case .string(let value) = self { value } else { nil } }
}
extension GeneratedProfileValidation.Cardinality {
    func admits(_ count: Int) -> Bool { count >= minimum && (maximum.map { count <= $0 } ?? true) }
}
