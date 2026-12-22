//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import ModelsR4


/// One validated exchange Bundle: one or more records of one kind and one subject, with their shared nodes.
///
/// Entries are owned only by the Bundle. Producers may expose stable entry keys, but do not retain
/// independent mutable resource copies that can drift from what is serialized and uploaded.
/// The graph keeps the JSON it was validated from, so lossless tokens stay available rather than a
/// model that has already normalized decimal lexemes, and so a consumer uploads exactly what was
/// validated: ``json``. The Bundle is a container: ``ExchangeBundlePacker`` packs ``ExchangeRecord``s into one, and
/// packing or repacking them changes no record.
public struct ExchangeGraph: Sendable {
    /// The semantic kind of a complete Grove exchange graph.
    public enum Kind: Hashable, Sendable {
        case active
        case retraction

        var profile: FHIRPrimitive<Canonical> {
            switch self {
            case .active:
                Profile.groveMobileExchangeBundle
            case .retraction:
                Profile.groveMobileRetractionBundle
            }
        }
    }

    /// Distinguishes known graph-policy failures from limits or model limitations for profile fallback.
    /// The existing receiver initializer continues to reject every one of these failures.
    enum ReceivedJSONFailure: Error {
        case invalid(ExchangeGraphError)
        case parserLimit(ExchangeGraphError)
        case model(ExchangeGraphError)

        var graphError: ExchangeGraphError {
            switch self {
            case .invalid(let error), .parserLimit(let error), .model(let error): error
            }
        }
    }

    /// Sorted members and unescaped slashes: the same tokens the default encoder emits, in one
    /// member order in every process, so a retry reproduces the bytes and a stored graph diffs by content.
    static var wireEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public let kind: Kind
    /// `Bundle.identifier`, an optional transport id: it names no record and enters no identity, and one that is no
    /// complete pair is carried without being read here.
    public let transportIdentifier: BusinessIdentifier?
    public let bundle: ModelsR4.Bundle
    /// The serialized graph exactly as it was validated.
    ///
    /// A graph built from a model holds that model's canonical encoding (sorted members, slashes
    /// unescaped); a graph re-validated from stored bytes holds those bytes unchanged. Upload and
    /// persist these bytes, not a re-encoding of ``bundle``.
    public let json: Data

    /// Validates a graph an adapter assembled, keeping its canonical encoding as ``json``.
    package init(kind: Kind, bundle: ModelsR4.Bundle) throws(ExchangeGraphError) {
        self.json = try Self.drainingTemporaries { () throws(ExchangeGraphError) in
            // Reject modeled containment before ResourceProxy can recursively encode the invalid subtree.
            if let index = bundle.entry?.firstIndex(where: { ($0.resource?.get() as? any DomainResource)?.contained != nil }) {
                try Self.validateHeader(bundle)
                let entries = try Self.validatedEntries(bundle, kind: kind)
                try Self.validateEntryResourcePolicy(
                    kind: kind,
                    entries: entries,
                    document: ValidationDocument(standaloneResourcesOf: bundle),
                    firstModeledContainment: index
                )
            }
            let encoded: (json: Data, tree: Any?)
            do {
                encoded = try Self.wireEncoding(of: bundle)
            } catch {
                throw .invalidEntries(String(reflecting: type(of: error)))
            }
            _ = try Self.validate(
                kind: kind,
                bundle: bundle,
                document: encoded.tree.map { ValidationDocument(bundle: bundle, tree: $0) }
                    ?? ValidationDocument(bundle: bundle, jsonData: encoded.json)
            )
            return encoded.json
        }
        self.kind = kind
        self.transportIdentifier = bundle.identifier.flatMap { try? BusinessIdentifier($0) }
        self.bundle = bundle
    }

    /// Re-validates stored or received JSON before it is trusted again, and keeps exactly those bytes as ``json``.
    ///
    /// It applies every structural rule a built graph passes, including that each adapter output has exactly one conversion
    /// Provenance of its adapter; StructureDefinition and terminology conformance is the conformance lane's to prove. A
    /// content-derived key is checked for shape only, as only a holder of the identity key can recompute it.
    /// Bytes stating anything the FHIR model does not keep, a member it drops or a value it rewrites, are refused: the
    /// rules decide over what the model holds, and ``json`` is what travels, so such content would travel unchecked.
    /// A decimal may differ in lexeme only, as `72.0` and `72` state one value.
    ///
    /// Serialized checks run first, because Foundation keeps only one of duplicate members and
    /// decoding through `Foundation.URL` could normalize an identity system or collapse a
    /// prohibited resource type before the model sees it.
    public init(
        validating json: Data,
        kind: Kind
    ) throws(ExchangeGraphError) {
        do {
            self = try Self(profileValidating: json, kind: kind)
        } catch {
            throw error.graphError
        }
    }

    init(profileValidating json: Data, kind: Kind, preferLiteralPreflight: Bool = true) throws(ReceivedJSONFailure) {
        self = try Self.drainingTemporaries { () throws(ReceivedJSONFailure) in
            try Self.decodeValidated(kind: kind, jsonData: json, preferLiteralPreflight: preferLiteralPreflight) { graph, _, _ in graph }
        }
    }

    private init(validated bundle: ModelsR4.Bundle, json: Data, kind: Kind) {
        self.bundle = bundle
        self.kind = kind
        self.transportIdentifier = bundle.identifier.flatMap { try? BusinessIdentifier($0) }
        self.json = json
    }

    /// Runs the caller after graph validation and retention checks, using the original parsed bytes
    /// and the reference context already used to validate the model.
    static func withCheckedReceivedGraph<Output>(
        validating json: Data,
        kind: Kind,
        _ inspect: (ExchangeGraph, borrowing LosslessJSONValue, ReferenceResolutionContext) -> Output
    ) throws(ExchangeGraphError) -> Output {
        do {
            return try Self.drainingTemporaries { () throws(ReceivedJSONFailure) in
                try Self.decodeValidated(kind: kind, jsonData: json, returning: inspect)
            }
        } catch {
            throw error.graphError
        }
    }

    /// The canonical encoding of `value`: ``WireJSONEncoder``'s bytes, which are `wireEncoder`'s, written directly, and
    /// the JSON they state, or `nil` when `wireEncoder` wrote them.
    static func wireEncoding(of value: some Encodable) throws -> (json: Data, tree: Any?) {
        guard let (json, tree) = try WireJSONEncoder.encodeKeepingTree(value) else {
            return (try wireEncoder.encode(value), nil)
        }
        return (json, tree)
    }

    static func inspectReceivedProfiles(
        json: Data, kind: Kind
    ) throws(ReceivedJSONFailure) -> ProfileValidationResult {
        try Self.drainingTemporaries { () throws(ReceivedJSONFailure) in
            try Self.decodeValidated(kind: kind, jsonData: json) { graph, original, references in
                WearableProfileValidator.validate(graph: graph, original: original, requiredCodeSets: [:], references: references)
            }
        }
    }

    private static func decodeValidated<Output>(
        kind: Kind,
        jsonData: Data,
        preferLiteralPreflight: Bool = true,
        returning: (ExchangeGraph, borrowing LosslessJSONValue, ReferenceResolutionContext) -> Output
    ) throws(ReceivedJSONFailure) -> Output {
        var scanner = StrictJSONScanner(jsonData)
        do {
            try scanner.validate()
        } catch {
            let failure = ExchangeGraphError.invalidEntries("Serialized Bundle is not strict JSON")
            if error == .nestingLimit || error == .nonFiniteNumber {
                throw .parserLimit(failure)
            }
            throw .invalid(failure)
        }
        // Reuse the original tree for pre-model checks and the final retained-content proof.
        let parsed: Result<LosslessJSONValue, LosslessJSONValue.ParseError>?
        if preferLiteralPreflight, scanner.maximumContainerDepth <= SerializedGraphObject.maximumContainerDepth {
            parsed = Result { () throws(LosslessJSONValue.ParseError) in try LosslessJSONValue(parsing: jsonData) }
        } else {
            parsed = nil
        }
        let given = parsed.flatMap { try? $0.get() }
        let serialized = try validateReceivedPreflight(kind: kind, jsonData: jsonData, given: given)
        let decodedBundle: ModelsR4.Bundle
        do {
            decodedBundle = try JSONDecoder().decode(ModelsR4.Bundle.self, from: jsonData)
        } catch {
            throw .model(.invalidEntries(String(reflecting: type(of: error))))
        }
        // The model checks read the decoded model's own encoding, not the stored bytes, and decide over what the
        // graph will hold; the bytes then must carry nothing more.
        let encoding = try? Self.receivedEncoding(of: decodedBundle)
        let document = encoding?.tree.map { ValidationDocument(bundle: decodedBundle, tree: $0) }
            ?? ValidationDocument(bundle: decodedBundle, jsonData: encoding?.json)
        let references: ReferenceResolutionContext
        do {
            references = try Self.validate(kind: kind, bundle: decodedBundle, document: document)
        } catch {
            throw .invalid(error)
        }
        let original = try Self.validateKeptContent(of: jsonData, parsed: parsed, serialized: serialized, model: encoding, decoded: decodedBundle)
        return returning(Self(validated: decodedBundle, json: jsonData, kind: kind), original, references)
    }

    /// Runs `body` in its own autorelease pool where there is one, so the Foundation temporaries of
    /// encoding, parsing and validating one graph are released with that graph rather than with the
    /// caller's pool, which a batch conversion may not drain until thousands of graphs later.
    static func drainingTemporaries<T, Failure: Error>(
        _ body: () throws(Failure) -> T
    ) throws(Failure) -> T {
        #if canImport(ObjectiveC)
        // `autoreleasepool` rethrows untyped errors, so the typed error crosses it inside a Result.
        let result = autoreleasepool {
            Result<T, Failure> { () throws(Failure) in try body() }
        }
        return try result.get()
        #else
        return try body()
        #endif
    }

    /// Returns the one entry with this fullUrl, if present.
    public func entry(fullURL: FHIRPrimitive<FHIRURI>) -> BundleEntry? {
        bundle.entry?.first { $0.fullUrl == fullURL }
    }
}


extension ExchangeGraph {
    private static func validate(
        kind: Kind,
        bundle: ModelsR4.Bundle,
        document: ValidationDocument
    ) throws(ExchangeGraphError) -> ReferenceResolutionContext {
        try validateHeader(bundle)
        let entries = try validatedEntries(bundle, kind: kind)
        try validateEntryResourcePolicy(kind: kind, entries: entries, document: document)
        try validateEntryIdentities(kind: kind, entries: entries, document: document)
        let references = ReferenceResolutionContext(entries: entries)
        try validateGovernedReferenceTargets(entries: entries, document: document, context: references)
        try validatePatientEntries(entries)
        try validateLifecycle(kind: kind, entries: entries, document: document)
        return references
    }

    /// `Bundle.identifier` is an untyped transport id, so any type on it, a Grove identifier role or another, is refused.
    private static func validateHeader(_ bundle: ModelsR4.Bundle) throws(ExchangeGraphError) {
        guard bundle.type.value == .collection else {
            throw .notCollectionBundle
        }
        guard bundle.timestamp != nil else {
            throw .missingTimestamp
        }
        guard bundle.identifier?.type == nil else {
            throw diagnostic(.mobileExchangeBundleIdentifier, location: "Bundle.identifier")
        }
    }

    private static func validatedEntries(
        _ bundle: ModelsR4.Bundle,
        kind: Kind
    ) throws(ExchangeGraphError) -> [BundleEntry] {
        let profiles = bundle.meta?.profile ?? []
        let exchangeProfiles = [Profile.groveMobileExchangeBundle, Profile.groveMobileRetractionBundle]
        guard profiles.filter(exchangeProfiles.contains) == [kind.profile] else {
            throw diagnostic(.mobileExchangeBundleProfile, location: "Bundle.meta.profile")
        }
        guard let entries = bundle.entry, !entries.isEmpty else {
            throw .ruleViolation(.mobileExchangeEntryRequired)
        }
        guard entries.allSatisfy({
            $0.search == nil && $0.request == nil && $0.response == nil
        }) == true else {
            throw .ruleViolation(.mobileExchangeCollectionEntryOperation)
        }
        return entries
    }

    private static func validateEntryIdentities(
        kind: Kind,
        entries: [BundleEntry],
        document: ValidationDocument
    ) throws(ExchangeGraphError) {
        try validateResourceIdentifiers(entries: entries, document: document)
        do {
            try ExchangeIdentity.validateIdentifierSystemRoles(in: document.bundleObjects())
        } catch let error as ExchangeIdentityError {
            throw .ruleViolation(Self.rule(for: error))
        } catch {
            throw .invalidEntries(String(reflecting: type(of: error)))
        }
        try validateEntryKeys(kind: kind, entries: entries, document: document)
    }

    private static func validateLifecycle(
        kind: Kind,
        entries: [BundleEntry],
        document: ValidationDocument
    ) throws(ExchangeGraphError) {
        switch kind {
        case .active:
            try Self.validateActive(entries: entries, document: document)
        case .retraction:
            try Self.validateRetraction(entries: entries, document: document)
        }
    }
}


extension ExchangeGraph {
    /// Whether the bytes state exactly what the decoded model encodes: the same members, elements and scalars. A number
    /// may differ in lexeme only, as the model rewrites a decimal such as `72.0`; a value the model rewrote, such as a
    /// canonical whose empty version it dropped or a decimal it rounded, is refused, as the rules decided over the
    /// rewritten value. Bytes with no `grove-canonical-json-v0` reading are refused at the first resource that has none.
    private static func validateKeptContent(
        of jsonData: Data,
        parsed: Result<LosslessJSONValue, LosslessJSONValue.ParseError>?,
        serialized: Result<Any, any Error>?,
        model: WireJSONEncoder.RetentionEncoding?,
        decoded bundle: ModelsR4.Bundle
    ) throws(ReceivedJSONFailure) -> LosslessJSONValue {
        let given = if let parsed {
            try? parsed.get()
        } else {
            try? LosslessJSONValue(parsing: jsonData)
        }
        guard let given else {
            let location = serialized.flatMap { firstNonCanonicalResource(in: $0) } ?? "Bundle"
            throw .invalid(diagnostic(.mobileExchangeCanonicalJson, location: location))
        }
        let kept = model?.kept ?? (model?.json ?? (try? wireEncoder.encode(bundle))).flatMap { try? LosslessJSONValue(parsing: $0) }
        guard let kept, given.isKept(as: kept) else {
            throw .model(.invalidEntries("Serialized Bundle carries content the model does not keep"))
        }
        return given
    }

    /// Where the first entry resource without a canonical reading sits, or `nil` when every one has one.
    private static func firstNonCanonicalResource(in serialized: Result<Any, any Error>) -> String? {
        let root = (try? serialized.get()) as? [String: Any]
        let entries = root?["entry"] as? [[String: Any]] ?? []
        for (index, entry) in entries.enumerated() {
            if let resource = entry["resource"],
               let bytes = try? JSONSerialization.data(withJSONObject: resource),
               (try? LosslessJSONValue(parsing: bytes)) == nil {
                return "Bundle.entry[\(index)].resource"
            }
        }
        return nil
    }
}

extension ExchangeGraph {
    private struct ReceivedProfileInspection {
        let graph: ExchangeGraph
        let original: LosslessJSONValue
        let references: ReferenceResolutionContext
    }

    /// Inspects a checked received graph synchronously. The nonescaping evaluator reads the exact input
    /// verified against the model. Its lossless tree is released when inspection returns.
    public init(
        validating json: Data,
        kind: Kind,
        inspectingProfiles inspect: (ExchangeGraph, () -> ProfileValidationResult) -> Void
    ) throws(ExchangeGraphError) {
        let checked = try Self.withCheckedReceivedGraph(validating: json, kind: kind) { graph, original, references in
            ReceivedProfileInspection(graph: graph, original: original, references: references)
        }
        self = checked.graph
        inspect(self) {
            WearableProfileValidator.validate(
                graph: checked.graph, original: checked.original, requiredCodeSets: [:], references: checked.references
            )
        }
    }
}


extension ExchangeGraph {
    /// The decoded Bundle's structural tree and retained content for received graph validation.
    /// Fall back to the same Foundation encoding when the wire encoder cannot encode the model.
    private static func receivedEncoding(of bundle: ModelsR4.Bundle) throws -> WireJSONEncoder.RetentionEncoding {
        if let encoded = try WireJSONEncoder.encodeForRetention(bundle) {
            return encoded
        }
        return WireJSONEncoder.RetentionEncoding(json: try wireEncoder.encode(bundle), tree: nil, kept: nil)
    }
}

extension ExchangeGraph {
    /// The caller supplies a verified clinical configuration. It remains separate from the ordinary graph API.
    static func inspectReceivedClinicalProfiles(
        json: Data, kind: Kind, clinical: ClinicalInspection
    ) throws -> ProfileValidationResult {
        try inspectReceivedScopedProfiles(json: json, kind: kind) { graph, original, references in
            try WearableProfileValidator.inspectClinicalGraph(
                graph: graph, original: original, references: references, clinical: clinical
            )
        }
    }

    /// Resource-only QuestionnaireResponse graph checks; an instrument is never inferred from this graph.
    package static func inspectReceivedQuestionnaireProfiles(json: Data, kind: Kind) throws -> ProfileValidationResult {
        try inspectReceivedScopedProfiles(json: json, kind: kind) { graph, original, references in
            try WearableProfileValidator.inspectQuestionnaireGraph(graph: graph, original: original, references: references)
        }
    }

    /// Preserves received StudyContext graph checks and inspects only explicitly claimed protocol resources.
    package static func inspectReceivedStudyContextProfiles(json: Data, kind: Kind) throws -> ProfileValidationResult {
        try inspectReceivedScopedProfiles(json: json, kind: kind) { graph, original, references in
            try WearableProfileValidator.inspectStudyContextGraph(graph: graph, original: original, references: references)
        }
    }

    /// Checks recording profiles only after existing typed graph, format and record policy validation.
    package static func inspectReceivedRecordingProfiles(json: Data, kind: Kind) throws -> ProfileValidationResult {
        try inspectReceivedScopedProfiles(json: json, kind: kind) { graph, original, references in
            try WearableProfileValidator.inspectRecordingGraph(graph: graph, original: original, references: references)
        }
    }

    package static func inspectReceivedActiveConversionProfiles(json: Data) throws -> ProfileValidationResult {
        try inspectReceivedLifecycleProfiles(json: json, kind: .active).0
    }

    /// Preserves typed graph validation and inspects original retraction profiles only after it succeeds.
    package static func inspectReceivedRetractionProfiles(json: Data) throws -> (ProfileValidationResult, BundleRuleEvidence?) {
        try inspectReceivedLifecycleProfiles(json: json, kind: .retraction)
    }

    private static func inspectReceivedLifecycleProfiles(json: Data, kind: Kind) throws -> (ProfileValidationResult, BundleRuleEvidence?) {
        try inspectReceivedScopedProfiles(json: json, kind: kind) { graph, original, references in
            try WearableProfileValidator.inspectLifecycleGraph(graph: graph, original: original, references: references)
        }
    }

    private static func inspectReceivedScopedProfiles<Output>(
        json: Data,
        kind: Kind,
        inspect: (ExchangeGraph, borrowing LosslessJSONValue, ReferenceResolutionContext) throws -> Output
    ) throws -> Output {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        do {
            let inspected = try Self.drainingTemporaries {
                try Self.decodeValidated(kind: kind, jsonData: json) { graph, original, references in
                    Result { try inspect(graph, original, references) }
                }
            }
            try _Concurrency.Task<Never, Never>.checkCancellation()
            let result = try inspected.get()
            try _Concurrency.Task<Never, Never>.checkCancellation()
            return result
        } catch {
            try _Concurrency.Task<Never, Never>.checkCancellation()
            throw error
        }
    }
}
