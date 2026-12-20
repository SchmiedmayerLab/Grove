# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Inventory effective FHIR snapshot obligations from a verified, offline package closure."""

import hashlib
import io
import json
import tarfile
from collections import defaultdict, deque
from pathlib import Path

REVISION = "66a22f1f567b31d8dce43b14ddd4713c34cea135"
VERSION = "0.10.0"
VALIDATOR_MANIFEST_SHA = "79ef47010577b80262c03b0e8d96ae3d62d1eb88967ef441598dc56d33539495"
PROVENANCE_SHA = "817129cce3595c8ed916a995efe4a4007e44d35bdb3cbe582c5f639249e34680"
# Set only when the new signed guide and its reviewed source-build archive are available.
SOURCE_EVIDENCE_SHA: str | None = "e8b44ce5303143d29835f4eb3398e9115bc2594167a17dbaba4a713590becb11"
FHIR = "http://hl7.org/fhir/StructureDefinition/"
GROVE = "https://grovealliance.org/fhir/"
IMPOSE = FHIR + "structuredefinition-imposeProfile"
MOBILE = GROVE + "mobile/StructureDefinition/grove-mobile-heart-rate"
HEALTHKIT = GROVE + "healthkit/StructureDefinition/healthkit-observation"
WITHINGS = GROVE + "withings/StructureDefinition/withings-observation"
HEART_RATE = FHIR + "heartrate"
VITAL_SIGNS = FHIR + "vitalsigns"
# Retain terminology bodies only for the bindings inspected by the native fact generator.
RECORDING_METHOD_SYSTEM = GROVE + "mobile/CodeSystem/grove-recording-method"
VERSION_SYSTEM = GROVE + "mobile/CodeSystem/grove-application-version-type"
MDC_SYSTEM = "urn:iso:std:iso:11073:10101"
MDC_CATALOG = "catalog/terminology/iso-11073-10101-concepts.json"
FACT_TERMINOLOGY = {
    VERSION_SYSTEM,
    "http://hl7.org/fhir/ValueSet/device-status", "http://hl7.org/fhir/device-status",
    "http://hl7.org/fhir/ValueSet/device-nametype", "http://hl7.org/fhir/device-nametype",
    RECORDING_METHOD_SYSTEM, GROVE + "mobile/ValueSet/grove-recording-method",
    GROVE + "mobile/CodeSystem/grove-mobile-measurement", GROVE + "mobile/ValueSet/grove-mobile-measurement",
    "http://hl7.org/fhir/ValueSet/ucum-bodyweight", "http://hl7.org/fhir/ValueSet/ucum-vitals-common",
    "http://hl7.org/fhir/ValueSet/observation-status", "http://hl7.org/fhir/observation-status",
    *(GROVE + f"{guide}/{kind}/{name}" for guide, name in (
        ("healthkit", "healthkit-source-type"), ("healthkit", "healthkit-heart-rate-motion-context"),
        ("providers", "provider-source-type"), ("providers", "provider"),
    ) for kind in ("ValueSet", "CodeSystem")),
}

# ElementDefinition fields with direct validation semantics. Retain the full value,
# including type/profile metadata, binding extensions and complete FHIRPath expressions.
RULE_FIELDS = {
    "min", "max", "type", "slicing", "sliceIsConstraining", "binding", "constraint",
    "contentReference", "maxLength", "condition", "meaningWhenMissing", "orderMeaning",
    "defaultValue", "isModifier", "isModifierReason", "mustSupport", "extension", "modifierExtension",
}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def verified(path, expected):
    data = path.read_bytes()
    if digest(data) != expected:
        raise ValueError(f"SHA-256 mismatch: {path.name}")
    return data


def canonical_json(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def package_key(metadata):
    return metadata["name"] + "#" + metadata["version"]


def imposed(resource):
    return [entry["valueCanonical"] for entry in resource.get("extension", [])
            if entry["url"] == IMPOSE]


def load_packages(evidence: Path, assets: Path):
    if SOURCE_EVIDENCE_SHA is not None:
        raise ValueError("the current guide pin requires public source evidence")
    manifest = json.loads(verified(assets / "manifest.json", VALIDATOR_MANIFEST_SHA))
    provenance = json.loads(verified(evidence / f"build-provenance-{VERSION}.json", PROVENANCE_SHA))
    release_bytes = verified(evidence / f"release-manifest-{VERSION}.json", provenance["releaseManifestSha256"])
    release = json.loads(release_bytes)
    if (manifest["contractRevision"], provenance["sourceRevision"], release["releaseVersion"],
            release["fhirVersion"], manifest["guideSnapshot"]["packageVersion"]) != (
            REVISION, REVISION, VERSION, "4.0.1", VERSION):
        raise ValueError("unexpected guide revision, version or FHIR release")
    release_guides = {row["packageId"]: row for row in release["guides"]}
    published_hashes = {row["packageId"]: row["sha256"] for row in provenance["packages"]}
    if set(release_guides) != set(published_hashes) or set(release_guides) != {
        row["packageId"] for row in manifest["guides"]
    }:
        raise ValueError("guide inventory disagreement")

    packages, archives, roots = {}, {}, []
    for row in manifest["bootstrap"] + manifest["guides"]:
        archive = assets / "packages" / row["file"]
        archive_bytes = verified(archive, row["sha256"])
        if "packageId" in row:
            name = row["packageId"]
            if published_hashes[name] != row["sha256"]:
                raise ValueError(f"guide archive hash disagreement: {name}")
            verified(evidence / f"{name}-{VERSION}.tgz", row["sha256"])
        with tarfile.open(fileobj=io.BytesIO(archive_bytes)) as tar:
            metadata_bytes = tar.extractfile("package/package.json").read()
        metadata = json.loads(metadata_bytes)
        key = package_key(metadata)
        if key in packages:
            raise ValueError(f"duplicate package: {key}")
        if "packageId" in row:
            if key != row["packageId"] + "#" + VERSION:
                raise ValueError(f"unexpected guide package identity: {key}")
            expected = {"hl7.fhir.r4.core#4.0.1", *release_guides[row["packageId"]]["directDependencies"]}
            actual = {name + "#" + version for name, version in metadata.get("dependencies", {}).items()}
            if expected != actual:
                raise ValueError(f"guide dependency disagreement: {key}")
            roots.append(key)
        cache = assets / "cache" / key / "package" / "package.json"
        if cache.read_bytes() != metadata_bytes:
            raise ValueError(f"cache package identity disagreement: {key}")
        packages[key] = {"sha256": row["sha256"], "dependencies": sorted(
            name + "#" + version for name, version in metadata.get("dependencies", {}).items()
        )}
        archives[key] = archive
    closure = set()
    for root in roots:
        closure.update(distances(root, packages))
    return packages, archives, sorted(roots), closure, provenance


def distances(root, packages):
    """Dependency distances within the exact package graph, with no version substitution."""
    result = {root: 0}
    pending = deque([root])
    while pending:
        key = pending.popleft()
        if key not in packages:
            raise ValueError(f"missing dependency: {key}")
        for child in packages[key]["dependencies"]:
            if child not in result:
                result[child] = result[key] + 1
                pending.append(child)
    return result


class ResourceIndex:
    def __init__(self, packages):
        self.packages = packages
        self.by_url = defaultdict(list)
        self.resources = {}
        self.fingerprints = {}
        self.distances = {}
        self.terminology_members = {}

    def add(self, package, resource, fingerprints=None):
        key = (package, resource["url"], resource.get("version", ""), resource["resourceType"])
        if fingerprints is None:
            fingerprints = resource_fingerprints(resource)
        full, without_narrative = fingerprints
        if key not in self.resources:
            self.resources[key] = resource
            self.fingerprints[key] = {}
            self.by_url[resource["resourceType"], resource["url"]].append(key)
        self.fingerprints[key][full] = without_narrative

    def available(self, source, canonical, resource_type="StructureDefinition"):
        url, _, version = canonical.partition("|")
        if source not in self.distances:
            self.distances[source] = distances(source, self.packages)
        reachable = self.distances[source]
        candidates = [key for key in self.by_url[resource_type, url]
                      if key[0] in reachable and (not version or key[2] == version)]
        return sorted(candidates, key=lambda key: (reachable[key[0]], key))

    def equivalent_core_examples(self, keys):
        return (len(keys) == 2 and {key[0] for key in keys} == {
            "hl7.fhir.r4.core#4.0.1", "hl7.fhir.r4.examples#4.0.1"
        } and all(len(self.fingerprints[key]) == 1 for key in keys)
            and len({next(iter(self.fingerprints[key].values())) for key in keys}) == 1)

    def conflicts(self, candidates):
        """Compare every reachable definition of a business version before choosing a package."""
        versions = defaultdict(list)
        for key in candidates:
            versions[key[2]].append(key)
        result = []
        for version, keys in sorted(versions.items()):
            if self.equivalent_core_examples(keys):
                continue
            definitions = [{"identity": list(key[:3]), "sha256": fingerprint}
                           for key in sorted(keys) for fingerprint in sorted(self.fingerprints[key])]
            if len({item["sha256"] for item in definitions}) > 1:
                result.append({"businessVersion": version, "definitions": definitions})
        return result

    def resolve(self, source, canonical, resource_type="StructureDefinition"):
        candidates = self.available(source, canonical, resource_type)
        if self.conflicts(candidates):
            return []
        # The R4 examples package duplicates core definitions with different generated narrative.
        # Prefer core only when the complete non-narrative resource is independently identical.
        for version in {key[2] for key in candidates}:
            keys = [key for key in candidates if key[2] == version]
            if self.equivalent_core_examples(keys):
                candidates = [key for key in candidates if key not in keys or key[0] != "hl7.fhir.r4.examples#4.0.1"]
        if candidates:
            reachable = self.distances[source]
            depth = min(reachable[key[0]] for key in candidates)
            candidates = [key for key in candidates if reachable[key[0]] == depth]
        return candidates

    def one(self, source, canonical):
        found = self.resolve(source, canonical)
        if len(found) != 1:
            raise ValueError(f"cannot uniquely resolve {canonical} from {source}: {found}")
        return found[0]


def resource_fingerprints(resource):
    return (digest(canonical_json(resource).encode()),
            digest(canonical_json({k: v for k, v in resource.items() if k != "text"}).encode()))


def load_resources(packages, archives, closure, assets, *, additional_terminology=()):
    index = ResourceIndex(packages)
    retained_terminology = FACT_TERMINOLOGY.union(additional_terminology)
    for package in sorted(closure):
        # Read the archive itself and compare the relevant resource files with the validator's cache.
        archive_bytes = verified(archives[package], packages[package]["sha256"])
        with tarfile.open(fileobj=io.BytesIO(archive_bytes), mode="r|gz") as tar:
            for member in tar:
                if not member.isfile() or not member.name.startswith(("package/StructureDefinition-",
                        "package/ValueSet-", "package/CodeSystem-")) or not member.name.endswith(".json"):
                    continue
                raw = tar.extractfile(member).read()
                cache = assets / "cache" / package / member.name
                if cache.read_bytes() != raw:
                    raise ValueError(f"cache resource disagreement: {package}/{member.name}")
                resource = json.loads(raw)
                kind = resource.get("resourceType")
                if kind not in {"StructureDefinition", "ValueSet", "CodeSystem"} or not resource.get("url"):
                    continue
                fingerprints = resource_fingerprints(resource)
                if kind != "StructureDefinition":
                    key = (package, resource["url"], resource.get("version", ""), kind)
                    index.terminology_members.setdefault(key, member.name)
                    if resource["url"] not in retained_terminology:
                        resource = {k: resource[k] for k in ("resourceType", "url", "version", "supplements") if k in resource}
                index.add(package, resource, fingerprints)
    return index


def element_rules(element):
    for field, value in sorted(element.items()):
        if field in RULE_FIELDS or field.startswith(("fixed", "pattern", "minValue", "maxValue", "defaultValue")):
            if field == "constraint":
                for constraint in value:
                    yield "constraint", constraint
            else:
                yield field, value


def element_references(element):
    for item in element.get("type", []):
        code = item["code"]
        if not code.startswith("http://hl7.org/fhirpath/"):
            yield "datatype", FHIR + code, "StructureDefinition"
        for profile in item.get("profile", []):
            yield "typeProfile", profile, "StructureDefinition"
        for profile in item.get("targetProfile", []):
            yield "referenceTarget", profile, "StructureDefinition"
    value_set = element.get("binding", {}).get("valueSet")
    if value_set:
        yield "binding", value_set, "ValueSet"


def reference(index, source, relation, canonical, kind="StructureDefinition"):
    available = index.available(source, canonical, kind)
    conflicts = index.conflicts(available)
    candidates = index.resolve(source, canonical, kind)
    return {"relation": relation, "canonical": canonical, "resourceType": kind,
            "candidates": [list(key[:3]) for key in candidates],
            "availableCandidates": [list(key[:3]) for key in available],
            "definitionConflicts": conflicts,
            "resolution": "conflicting" if conflicts else "resolved" if len(candidates) == 1 else "missing" if not candidates else "ambiguous",
            "executionStatus": "unresolved"}


def content_reference(index, key, canonical):
    profile, separator, target = canonical.partition("#")
    if profile:
        ref = reference(index, key[0], "contentReference", profile)
    else:
        conflicts = index.conflicts([key])
        ref = {"relation": "contentReference", "resourceType": "StructureDefinition",
               "candidates": [] if conflicts else [list(key[:3])], "availableCandidates": [list(key[:3])],
               "definitionConflicts": conflicts,
               "resolution": "conflicting" if conflicts else "resolved", "executionStatus": "unresolved"}
    ref["canonical"] = canonical
    ref["targetElement"] = target
    if ref["resolution"] == "resolved":
        selected = (*ref["candidates"][0], "StructureDefinition")
        if not separator or not target or target not in {
            element["id"] for element in index.resources[selected].get("snapshot", {}).get("element", [])
        }:
            ref["resolution"] = "missing"
    return ref


def reachable_definition_conflicts(index, roots):
    """Inventory conflicting versions even when the conflicting definition is only a transitive dependency."""
    result = []
    for (kind, canonical), keys in sorted(index.by_url.items()):
        if len(keys) == 1 and len(index.fingerprints[keys[0]]) == 1:
            continue
        groups = {}
        for root in roots:
            for conflict in index.conflicts(index.available(root, canonical, kind)):
                token = canonical_json(conflict)
                if token not in groups:
                    groups[token] = {**conflict, "roots": []}
                groups[token]["roots"].append(root)
        result.extend({"resourceType": kind, "canonical": canonical, **group}
                      for group in groups.values())
    return result


def inventory(index, roots, packages, closure, facts, source_sha=None):
    # Base snapshots supply provenance; their constraints are already inherited into the derived
    # snapshot. Imposed profiles apply additionally. Type profiles and datatypes apply conditionally
    # when the element/slice occurs; reference-target profiles apply to the referenced resource.
    profiles = sorted(key for key, resource in index.resources.items()
                      if key[0] in roots and resource["resourceType"] == "StructureDefinition")
    guide_profiles = list(profiles)
    pending = deque(profiles)
    seen = set()
    rules, rule_ids, snapshots = [], {}, []
    def intern(table, identifiers, value):
        token = canonical_json(value)
        if token not in identifiers:
            identifiers[token] = len(table)
            table.append(value)
        return identifiers[token]
    references, reference_ids = [], {}
    while pending:
        key = pending.popleft()
        if key in seen:
            continue
        seen.add(key)
        resource = index.resources[key]
        row = {"identity": list(key[:3]), "type": resource["type"], "kind": resource["kind"],
               "derivation": resource.get("derivation"), "snapshotRules": [], "references": [],
               "snapshotPresent": bool(resource.get("snapshot", {}).get("element"))}
        # Retain profile-level extensions, including unknown ones, without implying implementation.
        for field in ("extension", "modifierExtension", "context", "contextInvariant"):
            for value in resource.get(field, []):
                row["snapshotRules"].append(intern(rules, rule_ids, {
                    "element": "$profile", "kind": field, "value": value, "executionStatus": "unresolved"}))
        links = []
        if resource.get("baseDefinition"):
            links.append(("$profile", "base", resource["baseDefinition"], "StructureDefinition"))
        links.extend(("$profile", "imposed", url, "StructureDefinition") for url in imposed(resource))
        prohibited = set()
        for element in resource.get("snapshot", {}).get("element", []):
            if element.get("max") == "0" or any(
                element["id"].startswith((parent + ".", parent + ":", parent + "/")) for parent in prohibited
            ):
                prohibited.add(element["id"])
            for kind, value in element_rules(element):
                row["snapshotRules"].append(intern(rules, rule_ids, {
                    "element": element["id"], "path": element.get("path", element["id"]),
                    "kind": kind, "value": value, "executionStatus": "unresolved"}))
            links.extend((element["id"], rel, url, kind) for rel, url, kind in element_references(element))
            if content := element.get("contentReference"):
                links.append((element["id"], "contentReference", content, "StructureDefinition"))
        row["prohibitedElements"] = sorted(prohibited)
        for element, relation, canonical, kind in sorted(set(links)):
            ref = (content_reference(index, key, canonical) if relation == "contentReference"
                   else reference(index, key[0], relation, canonical, kind))
            if relation == "referenceTarget":
                ref["targetInstanceResolution"] = "unresolved"
            applicability = "prohibited" if element in prohibited else "profile" if element == "$profile" else "conditional"
            row["references"].append(intern(references, reference_ids, {
                "element": element, "applicability": applicability, **ref}))
            if (applicability != "prohibited" and relation in {"base", "imposed", "typeProfile", "datatype", "contentReference"}
                    and ref["resolution"] == "resolved"):
                pending.append((*ref["candidates"][0], "StructureDefinition"))
        snapshots.append(row)
    return {"schemaVersion": 2, "guideRevision": REVISION, "guideVersion": VERSION,
            **({"sourceEvidenceSHA256": source_sha} if source_sha else {"validatorManifestSHA256": VALIDATOR_MANIFEST_SHA}),
            "buildProvenanceSHA256": PROVENANCE_SHA,
            "packages": {key: {**packages[key], "inClosure": key in closure} for key in sorted(packages)},
            "guideProfiles": [list(key[:3]) for key in guide_profiles],
            "snapshots": sorted(snapshots, key=lambda row: row["identity"]),
            "rules": rules, "references": references,
            "reachableDefinitionConflicts": reachable_definition_conflicts(index, roots),
            "resolutionPolicy": "Compare all reachable definitions of the same resource type, canonical and business version before package precedence. Conflicts and ties remain unresolved. Equivalent R4 core/examples resources prefer core.",
            "applicabilityPolicy": {
                "snapshot": "Effective inherited constraints at that profile's element and slice.",
                "base": "Inheritance provenance. Derived snapshots already state their inherited rules.",
                "imposed": "Additional effective profile, including its inherited snapshot.",
                "conditional": "Datatype and profile alternatives apply only when the matching element or reference target occurs.",
                "prohibited": "Element or ancestor has max=0. The prohibiting rule remains applicable.",
                "contentReference": "Snapshot element target identity is inventoried. Execution remains unresolved.",
                "referenceTarget": "Target profile definition identity is inventoried. Instance resolution remains unresolved.",
            },
            "heartRateProfileApplications": {
                "mobile": {"profiles": [MOBILE], "additional": [HEART_RATE], "inherited": [VITAL_SIGNS]},
                "healthKit": {"profiles": [MOBILE, HEALTHKIT], "additional": [HEART_RATE], "inherited": [VITAL_SIGNS]},
                "withings": {"profiles": [MOBILE, WITHINGS], "additional": [HEART_RATE], "inherited": [VITAL_SIGNS]},
            },
            "ruleExecutionStatus": "unresolved", "nativeAdmissionQualified": False,
            "heartRateFacts": facts}


def heart_rate_rule_coverage(index, report, facts):
    """Bind only the predicates whose exact semantics the typed scalar checks implement."""
    expected_status_binding = {
        "strength": "required", "valueSet": facts["statusValueSet"],
        "extension": [{"url": FHIR + "elementdefinition-bindingName", "valueString": "ObservationStatus"}],
        "description": "Codes providing the status of an observation.",
    }
    r4_status_binding = {
        "strength": "required", "valueSet": facts["statusValueSet"],
        "extension": [{"url": FHIR + "elementdefinition-bindingName", "valueString": "Status"}],
    }
    if facts["statusValueSet"] != "http://hl7.org/fhir/ValueSet/observation-status|4.0.1":
        raise ValueError("unsupported heart-rate status binding")
    expressions = {
        "obs6": ("obs-6", "dataAbsentReason.empty() or value.empty()"),
        "mobileResult": ("grove-mobile-result-1", "value.exists() or component.where(value.exists() or dataAbsentReason.exists()).exists() or hasMember.exists() or dataAbsentReason.exists()"),
        "vs2": ("vs-2", "(component.empty() and hasMember.empty()) implies (dataAbsentReason.exists() or value.exists())"),
    }
    profiles = []
    for canonical in (MOBILE, HEART_RATE, VITAL_SIGNS, HEALTHKIT, WITHINGS):
        [row] = [row for row in report["snapshots"] if row["identity"][1] == canonical]
        key = (*row["identity"], "StructureDefinition")
        if complete_binding_codes(index, key[0], facts["statusValueSet"]) != facts["statusCodes"]:
            raise ValueError(f"unsupported status terminology in {canonical}")
        if rows(index.resources[key])["Observation.status"]["type"] != [{"code": "code"}]:
            raise ValueError(f"unsupported status type in {canonical}")
        mapped = {}

        def bind(check, element, kind, value):
            identifiers = [identifier for identifier in row["snapshotRules"]
                           if report["rules"][identifier]["element"] == element
                           and report["rules"][identifier]["kind"] == kind
                           and (kind != "constraint" or report["rules"][identifier]["value"]["key"] == value[0])]
            if len(identifiers) != 1:
                raise ValueError(f"unsupported {check} rule in {canonical}")
            [identifier] = identifiers
            rule = report["rules"][identifier]
            actual = rule["value"]
            expected_path = element.replace(":HeartRateCode", "")
            source_element = rows(index.resources[key])[element]
            if (rule.get("path") != expected_path or source_element["path"] != expected_path
                    or (kind, actual) not in list(element_rules(source_element))):
                raise ValueError(f"unsupported {check} rule provenance in {canonical}")
            if kind == "constraint":
                expected_source = {
                    "obs6": FHIR + "Observation",
                    "mobileResult": GROVE + "mobile/StructureDefinition/grove-mobile-observation",
                    "vs2": None if canonical == VITAL_SIGNS else VITAL_SIGNS,
                }[check]
                matches = (actual["key"] == value[0] and actual.get("expression") == value[1]
                           and actual["severity"] == "error" and actual.get("source") == expected_source
                           and ("source" in actual) == (expected_source is not None))
            else:
                matches = actual == value
            if not matches:
                raise ValueError(f"unsupported {check} rule value in {canonical}")
            mapped[check] = {"ruleID": identifier, "fingerprint": digest(canonical_json({
                "profile": row["identity"], "rule": rule,
            }).encode())}

        bind("statusMinimum", "Observation.status", "min", 1)
        bind("statusMaximum", "Observation.status", "max", "1")
        r4 = canonical in {HEART_RATE, VITAL_SIGNS}
        bind("statusBinding", "Observation.status", "binding", r4_status_binding if r4 else expected_status_binding)
        bind("obs6", "Observation", "constraint", expressions["obs6"])
        bind("vs2" if r4 else "mobileResult", "Observation", "constraint", expressions["vs2" if r4 else "mobileResult"])
        if canonical == MOBILE:
            bind("primaryPattern", "Observation.code", "patternCodeableConcept", {"coding": [facts["code"]]})
        if canonical == HEART_RATE:
            slice_element = "Observation.code.coding:HeartRateCode"
            if facts["codeSlice"] != [1, 1]:
                raise ValueError("unsupported heart-rate slice cardinality")
            bind("sliceMinimum", slice_element, "min", 1)
            bind("sliceMaximum", slice_element, "max", "1")
            bind("sliceSystem", slice_element + ".system", "fixedUri", facts["code"]["system"])
            bind("sliceCode", slice_element + ".code", "fixedCode", facts["code"]["code"])
            if rows(index.resources[key])["Observation.code.coding"]["slicing"] != {
                "discriminator": [{"type": "value", "path": "code"}, {"type": "value", "path": "system"}],
                "ordered": False, "rules": "open",
            }:
                raise ValueError("unsupported heart-rate slice discriminator")
        profiles.append({
            "identity": row["identity"],
            "mapped": mapped,
            "unmappedRuleIDs": sorted(set(row["snapshotRules"]) - {item["ruleID"] for item in mapped.values()}),
            "unresolvedReferenceIDs": sorted(set(row["references"])),
            "executionStatus": "unresolved",
            "complete": False,
        })
    return profiles


# JSON occurrence shapes are derived from the pinned R4 type and its original
# wire multiplicity, not from the profile's potentially narrowed cardinality.
STRUCTURAL_WIRE_KINDS = {
    "string": {"base64Binary", "canonical", "code", "date", "dateTime", "id", "instant", "markdown",
               "oid", "string", "time", "uri", "url", "uuid", "http://hl7.org/fhirpath/System.String"},
    "number": {"decimal", "integer", "positiveInt", "unsignedInt"},
    "boolean": {"boolean"},
    "object": {"Annotation", "Attachment", "BackboneElement", "CodeableConcept", "Coding", "ContactDetail",
               "ContactPoint", "Dosage", "Identifier", "Meta", "Narrative", "Period", "Quantity",
               "Reference", "RelatedArtifact", "Signature", "UsageContext"},
}


def structural_wire_shape(element, original, field, *, additional_object_types=()):
    types = element.get("type", [])
    if len(types) != 1:
        return None
    code = types[0]["code"]
    kinds = [kind for kind, codes in STRUCTURAL_WIRE_KINDS.items() if code in codes or (kind == "object" and code in additional_object_types)]
    base = element.get("base", {})
    if (len(kinds) != 1 or base.get("path", "").rsplit(".", 1)[-1] != field
            or base.get("max") not in {"1", "*"} or original.get("max") != base["max"]
            or [item["code"] for item in original.get("type", [])] != [code]
            or original.get("contentReference")):
        return None
    return {"field": field, "repeating": base["max"] == "*", "wireKind": kinds[0]}


def structural_bounds(element, repeating):
    minimum, maximum = element.get("min"), element.get("max")
    finite = isinstance(maximum, str) and maximum.isascii() and maximum.isdecimal()
    if (type(minimum) is not int or not 0 <= minimum <= 2147483647
            or not (maximum == "*" or finite)
            or (finite and not minimum <= int(maximum) <= 2147483647)
            or (not repeating and (not finite or int(maximum) > 1))):
        return None
    return minimum, int(maximum) if finite else None


def unambiguous_structural_member(element, field, sliced_paths):
    return not ("[" in field or "extension" in field.lower() or field in {"contained", "implicitRules"}
                or element.get("slicing") or element.get("sliceName") or element.get("sliceIsConstraining")
                or element.get("contentReference") or element["id"] in sliced_paths)


def structural_rule_coverage(index, report):
    """Inventory direct non-sliced resource cardinalities and simple literal predicates."""
    rules = report["rules"]
    profiles, descriptors, descriptor_indexes, abstract_profiles = [], [], {}, []
    reasons = defaultdict(int)
    for row in report["snapshots"]:
        if row["kind"] != "resource":
            continue
        key = (*row["identity"], "StructureDefinition")
        resource = index.resources[key]
        if resource.get("abstract") is True:
            abstract_profiles.append(row["identity"])
            continue
        elements = rows(resource)
        core_candidates = index.resolve(key[0], FHIR + row["type"] + "|4.0.1")
        core_elements = (rows(index.resources[core_candidates[0]])
                         if len(core_candidates) == 1 and core_candidates[0][0] == "hl7.fhir.r4.core#4.0.1" else {})
        sliced_paths = {identifier.split(":", 1)[0] for identifier in elements if ":" in identifier}
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            by_element[rules[identifier]["element"]].append(identifier)
        profile_fields = []
        for element_id, element in elements.items():
            path = element["path"]
            parts = path.split(".")
            if len(parts) != 2 or parts[0] != row["type"] or path != element_id:
                reasons["nonDirectOrSlice"] += 1
                continue
            field = parts[1]
            if not unambiguous_structural_member(element, field, sliced_paths):
                reasons["choiceSliceExtensionOrSpecial"] += 1
                continue
            types = element.get("type", [])
            if len(types) != 1:
                reasons["unsupportedType"] += 1
                continue
            shape = structural_wire_shape(element, core_elements.get(path, {}), field)
            if shape is None:
                reasons["unknownWireShape"] += 1
                continue
            bounds = structural_bounds(element, shape["repeating"])
            if bounds is None:
                reasons["unsupportedCardinality"] += 1
                continue
            minimum, maximum = bounds
            finite = maximum is not None
            checks = []
            source_rules = list(element_rules(element))
            for identifier in by_element[element_id]:
                rule = rules[identifier]
                field_kind, value = rule["kind"], rule["value"]
                if rule.get("path") != path or (field_kind, value) not in source_rules:
                    raise ValueError(f"structural rule inventory disagreement: {row['identity']} {element_id}")
                if field_kind == "min" and minimum > 0:
                    checks.append({"ruleID": identifier, "predicate": "minimum", "bound": value})
                elif field_kind == "max" and finite:
                    checks.append({"ruleID": identifier, "predicate": "maximum", "bound": int(value)})
                elif field_kind == "type" and value == [{"code": "boolean"}]:
                    checks.append({"ruleID": identifier, "predicate": "booleanType"})
                elif (field_kind in {"fixedCode", "patternCode"} and types == [{"code": "code"}]
                      and isinstance(value, str) and value and value.isascii()
                      and all(c.isalnum() or c in "._-" for c in value)):
                    checks.append({"ruleID": identifier, "predicate": "literalCode", "value": value})
            if not checks:
                reasons["noSupportedRestrictingRule"] += 1
                continue
            # A field descriptor is shared only when its exact inventory rule IDs and wire shape agree.
            description = {**shape, "checks": checks}
            token = canonical_json(description)
            if token not in descriptor_indexes:
                descriptor_indexes[token] = len(descriptors)
                descriptors.append(description)
            profile_fields.append(descriptor_indexes[token])
        profiles.append({"identity": row["identity"], "resourceType": row["type"],
                         "fieldIndexes": profile_fields, "executionStatus": "unresolved", "complete": False})
    return {"profiles": profiles, "fields": descriptors, "unmappedAbstractProfiles": abstract_profiles,
            "excludedElementCounts": dict(sorted(reasons.items())),
            "scope": "Direct unsliced R4 resource members, finite cardinalities, positive minima, literal Boolean type and plain code fixed/pattern. Missing literal occurrences and ambiguous wire shapes defer.",
            "fingerprint": "SHA-256 of canonical JSON with profile identity and exact inventory rule, as in heartRateRuleCoverage."}


def core_structural_chain(index, source, resource_type, parts, *, ordinary=False):
    """Follow core inline fields, falling back to an exact R4 datatype snapshot at a typed boundary."""
    def definition(code):
        resolved = index.resolve(source, FHIR + code + "|4.0.1")
        if len(resolved) != 1 or resolved[0][0] != "hl7.fhir.r4.core#4.0.1":
            return {}
        return rows(index.resources[resolved[0]])

    elements = definition(resource_type)
    original_path = resource_type
    previous = None
    chain = []
    for field in parts:
        element = elements.get(original_path + "." + field)
        if element is None and previous is not None:
            types = previous.get("type", [])
            if len(types) != 1 or types[0]["code"] not in STRUCTURAL_WIRE_KINDS["object"] - {"BackboneElement"}:
                return None
            code = types[0]["code"]
            elements = definition(code)
            element = elements.get(code + "." + field)
        if element is None or element.get("contentReference"):
            return None
        if ordinary:
            sliced = {identifier.split(":", 1)[0].split("/", 1)[0] for identifier in elements
                      if ":" in identifier or "/" in identifier}
            if not unambiguous_structural_member(element, field, sliced):
                return None
        chain.append(element)
        previous = element
        original_path = element["id"]
    return chain


def required_imposed_profiles(root, snapshots, references):
    """Traverse effective profile prerequisites, retaining unresolved base/imposed edges."""
    pending, visited, imposed_profiles, unresolved = [tuple(root)], set(), set(), set()
    while pending:
        identity = pending.pop()
        if identity in visited:
            continue
        visited.add(identity)
        for identifier in snapshots[identity]["references"]:
            reference = references[identifier]
            if reference["relation"] not in {"base", "imposed"} or reference["applicability"] != "profile":
                continue
            candidates = reference["candidates"]
            if reference["resolution"] != "resolved" or len(candidates) != 1 or tuple(candidates[0]) not in snapshots:
                unresolved.add(identifier)
                continue
            target = tuple(candidates[0])
            if reference["relation"] == "imposed":
                imposed_profiles.add(target)
            pending.append(target)
    return [list(identity) for identity in sorted(imposed_profiles - {tuple(root)})], sorted(unresolved)


def nested_structural_rule_coverage(index, report, direct, *, terminal_object_types=None):
    """Project cardinality at each reached parent occurrence; never enter a sliced/choice path."""
    rules = report["rules"]
    snapshots = {tuple(row["identity"]): row for row in report["snapshots"]}
    descriptors, descriptor_indexes, profiles, reasons, chain_cache = [], {}, [], defaultdict(int), {}
    for direct_profile in direct["profiles"]:
        identity = direct_profile["identity"]
        row = snapshots[tuple(identity)]
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        sliced_paths = {identifier.split(":", 1)[0] for identifier in elements if ":" in identifier}
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            by_element[rules[identifier]["element"]].append(identifier)
        profile_fields = []
        for element_id, element in elements.items():
            parts = element["path"].split(".")
            if len(parts) < 3:
                continue
            if element_id != element["path"] or len(parts) > 9 or parts[0] != row["type"]:
                reasons["sliceOrUnsupportedDepth"] += 1
                continue
            if terminal_object_types is not None:
                types = element.get("type", [])
                if (len(parts) > 5 or len(types) != 1 or set(types[0]) != {"code"}
                        or types[0]["code"] not in terminal_object_types):
                    continue
            prefix_ids = [".".join(parts[:i]) for i in range(2, len(parts) + 1)]
            members = [elements.get(prefix) for prefix in prefix_ids]
            if (any(member is None or member["id"] != member["path"] or
                    not unambiguous_structural_member(member, field, sliced_paths)
                    for member, field in zip(members, parts[1:]))
                    or any(member.get("max") == "0" for member in members[:-1])):
                reasons["ambiguousOrProhibitedAncestor"] += 1
                continue
            key = (identity[0], row["type"], tuple(parts[1:]))
            if key not in chain_cache:
                chain_cache[key] = core_structural_chain(index, *key)
            originals = chain_cache[key]
            if originals is None:
                reasons["unresolvedCorePath"] += 1
                continue
            if terminal_object_types is not None:
                from generate_grove_fhir_inherited_invariants import core_definition
                code = types[0]["code"]
                authority = core_definition(index, identity[0], code)
                if authority is None or originals[-1].get("type") != types:
                    continue
                definition = index.resources[authority[0]]
                if (definition.get("kind") != "complex-type" or definition.get("type") != code
                        or definition.get("abstract") is not False or definition.get("derivation") != "specialization"
                        or definition.get("baseDefinition") != FHIR + terminal_object_types[code]):
                    continue
            shapes = [structural_wire_shape(member, original, field,
                                            additional_object_types=(terminal_object_types or ()) if member is element else ())
                      for member, original, field in zip(members, originals, parts[1:])]
            if any(shape is None for shape in shapes) or any(shape["wireKind"] != "object" for shape in shapes[:-1]):
                reasons["unprovedWirePath"] += 1
                continue
            bounds = [structural_bounds(member, shape["repeating"]) for member, shape in zip(members, shapes)]
            if any(bound is None for bound in bounds):
                reasons["unsupportedCardinality"] += 1
                continue
            minimum, maximum = bounds[-1]
            checks = []
            source_rules = list(element_rules(element))
            for identifier in by_element[element_id]:
                rule = rules[identifier]
                kind, value = rule["kind"], rule["value"]
                if rule.get("path") != element["path"] or (kind, value) not in source_rules:
                    raise ValueError(f"nested rule inventory disagreement: {identity} {element_id}")
                if kind == "min" and minimum > 0:
                    checks.append({"ruleID": identifier, "predicate": "minimum", "bound": value})
                elif kind == "max" and maximum is not None:
                    checks.append({"ruleID": identifier, "predicate": "maximum", "bound": maximum})
            if not checks:
                reasons["noSupportedRestrictingRule"] += 1
                continue
            descriptor = {**shapes[-1], "parents": shapes[:-1], "checks": checks}
            token = canonical_json(descriptor)
            if token not in descriptor_indexes:
                descriptor_indexes[token] = len(descriptors)
                descriptors.append(descriptor)
            profile_fields.append(descriptor_indexes[token])
        direct_ids = {check["ruleID"] for i in direct_profile["fieldIndexes"] for check in direct["fields"][i]["checks"]}
        nested_ids = {check["ruleID"] for i in profile_fields for check in descriptors[i]["checks"]}
        if direct_ids & nested_ids:
            raise ValueError(f"overlapping direct/nested rule identity: {identity}")
        effective = set(row["snapshotRules"])
        if not (direct_ids | nested_ids) <= effective:
            raise ValueError(f"unowned structural obligation: {identity}")
        required_imposed, unresolved_prerequisites = required_imposed_profiles(identity, snapshots, report["references"])
        profiles.append({"identity": identity, "resourceType": row["type"], "fieldIndexes": profile_fields,
                         "effectiveRuleCount": len(effective),
                         "requiredImposedProfiles": required_imposed,
                         "unresolvedProfileReferenceIDs": unresolved_prerequisites,
                         "unmappedRuleIDs": sorted(effective - direct_ids - nested_ids),
                         "unresolvedReferenceIDs": sorted(set(row["references"])),
                         "executionStatus": "unresolved", "complete": False})
    return {"profiles": profiles, "fields": descriptors, "excludedElementCounts": dict(sorted(reasons.items())),
            "scope": "Positive minima and finite maxima at each exactly reached unsliced nested parent."}


def structural_swift(coverage, rules, quote, array, *, nested=False):
    prefix = "nestedStructural" if nested else "structural"
    lines = ["", f"    // Shared descriptors for {'nested' if nested else 'direct'} structural predicates.",
             f"    static let {prefix}Fields: [StructuralRuleEvaluator.Field] = ["]
    for field in coverage["fields"]:
        parents = ""
        if nested:
            members = [f'.init(name: {quote(p["field"])}, repeating: {str(p["repeating"]).lower()}, wireKind: .{p["wireKind"]})'
                       for p in field["parents"]]
            parents = "parents: [" + ", ".join(members) + "], "
        if "identifierSliceBindingField" in field:
            parents += f'identifierSliceBindingField: {field["identifierSliceBindingField"]}, '
        text = (f'        .init(name: {quote(field["field"])}, repeating: {str(field["repeating"]).lower()}, '
                f'wireKind: .{field["wireKind"]}, {parents}checks: [')
        lines.append(text)
        for check in field["checks"]:
            identifier = check["ruleID"]
            predicate = "." + check["predicate"]
            if "bound" in check:
                predicate += f'({check["bound"]})'
            if "value" in check:
                predicate += f'({quote(check["value"])})'
            lines.append(f'            .init(id: {identifier}, canonicalRule: {quote(canonical_json(rules[identifier]))}, predicate: {predicate}),')
        lines.append("        ]),")
    profile_type = "NestedProfile" if nested else "Profile"
    lines.extend(["    ]", "", f"    static let {prefix}Profiles: [[String]: StructuralRuleEvaluator.{profile_type}] = ["])
    for profile in coverage["profiles"]:
        identity = profile["identity"]
        if nested:
            imposed_profiles = "[" + ", ".join(array(identity) for identity in profile["requiredImposedProfiles"]) + "]"
            slices = f', identifierSliceBindings: {profile["identifierSliceBindings"]}' if "identifierSliceBindings" in profile else ""
            lines.append(f'        {array(identity)}: .init(fields: {profile["fieldIndexes"]}, '
                         f'effectiveRuleCount: {profile["effectiveRuleCount"]}, unmappedRuleCount: {len(profile["unmappedRuleIDs"])}, '
                         f'unresolvedReferenceCount: {len(profile["unresolvedReferenceIDs"])}, '
                         f'requiredImposedProfiles: {imposed_profiles}, '
                         f'unresolvedProfileReferenceIDs: {profile["unresolvedProfileReferenceIDs"]}{slices}),')
        else:
            lines.append(f'        {array(identity)}: .init(resourceType: {quote(profile["resourceType"])}, '
                         f'canonicalIdentity: {quote(canonical_json(identity))}, fields: {profile["fieldIndexes"]}),')
    lines.extend(["    ]"])
    return lines


def rows(resource):
    return {element["id"]: element for element in resource["snapshot"]["element"]}


def card(element):
    return [element["min"], None if element["max"] == "*" else int(element["max"])]


def coding(element):
    [value] = element["patternCodeableConcept"]["coding"]
    return {key: value[key] for key in ("system", "code")}


def profile_extension(index, source, element, fixed=None):
    [kind] = element["type"]
    [profile] = kind["profile"]
    if kind["code"] != "Extension":
        raise ValueError("adapter extension slice is no longer an Extension")
    definition = index.resources[index.one(source, profile)]
    value = rows(definition)["Extension.value[x]"]
    if [item["code"] for item in value["type"]] != ["code"] or card(value) != [1, 1]:
        raise ValueError(f"adapter extension is no longer a required code: {profile}")
    binding = value["binding"]
    if binding["strength"] != "required":
        raise ValueError(f"adapter extension no longer has a required binding: {profile}")
    return {"profile": profile, "cardinality": card(element), "fixedCode": fixed, "valueSet": binding["valueSet"]}


def complete_binding_codes(index, source, canonical):
    [value_set_key] = index.resolve(source, canonical, "ValueSet")
    value_set = index.resources[value_set_key]
    compose = value_set["compose"]
    [include] = compose["include"]
    if set(compose) != {"include"} or set(include) != {"system"}:
        raise ValueError(f"{canonical} is not a single complete code system")
    [system_key] = index.resolve(value_set_key[0], include["system"], "CodeSystem")
    system = index.resources[system_key]
    if system["content"] != "complete" or system["caseSensitive"] is not True:
        raise ValueError(f"{canonical} code system is not complete and case-sensitive")
    return complete_system_codes(system, canonical)


def complete_system_codes(system, canonical):
    """Flatten a complete code system after the caller proves its binding semantics."""
    pending = list(system["concept"])
    codes = []
    while pending:
        concept = pending.pop()
        codes.append(concept["code"])
        pending.extend(concept.get("concept", []))
    if len(codes) != len(set(codes)):
        raise ValueError(f"duplicate code in {canonical}")
    return sorted(codes)


def guide_profile(index, roots, canonical):
    [key] = [key for key in index.by_url["StructureDefinition", canonical] if key[0] in roots]
    if index.one(key[0], canonical) != key:
        raise ValueError(f"candidate guide profile is not uniquely resolved: {canonical}")
    return key, index.resources[key]


def producer_catalogs(evidence, provenance):
    # Source precision is a producer-catalog requirement rather than a snapshot constraint.
    machine = provenance["machineContracts"]
    archive = evidence / machine["archive"]
    archive_bytes = verified(archive, machine["archiveSha256"])
    with tarfile.open(fileobj=io.BytesIO(archive_bytes)) as tar:
        names = (
            "catalog/measurement-catalog.json", "catalog/profile-claims.json",
            "catalog/healthkit-adapter.json", "catalog/providers-adapter.json",
            "catalog/exchange-protocol.json", MDC_CATALOG,
        )
        members = tar.getmembers()
        files = {}
        for name in names:
            matches = [member for member in members if member.name == name and member.isfile()]
            if len(matches) != 1 or sum(member.name == name for member in members) != 1:
                raise ValueError(f"missing or ambiguous verified catalog: {name}")
            files[name] = tar.extractfile(matches[0]).read()
    return files


def catalogs_from_files(files, profile_claims=None):
    if profile_claims is None:
        profile_claims = json.loads(files["catalog/profile-claims.json"])
    return (json.loads(files["catalog/measurement-catalog.json"]),
            profile_claims["observationAdapterClaim"],
            json.loads(files["catalog/healthkit-adapter.json"]),
            json.loads(files["catalog/providers-adapter.json"]))


def grouped_panel_codes(provider, measurement_id, component_ids):
    [group] = [row for row in provider["groupedMappings"]
               if row["status"] == "supported" and row.get("measurementIds") == [measurement_id]]
    matching = [(row, element) for row in provider["sourceTypes"] for element in row.get("elements", [])
                if measurement_id in element.get("measurementIds", []) and element["status"] == "supported"]
    expected_pairs = {("getmeas:9", "diastolic"), ("getmeas:10", "systolic")}
    if (measurement_id != "blood-pressure" or set(component_ids) != {component for _, component in expected_pairs}
            or len(matching) != len(component_ids) or len(group["members"]) != len(component_ids)
            or len(set(group["members"])) != len(component_ids)
            or set(group["members"]) != {row["token"] for row, _ in matching}
            or {(row["token"], element.get("component")) for row, element in matching} != expected_pairs
            or any(row["status"] != "supported" or element["measurementIds"] != [measurement_id]
                   or element.get("groupedMapping") != group["token"] for row, element in matching)
            or group["outputRole"] != "blood-pressure-panel" or group["outputDiscriminator"] != "single"):
        raise ValueError("Withings grouped panel source lineage disagrees with the component catalog")
    return ["withings/" + group["token"]], sorted("withings/" + token for token in group["members"])


def adapter_codes(index, measurement_id, healthkit_catalog, providers_catalog,
                  healthkit_source, healthkit_binding, withings_source, withings_binding, *,
                  withings_expected=True, grouped_components=()):
    healthkit_codes = sorted(row["sourceTypeIdentifier"] for row in healthkit_catalog["rows"]
                            if row["status"] == "supported" and measurement_id in row.get("measurementIDs", []))
    [provider] = [row for row in providers_catalog["providers"] if row["id"] == "withings"]
    if provider["observationProfile"] != WITHINGS:
        raise ValueError("unexpected Withings adapter profile")
    member_codes = []
    if grouped_components:
        withings_codes, member_codes = grouped_panel_codes(provider, measurement_id, grouped_components)
        if not set(member_codes) <= set(complete_binding_codes(index, withings_source, withings_binding)):
            raise ValueError("grouped panel member codes disagree with required source binding")
    else:
        withings_codes = sorted("withings/" + row["token"] for row in provider.get("sourceTypes", []) + provider.get("groupedMappings", [])
                               if row["status"] == "supported" and any(
                                   measurement_id in item.get("measurementIds", []) and item["status"] == "supported"
                                   for item in row.get("elements", [])))
    if not healthkit_codes or bool(withings_codes) != withings_expected:
        raise ValueError(f"source catalog adapter support disagrees for {measurement_id}")
    for source, codes, binding in ((healthkit_source, healthkit_codes, healthkit_binding),
                                   (withings_source, withings_codes, withings_binding)):
        if codes and (len(codes) != len(set(codes)) or not set(codes) <= set(complete_binding_codes(index, source, binding))):
            raise ValueError(f"source catalog codes disagree with required binding: {binding}")
    return healthkit_codes, withings_codes, member_codes


def heart_rate_facts(index, roots, catalogs):
    catalog, claims, healthkit_catalog, providers_catalog = catalogs
    mobile_key, mobile = guide_profile(index, roots, MOBILE)
    healthkit_key, healthkit = guide_profile(index, roots, HEALTHKIT)
    withings_key, withings = guide_profile(index, roots, WITHINGS)
    heart_key = index.one(mobile_key[0], HEART_RATE)
    heart = index.resources[heart_key]
    vital_key = index.one(heart_key[0], VITAL_SIGNS)
    if imposed(mobile) != [HEART_RATE] or heart["baseDefinition"] != VITAL_SIGNS:
        raise ValueError("heart-rate imposed/inherited profile chain changed")
    m, h, w, r = map(rows, (mobile, healthkit, withings, heart))
    v = rows(index.resources[vital_key])
    category = coding(m["Observation.category"])
    code = coding(m["Observation.code"])
    for field, expected in (("Observation.category:VSCat.coding", category),
                            ("Observation.code.coding:HeartRateCode", code)):
        for key, suffix in (("system", "fixedUri"), ("code", "fixedCode")):
            if r[field + "." + key][suffix] != expected[key]:
                raise ValueError(f"Mobile and R4 coding disagree: {field}")
    for field, suffix in (("system", "fixedUri"), ("code", "fixedCode")):
        if m["Observation.value[x]." + field][suffix] != r["Observation.value[x]:valueQuantity." + field][suffix]:
            raise ValueError(f"Mobile and R4 quantity disagree: {field}")
    effective = [item["code"] for item in m["Observation.effective[x]"]["type"]]
    if set(effective) != {"dateTime", "Period"} or {
        item["code"] for item in r["Observation.effective[x]"]["type"]
    } != set(effective):
        raise ValueError("effective choice changed")
    if [item["code"] for item in m["Observation.value[x]"]["type"]] != ["Quantity"]:
        raise ValueError("heart rate is no longer a Quantity")
    for name in ("Observation.status", "Observation.subject", "Observation.effective[x]", "Observation.value[x]",
                 "Observation.dataAbsentReason"):
        if card(m[name]) != card(r[name]):
            raise ValueError(f"Mobile and imposed cardinalities disagree: {name}")
    if card(v["Observation.category:VSCat"]) != card(r["Observation.category:VSCat"]):
        raise ValueError("R4 Vital Signs category slice changed")
    if (claims["cardinality"] != 2 or not claims["inheritedProfilesAreNotDeclared"]
            or not {HEALTHKIT, WITHINGS} <= set(claims["adapterProfiles"])
            or HEART_RATE not in claims["forbiddenExplicitProfiles"]):
        raise ValueError("heart-rate explicit profile claims changed")
    [measurement] = [row for row in catalog["measurements"] if row["id"] == "heart-rate"]
    if (catalog["canonicalRoot"] + "/" + measurement["profile"] != MOBILE
            or measurement["standardProfile"] != HEART_RATE
            or measurement["code"] != code
            or {k: measurement["category"][k] for k in ("system", "code")} != category
            or measurement["quantity"]["system"] != m["Observation.value[x].system"]["fixedUri"]
            or measurement["quantity"]["code"] != m["Observation.value[x].code"]["fixedCode"]
            or measurement["effective"] != "dateTime-or-Period"):
        raise ValueError("heart-rate measurement catalog and snapshots disagree")
    hk_extension = profile_extension(index, healthkit_key[0], h["Observation.extension:healthKitSourceType"])
    withings_extension = profile_extension(index, withings_key[0], w["Observation.extension:providerSourceType"])
    healthkit_codes, withings_codes, _ = adapter_codes(
        index, "heart-rate", healthkit_catalog, providers_catalog, healthkit_key[0],
        hk_extension["valueSet"], withings_key[0], withings_extension["valueSet"])
    motion_binding = h["Observation.component:heartRateMotionContext.value[x]"]["binding"]["valueSet"]
    policy = catalog["effectiveCanonicalization"]["sourcePrecisionOverrides"]
    if "withings" not in policy["adapters"] or policy["precision"] != "source" or policy["rounding"] != "none":
        raise ValueError("Withings source timestamp precision changed")
    selected = set()
    for key in (mobile_key, healthkit_key, withings_key):
        selected.update(distances(key[0], index.packages))
    return {
        "mobileProfile": MOBILE, "healthKitProfile": HEALTHKIT, "withingsProfile": WITHINGS,
        "adapterClaimCardinality": claims["cardinality"],
        "imposedProfiles": [HEART_RATE], "inheritedProfiles": [VITAL_SIGNS],
        "category": category, "categorySlice": card(r["Observation.category:VSCat"]),
        "code": code, "codeSlice": card(r["Observation.code.coding:HeartRateCode"]),
        "status": card(m["Observation.status"]), "statusValueSet": m["Observation.status"]["binding"]["valueSet"],
        "statusCodes": complete_binding_codes(index, mobile_key[0], m["Observation.status"]["binding"]["valueSet"]),
        "subject": card(m["Observation.subject"]), "subjectProfiles": m["Observation.subject"]["type"][0]["targetProfile"],
        "effective": card(m["Observation.effective[x]"]), "effectiveTypes": effective,
        "value": card(m["Observation.value[x]"]), "quantityValue": card(m["Observation.value[x].value"]),
        "quantityUnit": card(r["Observation.value[x]:valueQuantity.unit"]),
        "quantityComparator": card(m["Observation.value[x].comparator"]),
        "quantitySystem": m["Observation.value[x].system"]["fixedUri"],
        "quantityCode": m["Observation.value[x].code"]["fixedCode"],
        "dataAbsentReason": card(m["Observation.dataAbsentReason"]),
        "dataAbsentReasonValueSet": m["Observation.dataAbsentReason"]["binding"]["valueSet"],
        "sourceRecord": card(m["Observation.identifier:sourceRecord"]),
        "sourceOutput": card(m["Observation.identifier:sourceOutput"]),
        "healthKitSourceType": hk_extension,
        "healthKitHeartRateSourceCodes": healthkit_codes,
        "withingsProvider": profile_extension(index, withings_key[0], w["Observation.extension:provider"],
                                             w["Observation.extension:provider.value[x]"]["fixedCode"]),
        "withingsSourceType": withings_extension,
        "withingsHeartRateSourceCodes": withings_codes,
        "healthKitMotionContext": coding(h["Observation.component:heartRateMotionContext.code"]),
        "healthKitMotionContextSlice": card(h["Observation.component:heartRateMotionContext"]),
        "healthKitMotionContextValueSet": motion_binding,
        "healthKitMotionContextCodes": complete_binding_codes(index, healthkit_key[0], motion_binding),
        "preservesWithingsSourceInstant": True,
        "packages": {key: index.packages[key]["sha256"] for key in sorted(selected)},
    }


# These are the ordinary scalar profiles whose snapshot and producer shapes are understood here.
SCALAR_STANDARDS = {
    "body-weight": FHIR + "bodyweight",
    "heart-rate-variability-rmssd": None,
    "heart-rate-variability-sdnn": None,
    "oxygen-saturation": FHIR + "oxygensat",
    "step-count": None,
}
# HRV has no Withings mapping in the pinned producer catalog.
SCALAR_WITHINGS = {"body-weight", "oxygen-saturation", "step-count"}


def combined_card(*elements):
    cards = [card(element) for element in elements]
    minimum = max(low for low, high in cards)
    maximum = min((high for low, high in cards if high is not None), default=None)
    if maximum is not None and maximum < minimum:
        raise ValueError("incompatible Mobile and imposed cardinalities")
    return [minimum, maximum]


def scalar_pattern(element):
    fields = [key for key in element if key.startswith(("fixed", "pattern"))]
    if not fields:
        return None
    if fields != ["patternCodeableConcept"] or set(element[fields[0]]) != {"coding"}:
        raise ValueError(f"unsupported scalar coding pattern: {element['id']}")
    [item] = element[fields[0]]["coding"]
    if set(item) != {"system", "code"}:
        raise ValueError(f"unsupported scalar Coding fields: {element['id']}")
    return coding(element)


def scalar_domain(measurement, elements):
    """Translate only the inclusive integer bounds and integral-value rule used by this candidate."""
    domain = measurement["quantity"].get("valueDomain", {})
    decimal = elements["Observation.value[x].value"]
    if [t["code"] for t in decimal["type"]] != ["decimal"]:
        raise ValueError("unsupported scalar Quantity value type")
    low, high = decimal.get("minValueDecimal"), decimal.get("maxValueDecimal")
    integral = domain.get("integerOnly", False)
    clauses = []
    expected = {"integerOnly": integral} if domain else {}
    for bound, value, operator in (("minimum", low, ">="), ("maximum", high, "<=")):
        if value is not None:
            if type(value) is not int:
                raise ValueError("unsupported scalar decimal bound")
            expected[bound] = {"inclusive": True, "value": value}
            clauses.append(f"value.ofType(Quantity).value {operator} {value}")
    if integral:
        clauses.append("(value.ofType(Quantity).value mod 1) = 0")
    if type(integral) is not bool or domain != expected:
        raise ValueError("quantity domain disagrees with the snapshot")
    rules = {}
    if clauses:
        rules[f"grove-mobile-{measurement['id']}-value-domain-1"] = "value.empty() or (" + " and ".join(clauses) + ")"
    return low, high, integral, rules


def blood_pressure_components(index, source, measurement, m, r):
    mobile_slicing = m["Observation.component"]["slicing"]
    imposed_slicing = r["Observation.component"]["slicing"]
    if (mobile_slicing != {"discriminator": [{"type": "pattern", "path": "code"}], "rules": "open"}
            or imposed_slicing != {"discriminator": [{"type": "value", "path": "code.coding.code"},
                                                     {"type": "value", "path": "code.coding.system"}],
                                   "ordered": False, "rules": "open"}):
        raise ValueError("unsupported blood-pressure component slicing")
    ids = {"systolic": "SystolicBP", "diastolic": "DiastolicBP"}
    if ({c["id"] for c in measurement["components"]} != set(ids) or len(measurement["components"]) != len(ids)
            or {row["sliceName"] for row in m.values() if row["id"].startswith("Observation.component:")
                and "sliceName" in row and "." not in row["id"].split(":", 1)[1]} != set(ids)
            or {row["sliceName"] for row in r.values() if row["id"].startswith("Observation.component:")
                and "sliceName" in row and "." not in row["id"].split(":", 1)[1]} != set(ids.values())):
        raise ValueError("blood-pressure named component inventory disagrees")
    result = []
    for component in measurement["components"]:
        name = component["id"]
        mobile = "Observation.component:" + name
        imposed = "Observation.component:" + ids[name]
        [code_slice] = [row for row in r.values() if row["id"].startswith(imposed + ".code.coding:") and "sliceName" in row]
        component_code = scalar_pattern(m[mobile + ".code"])
        if (component_code != {k: component[k] for k in ("system", "code")}
                or component_code != {"system": r[code_slice["id"] + ".system"]["fixedUri"],
                                      "code": r[code_slice["id"] + ".code"]["fixedCode"]}
                or r[imposed + ".code.coding"]["slicing"] != {
                    "discriminator": [{"type": "value", "path": "code"}, {"type": "value", "path": "system"}],
                    "ordered": False, "rules": "open"}):
            raise ValueError("blood-pressure named coding slice disagrees")
        mq, rq = mobile + ".value[x]", imposed + ".value[x]"
        if [t["code"] for t in m[mq]["type"]] != ["Quantity"] or [t["code"] for t in r[rq]["type"]] != ["Quantity"]:
            raise ValueError("blood-pressure named component is no longer a Quantity")
        quantity = component["quantity"]
        system, unit_code = m[mq + ".system"]["fixedUri"], m[mq + ".code"]["fixedCode"]
        if ((system, unit_code) != (quantity["system"], quantity["code"])
                or (system, unit_code) != (r[rq + ".system"]["fixedUri"], r[rq + ".code"]["fixedCode"])
                or quantity.get("valueDomain") or any(
                    field in dictionary[q + ".value"] for field in ("minValueDecimal", "maxValueDecimal")
                    for dictionary, q in ((m, mq), (r, rq)))):
            raise ValueError("blood-pressure named quantity disagrees with the contract")
        binding = r[rq]["binding"]
        canonical = binding["valueSet"]
        if binding["strength"] != "required" or canonical != "http://hl7.org/fhir/ValueSet/ucum-vitals-common|4.0.1":
            raise ValueError("blood-pressure named quantity binding changed")
        [value_set] = index.resolve(source, canonical, "ValueSet")
        compose = index.resources[value_set]["compose"]
        [include] = compose["include"]
        if (set(compose) != {"include"} or set(include) != {"system", "concept"} or include["system"] != system
                or unit_code not in {concept["code"] for concept in include["concept"]}):
            raise ValueError("fixed blood-pressure UCUM code outside imposed binding")
        if not any(c["key"] == "vs-3" and c["expression"] == "value.exists() or dataAbsentReason.exists()" and c["severity"] == "error"
                   for c in r[imposed].get("constraint", [])):
            raise ValueError("blood-pressure named result invariant changed")
        def quantity_card(field):
            return combined_card(m[mq + "." + field], r[rq + "." + field])
        result.append({
            "id": name, "code": component_code, "cardinality": combined_card(m[mobile], r[imposed]),
            "codeSlice": card(code_slice), "value": combined_card(m[mq], r[rq]),
            "quantityValue": quantity_card("value"), "quantityComparator": quantity_card("comparator"),
            "quantityUnit": quantity_card("unit"), "quantitySystemCardinality": quantity_card("system"),
            "quantityCodeCardinality": quantity_card("code"), "quantitySystem": system, "quantityCode": unit_code,
            "quantityCodeValueSet": canonical, "dataAbsentReason": combined_card(m[mobile + ".dataAbsentReason"], r[imposed + ".dataAbsentReason"]),
        })
    if not any(c["key"] == "vs-3" and c["expression"] == "value.exists() or dataAbsentReason.exists()" and c["severity"] == "error"
               for c in r["Observation.component"].get("constraint", [])):
        raise ValueError("open blood-pressure component result invariant changed")
    return result


def scalar_facts(index, roots, measurement, catalogs, adapters, *, panel=False):
    catalog, claims, hk_catalog, providers = catalogs
    name = measurement["id"]
    profile = catalog["canonicalRoot"] + "/" + measurement["profile"]
    key, resource = guide_profile(index, roots, profile)
    m = rows(resource)
    standard = FHIR + "bp" if panel else SCALAR_STANDARDS[name]
    if (measurement["valueKind"] != ("components" if panel else "quantity") or measurement["standardProfile"] != standard
            or imposed(resource) != ([standard] if standard else [])
            or resource["baseDefinition"] != GROVE + "mobile/StructureDefinition/grove-mobile-observation"
            or (not panel and [t["code"] for t in m["Observation.value[x]"]["type"]] != ["Quantity"])
            or (panel and (name != "blood-pressure" or measurement["quantity"] is not None or card(m["Observation.value[x]"]) != [0, 0]))
            or measurement.get("requiredCodings")
            or any("sliceName" in row and row["id"].startswith(("Observation.code.coding:", "Observation.category:"))
                   for row in m.values())):
        raise ValueError(f"unsupported scalar profile shape: {name}")
    code = scalar_pattern(m["Observation.code"])
    category = scalar_pattern(m["Observation.category"])
    quantity = measurement["quantity"]
    system = m["Observation.value[x].system"]["fixedUri"] if not panel else None
    unit_code = m["Observation.value[x].code"]["fixedCode"] if not panel else None
    effective = [t["code"] for t in m["Observation.effective[x]"]["type"]]
    expected_effective = {"dateTime": ["dateTime"], "Period": ["Period"], "dateTime-or-Period": ["dateTime", "Period"]}
    if (code != {k: measurement["code"][k] for k in ("system", "code")}
            or category != ({k: measurement["category"][k] for k in ("system", "code")} if "category" in measurement else None)
            or (not panel and (system, unit_code) != (quantity["system"], quantity["code"]))
            or effective != expected_effective.get(measurement["effective"])):
        raise ValueError(f"measurement catalog disagrees with snapshot: {name}")
    low, high, integral, rules = (None, None, False, {}) if panel else scalar_domain(measurement, m)
    if name == "step-count":
        rules.update({"grove-step-count-period-1": "effective.ofType(Period).end > effective.ofType(Period).start",
                      "grove-step-count-result-1": "value.exists() or dataAbsentReason.exists()"})
    introduced = [(e["id"], c["key"]) for e in resource["differential"]["element"] for c in e.get("constraint", [])]
    actual = {c["key"]: c.get("expression") for c in m["Observation"]["constraint"] if c["severity"] == "error"}
    if sorted(introduced) != sorted(("Observation", k) for k in rules) or any(actual.get(k) != v for k, v in rules.items()):
        raise ValueError(f"unsupported scalar invariant: {name}")
    constraint_keys = set(rules)
    r = {}
    category_slice = code_slice = unit_binding = None
    inherited = []
    components = []
    if standard:
        standard_key = index.one(key[0], standard)
        imposed_resource = index.resources[standard_key]
        inherited = [imposed_resource["baseDefinition"]]
        if inherited != [VITAL_SIGNS] or standard not in claims["forbiddenExplicitProfiles"]:
            raise ValueError(f"unsupported imposed profile chain: {standard}")
        index.one(standard_key[0], VITAL_SIGNS)
        r = rows(imposed_resource)
        category_slice = card(r["Observation.category:VSCat"])
        [code_row] = [e for e in r.values() if e["id"].startswith("Observation.code.coding:") and "sliceName" in e]
        code_slice = card(code_row)
        for prefix, mobile_coding in (("Observation.category:VSCat.coding", category), (code_row["id"], code)):
            if mobile_coding != {"system": r[prefix + ".system"]["fixedUri"], "code": r[prefix + ".code"]["fixedCode"]}:
                raise ValueError(f"imposed coding disagrees: {standard}")
        constraint_keys.update(c["key"] for e in r.values() for c in e.get("constraint", []) if c["key"].startswith("vs-"))
        if not set(effective) <= {t["code"] for t in r["Observation.effective[x]"]["type"]}:
            raise ValueError(f"imposed effective choice disagrees: {standard}")
        if panel:
            if card(r["Observation.value[x]:valueQuantity"]) != [0, 0]:
                raise ValueError("imposed blood-pressure root Quantity is no longer forbidden")
            components = blood_pressure_components(index, standard_key[0], measurement, m, r)
        else:
            q = "Observation.value[x]:valueQuantity."
            if ([t["code"] for t in r["Observation.value[x]"]["type"]] != ["Quantity"]
                    or not set(effective) <= {t["code"] for t in r["Observation.effective[x]"]["type"]}
                    or system != r[q + "system"]["fixedUri"]):
                raise ValueError(f"imposed effective or Quantity type disagrees: {standard}")
            r4_code = r[q + "code"]
            if "fixedCode" in r4_code:
                if unit_code != r4_code["fixedCode"]:
                    raise ValueError("imposed fixed UCUM code disagrees")
            else:
                binding = r4_code["binding"]
                unit_binding = binding["valueSet"]
                [vs] = index.resolve(standard_key[0], unit_binding, "ValueSet")
                compose = index.resources[vs]["compose"]
                [include] = compose["include"]
                if (binding["strength"] != "required" or set(compose) != {"include"}
                        or set(include) != {"system", "concept"} or include["system"] != system
                        or unit_code not in {c["code"] for c in include["concept"]}):
                    raise ValueError("fixed Mobile UCUM code outside imposed binding")

    def effective_card(path):
        element = "Observation." + path
        other = element.replace("value[x].", "value[x]:valueQuantity.")
        return combined_card(m[element], r[other]) if standard else card(m[element])

    hk_key, _ = guide_profile(index, roots, HEALTHKIT)
    w_key, _ = guide_profile(index, roots, WITHINGS)
    withings_expected = panel or name in SCALAR_WITHINGS
    if (measurement["coverage"].get("healthkit") != "supported"
            or measurement["coverage"].get("withings") != ("supported" if withings_expected else "unmodeled")
            or HEALTHKIT not in claims["adapterProfiles"]
            or (withings_expected and WITHINGS not in claims["adapterProfiles"])):
        raise ValueError(f"unsupported adapter mapping: {name}")
    hk_codes, w_codes, member_codes = adapter_codes(index, name, hk_catalog, providers, hk_key[0],
                                       adapters["healthKitSourceType"]["valueSet"], w_key[0],
                                       adapters["withingsSourceType"]["valueSet"], withings_expected=withings_expected,
                                       grouped_components=[c["id"] for c in components])
    if any(row["profiles"] != [profile] or row.get("measurementIDs") != [name]
           for row in hk_catalog["rows"] if row["sourceTypeIdentifier"] in hk_codes):
        raise ValueError(f"ambiguous HealthKit adapter mapping: {name}")
    period = "Observation.effective[x]:effectivePeriod."
    code_binding = m["Observation.code"]["binding"]
    if code_binding["strength"] == "required":
        [value_set] = index.resolve(key[0], code_binding["valueSet"], "ValueSet")
        if (index.resources[value_set]["compose"] != {"include": [{"system": code["system"]}]}
                or code["code"] not in complete_binding_codes(index, key[0], code_binding["valueSet"])):
            raise ValueError(f"primary coding is outside the required measurement binding: {name}")
    mobile_unit = None if panel else m["Observation.value[x].unit"]
    if mobile_unit is not None and mobile_unit.get("mustSupport", False) != quantity.get("unitMustSupport", False):
        raise ValueError(f"quantity unit support disagrees: {name}")
    return {
        "measurementID": name, "mobileProfile": profile, "imposedProfiles": imposed(resource),
        "inheritedProfiles": inherited, "code": code, "category": category,
        "codeValueSet": code_binding["valueSet"] if code_binding["strength"] == "required" else None,
        "categoryCardinality": effective_card("category"), "categorySlice": category_slice, "codeSlice": code_slice,
        "status": effective_card("status"), "subject": effective_card("subject"),
        "effective": effective_card("effective[x]"), "effectiveTypes": effective,
        "periodStart": card(m[period + "start"]) if "Period" in effective else None,
        "periodEnd": card(m[period + "end"]) if "Period" in effective else None,
        "value": effective_card("value[x]"), "quantityValue": None if panel else effective_card("value[x].value"),
        "quantityComparator": None if panel else effective_card("value[x].comparator"),
        "quantityUnit": None if panel else effective_card("value[x].unit"),
        "quantityUnitMustSupport": None if panel else (mobile_unit.get("mustSupport", False) or
                                                        (bool(r) and r[q + "unit"].get("mustSupport", False))),
        "quantitySystem": system, "quantityCode": unit_code, "quantityCodeValueSet": unit_binding,
        "minimumValue": low, "maximumValue": high, "integerOnly": integral,
        "dataAbsentReason": effective_card("dataAbsentReason"),
        "sourceRecord": card(m["Observation.identifier:sourceRecord"]), "sourceOutput": card(m["Observation.identifier:sourceOutput"]),
        "constraintKeys": sorted(constraint_keys),
        "healthKitSourceType": adapters["healthKitSourceType"], "healthKitSourceCodes": hk_codes,
        "withingsProvider": adapters["withingsProvider"] if withings_expected else None,
        "withingsSourceType": adapters["withingsSourceType"] if withings_expected else None,
        "withingsSourceCodes": w_codes,
        "withingsPanelMemberCodes": member_codes,
        "componentCardinality": effective_card("component") if panel else None,
        "componentSlices": components,
    }


def blood_pressure_facts(index, roots, catalogs, adapters):
    [measurement] = [row for row in catalogs[0]["measurements"] if row["id"] == "blood-pressure"]
    return scalar_facts(index, roots, measurement, catalogs, adapters, panel=True)


def scalar_profiles(index, roots, catalogs, adapters):
    result = []
    for name in sorted(SCALAR_STANDARDS):
        [measurement] = [row for row in catalogs[0]["measurements"] if row["id"] == name]
        result.append(scalar_facts(index, roots, measurement, catalogs, adapters))
    return result


def recording_method_displays(index, roots):
    key, definition = guide_profile(index, roots, GROVE + "mobile/StructureDefinition/grove-recording-method")
    value = rows(definition)["Extension.value[x]"]
    binding = value["binding"]
    if [t["code"] for t in value["type"]] != ["Coding"] or binding["strength"] != "required":
        raise ValueError("unsupported recording-method binding")
    [vs] = index.resolve(key[0], binding["valueSet"], "ValueSet")
    if index.resources[vs].get("compose") != {"include": [{"system": RECORDING_METHOD_SYSTEM}]}:
        raise ValueError("recording-method binding is not the full code system")
    [cs] = index.available(vs[0], RECORDING_METHOD_SYSTEM, "CodeSystem")
    system = index.resources[cs]
    if (index.resolve(vs[0], RECORDING_METHOD_SYSTEM, "CodeSystem") != [cs] or cs[0] != key[0] or cs[2] != VERSION
            or system["content"] != "complete" or system.get("caseSensitive") is not True):
        raise ValueError("ambiguous or incomplete recording-method code system")
    displays = {}
    for item in system["concept"]:
        code, display = item["code"], item.get("display")
        if (not isinstance(code, str) or not code or code in displays or "concept" in item
                or not isinstance(display, str) or not display):
            raise ValueError("unsupported recording-method concept or missing preferred display")
        displays[code] = display
    if not displays or system.get("count") != len(displays):
        raise ValueError("incomplete recording-method concept count")
    return dict(sorted(displays.items()))


def device_version_display(index, source, code):
    [key] = index.available(source, VERSION_SYSTEM, "CodeSystem")
    system = index.resources[key]
    if (index.resolve(source, VERSION_SYSTEM, "CodeSystem") != [key]
            or key[0] != "org.grovealliance.fhir.mobile#" + VERSION or key[2] != VERSION
            or system.get("caseSensitive") is not True or system.get("content") != "complete"
            or system.get("count") != len(complete_system_codes(system, VERSION_SYSTEM))):
        raise ValueError("unverified Device version terminology")
    [concept] = [item for item in system["concept"] if item["code"] == code]
    display = concept.get("display")
    if not isinstance(display, str) or not display:
        raise ValueError("missing Device version display")
    return display


def device_version_catalog(raw):
    """Read only the approved Device.version.type Coding excerpt, from verified machine-contract bytes."""
    def unique_members(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError("duplicate MDC terminology catalog member")
        return result

    catalog = json.loads(raw, object_pairs_hook=unique_members)
    version = catalog["deviceVersion"]
    if (catalog["schemaVersion"] != 0 or catalog["system"] != MDC_SYSTEM
            or version.get("r4Path") != "Device.version.type.coding" or "path" in version
            or version["producerRequiresVersion"] is not True
            or version["versionlessDisplayCheck"] != "exact-match-only"
            or version["language"] != "en"):
        raise ValueError("unsupported Device version terminology contract")

    # These are the supported profile/role/slice boundaries; the catalog supplies the
    # edition and labels. Check the code mapping against the snapshot in device_facts.
    mobile = GROVE + "mobile/StructureDefinition/"
    scopes = {
        mobile + "grove-recording-device": ("recording-device", {"hardwareVersion", "softwareVersion", "firmwareVersion"}),
        mobile + "grove-application-device": ("application", {"applicationVersion"}),
        GROVE + "healthkit/StructureDefinition/healthkit-application-device": ("application", {"applicationVersion"}),
    }
    if set(version["profiles"]) != set(scopes) or not isinstance(version["edition"], str) or not version["edition"]:
        raise ValueError("unexpected Device version terminology scope or edition")
    result = {}
    projection = {}
    for profile, (role, slices) in scopes.items():
        entry = version["profiles"][profile]
        if entry["role"] != role or set(entry["slices"]) != slices:
            raise ValueError("unexpected Device version terminology role or slices")
        result[profile] = {}
        for name, code in entry["slices"].items():
            if code not in {"531974", "531975", "531976"}:
                raise ValueError("unsupported MDC Device version code")
            concept = catalog["concepts"][code]
            display = concept["display"]
            if concept["status"] != "verified" or not isinstance(display, str) or not display:
                raise ValueError("unverified MDC Device version display")
            projection[code] = [catalog["system"], code, display]
            result[profile][name] = {"system": catalog["system"], "code": code,
                                     "preferredDisplay": display, "preferredVersion": version["edition"]}
    if (set(projection) != {"531974", "531975", "531976"}
            or digest(canonical_json([projection[code] for code in sorted(projection)]).encode())
            != version["source"]["projectionSHA256"]):
        raise ValueError("MDC Device version terminology projection differs")
    return result


def device_facts(index, roots, device_versions):
    profiles = [
        GROVE + "mobile/StructureDefinition/" + name
        for name in ("grove-application-device", "grove-host-device", "grove-recording-device")
    ] + [GROVE + "healthkit/StructureDefinition/healthkit-application-device"]
    result = {}
    for profile in profiles:
        source, definition = guide_profile(index, roots, profile)
        elements = rows(definition)
        fields = ["identifier", "identifier.system", "identifier.value", "status", "deviceName",
                  "deviceName.name", "deviceName.type", "version", "version.type", "version.value", "parent"]
        inherited = rows(index.resources[index.one(source[0], definition["baseDefinition"])])
        cardinality = {field: card(elements.get("Device." + field) or inherited["Device." + field])
                       for field in fields}
        bindings = {}
        for field in ("status", "deviceName.type"):
            binding = elements["Device." + field]["binding"]
            if binding["strength"] != "required":
                raise ValueError(f"Device {field} binding is no longer required")
            bindings[field] = complete_binding_codes(index, source[0], binding["valueSet"])
        slices = {}
        for field, discriminator in (("identifier", "pattern"), ("deviceName", "value"), ("version", "pattern")):
            base = "Device." + field
            selected = []
            sliced = [e for name, e in elements.items() if name.startswith(base + ":") and "." not in name[len(base):]]
            if sliced and elements[base]["slicing"] != {
                "discriminator": [{"type": discriminator, "path": "type"}], "rules": "open"
            }:
                raise ValueError(f"unsupported Device slicing: {profile} {field}")
            for element in sliced:
                type_row = elements[element["id"] + ".type"]
                if discriminator == "value":
                    pattern = {"code": type_row["patternCode"]}
                else:
                    pattern = coding(type_row)
                    if type_row["patternCodeableConcept"] != {"coding": [pattern]}:
                        raise ValueError(f"unsupported Device coding pattern: {element['id']}")
                if field == "identifier":
                    pattern["fixedSystem"] = elements[element["id"] + ".system"].get("fixedUri")
                name = element["sliceName"]
                if field == "version" and pattern.get("system") == VERSION_SYSTEM:
                    pattern["preferredDisplay"] = device_version_display(index, source[0], pattern["code"])
                    pattern["preferredVersion"] = VERSION
                if field == "version" and name in device_versions.get(profile, {}):
                    terminology = device_versions[profile][name]
                    if pattern != {key: terminology[key] for key in ("system", "code")}:
                        raise ValueError("MDC Device version catalog disagrees with the snapshot slice")
                    pattern.update(terminology)
                selected.append({"name": name, "cardinality": card(element), **pattern})
            if field == "version" and not set(device_versions.get(profile, {})) <= {item["name"] for item in selected}:
                raise ValueError("MDC Device version catalog slice is absent from the snapshot")
            slices[field] = selected
        [parent] = elements["Device.parent"]["type"]
        [target] = parent["targetProfile"]
        if parent["code"] != "Reference":
            raise ValueError(f"unsupported Device parent: {profile}")
        name_rules = {}
        for name in ["deviceName"] + ["deviceName:" + item["name"] for item in slices["deviceName"]]:
            row = elements["Device." + name + ".type"]
            if row["binding"] != elements["Device.deviceName.type"]["binding"]:
                raise ValueError("Device name slice binding differs from the base binding")
            name_rules[name] = {"element": row["id"], "path": row["path"], "kind": "binding",
                                "value": row["binding"], "executionStatus": "unresolved"}
        result[profile] = {"identity": list(source[:3]), "nameRules": name_rules, "cardinality": cardinality,
                           "bindings": bindings, "slices": slices, "parent": target}
    return result


def device_swift(devices, quote, array, render, inventory_rules):
    lines = [
        "", "    package struct DeviceSlice: Sendable {",
        "        package let name: String", "        package let cardinality: Cardinality",
        "        package let system: String?", "        package let code: String",
        "        package let fixedSystem: String?", "        package let preferredDisplay: String?",
        "        package let preferredVersion: String?", "    }", "",
        "    package struct DeviceFacts: Sendable {",
        "        package let identity: [String]", "        package let nameRules: [String: Int]",
        "        package let cardinality: [String: Cardinality]", "        package let bindings: [String: [String]]",
        "        package let slices: [String: [DeviceSlice]]", "        package let parent: String", "    }", "",
        "    package static let devices: [String: DeviceFacts] = [",
    ]
    for profile, facts in devices.items():
        rules = ", ".join(f"{quote(name)}: {inventory_rules.index(rule)}" for name, rule in facts["nameRules"].items())
        lines += [f"        {quote(profile)}: .init(", f"            identity: {array(facts['identity'])},",
                  f"            nameRules: [{rules}],", "            cardinality: ["]
        for field, cardinality in facts["cardinality"].items():
            lines.append(f"                {quote(field)}: {render('card', cardinality)},")
        lines += ["            ],", "            bindings: ["]
        for field, codes in facts["bindings"].items():
            lines.append(f"                {quote(field)}: {array(codes)},")
        lines += ["            ],", "            slices: ["]
        for field, slices in facts["slices"].items():
            if not slices:
                lines.append(f"                {quote(field)}: [],")
                continue
            lines.append(f"                {quote(field)}: [")
            for item in slices:
                system = quote(item["system"]) if "system" in item else "nil"
                card = render("card", item["cardinality"])
                fixed_system = quote(item["fixedSystem"]) if item.get("fixedSystem") else "nil"
                display = quote(item["preferredDisplay"]) if "preferredDisplay" in item else "nil"
                version = quote(item["preferredVersion"]) if "preferredVersion" in item else "nil"
                lines.append(f"                    .init(name: {quote(item['name'])}, cardinality: {card}, "
                             f"system: {system}, code: {quote(item['code'])}, fixedSystem: {fixed_system}, "
                             f"preferredDisplay: {display}, preferredVersion: {version}),")
            lines.append("                ],")
        lines += ["            ],", f"            parent: {quote(facts['parent'])}", "        ),"]
    return lines + ["    ]"]


def swift(facts, coverage_sha256, scalars, displays, panel, devices, rule_coverage, structural_coverage, inventory_rules, nested_coverage, inherited_coverage, source_sha=None):
    def quote(value):
        return json.dumps(value, ensure_ascii=False)
    def array(values):
        return "[" + ", ".join(quote(value) for value in values) + "]"
    def render(key, value):
        if isinstance(value, str):
            return quote(value)
        if isinstance(value, int):
            return str(value)
        if key == "effectiveTypes":
            return "[" + ", ".join("." + {"dateTime": "dateTime", "Period": "period"}[item] for item in value) + "]"
        if key in {"imposedProfiles", "inheritedProfiles", "subjectProfiles", "statusCodes", "healthKitHeartRateSourceCodes",
                   "withingsHeartRateSourceCodes", "healthKitMotionContextCodes"}:
            return array(value)
        if isinstance(value, list):
            return f".init(minimum: {value[0]}, maximum: {value[1] if value[1] is not None else 'nil'})"
        if key == "packages":
            return "[\n" + "".join(f"            .init(identity: {quote(k)}, sha256: {quote(v)}),\n" for k, v in value.items()) + "        ]"
        if "system" in value:
            return f".init(system: {quote(value['system'])}, code: {quote(value['code'])})"
        fixed = quote(value["fixedCode"]) if value["fixedCode"] is not None else "nil"
        return (f".init(profile: {quote(value['profile'])}, cardinality: {render('card', value['cardinality'])}, "
                f"fixedCode: {fixed}, valueSet: {quote(value['valueSet'])})")
    header = """//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
"""
    lines = [
        *header.splitlines(), "",
        "// Generated by Scripts/generate-grove-fhir-swift-contract.py. Do not edit by hand.",
        "// swiftlint:disable all", "",
        "/// Snapshot-derived facts for first-stage wearable profile validation. They do not establish rule execution or admission qualification.",
        "package enum GeneratedProfileValidation {",
        f"    package static let guideRevision = {quote(REVISION)}",
        f"    package static let guideVersion = {quote(VERSION)}",
        '    package static let fhirVersion = "4.0.1"',
        f"    package static let buildProvenanceSHA256 = {quote(PROVENANCE_SHA)}",
        (f"    package static let sourceEvidenceSHA256 = {quote(source_sha)}" if source_sha
         else f"    package static let validatorManifestSHA256 = {quote(VALIDATOR_MANIFEST_SHA)}"),
        f"    package static let coverageSHA256 = {quote(coverage_sha256)}",
        "    package static let nativeAdmissionQualified = false", "",
        "    package struct Cardinality: Hashable, Sendable {",
        "        package let minimum: Int",
        "        package let maximum: Int?",
        "    }", "",
        "    package struct CodingFact: Hashable, Sendable {",
        "        package let system: String",
        "        package let code: String",
        "    }", "",
        "    package struct ExtensionFact: Hashable, Sendable {",
        "        package let profile: String",
        "        package let cardinality: Cardinality",
        "        package let fixedCode: String?",
        "        package let valueSet: String",
        "    }", "",
        "    package struct PackageIdentity: Hashable, Sendable {",
        "        package let identity: String",
        "        package let sha256: String",
        "    }", "",
        "    package enum EffectiveType: Hashable, Sendable {",
        "        case dateTime, period",
        "    }", "",
        "    package struct HeartRateFacts: Hashable, Sendable {",
    ]
    for key, value in facts.items():
        if isinstance(value, bool):
            swift_type = "Bool"
        elif isinstance(value, str):
            swift_type = "String"
        elif isinstance(value, int):
            swift_type = "Int"
        elif key == "effectiveTypes":
            swift_type = "[EffectiveType]"
        elif key in {"imposedProfiles", "inheritedProfiles", "subjectProfiles", "statusCodes", "healthKitHeartRateSourceCodes",
                   "withingsHeartRateSourceCodes", "healthKitMotionContextCodes"}:
            swift_type = "[String]"
        elif key == "packages":
            swift_type = "[PackageIdentity]"
        elif isinstance(value, list):
            swift_type = "Cardinality"
        elif "system" in value:
            swift_type = "CodingFact"
        else:
            swift_type = "ExtensionFact"
        if key == "imposedProfiles":
            lines.append("        /// Profiles directly imposed by the Mobile snapshot.")
        elif key == "inheritedProfiles":
            lines.append("        /// Profiles inherited by the imposed R4 Heart Rate profile.")
        elif key in {"quantityValue", "quantityUnit"}:
            lines.append("        /// Conditional on the optional Quantity being present.")
        elif key in {"healthKitHeartRateSourceCodes", "withingsHeartRateSourceCodes"}:
            lines.append("        /// Supported heart-rate dispatch codes from the producer catalog and required binding.")
        lines.append(f"        package let {key}: {swift_type}")
    lines.extend(["    }", "", "    package static let heartRate = HeartRateFacts("])
    for key, value in facts.items():
        expression = str(value).lower() if isinstance(value, bool) else render(key, value)
        comma = "," if key != list(facts)[-1] else ""
        lines.append(f"        {key}: {expression}{comma}")
    lines.extend(["    )", "", "    package struct PanelComponentFacts: Hashable, Sendable {"])
    for key, value in panel["componentSlices"][0].items():
        kind = "CodingFact" if isinstance(value, dict) else ("Cardinality" if isinstance(value, list) else "String")
        lines.append(f"        package let {key}: {kind}")
    lines.extend(["    }", "", "    package struct ObservationProfileFacts: Hashable, Sendable {"])
    optional_types = {
        "category": "CodingFact", "categorySlice": "Cardinality", "codeSlice": "Cardinality",
        "periodStart": "Cardinality", "periodEnd": "Cardinality", "quantityCodeValueSet": "String",
        "minimumValue": "Int", "maximumValue": "Int", "codeValueSet": "String",
        "withingsProvider": "ExtensionFact", "withingsSourceType": "ExtensionFact",
        "quantityValue": "Cardinality", "quantityComparator": "Cardinality", "quantityUnit": "Cardinality",
        "quantityUnitMustSupport": "Bool", "quantitySystem": "String", "quantityCode": "String",
        "componentCardinality": "Cardinality",
    }
    string_arrays = {"constraintKeys", "healthKitSourceCodes", "withingsSourceCodes", "withingsPanelMemberCodes", "imposedProfiles", "inheritedProfiles"}
    adapter_extensions = {"healthKitSourceType", "withingsSourceType", "withingsProvider"}
    for key, value in scalars[0].items():
        if key in optional_types:
            kind = optional_types[key] + "?"
        elif key in adapter_extensions:
            kind = "ExtensionFact"
        elif key == "componentSlices":
            kind = "[PanelComponentFacts]"
        elif key in string_arrays:
            kind = "[String]"
        elif key == "effectiveTypes":
            kind = "[EffectiveType]"
        elif isinstance(value, list):
            kind = "Cardinality"
        elif isinstance(value, dict):
            kind = "CodingFact"
        else:
            kind = "Bool" if isinstance(value, bool) else "String"
        lines.append(f"        package let {key}: {kind}")
    lines.extend(["    }", "", "    /// Selected facts for ordinary Mobile scalar observations with supported adapter dispatch.",
                  "    package static let scalarProfiles: [String: ObservationProfileFacts] = ["])

    def append_profile_fields(profile, indent):
        for key, value in profile.items():
            if value is None:
                expression = "nil"
            elif isinstance(value, bool):
                expression = str(value).lower()
            elif key in adapter_extensions:
                expression = "heartRate." + key
            elif key in string_arrays:
                expression = array(value)
            elif key == "componentSlices":
                if not value:
                    expression = "[]"
                else:
                    components = []
                    for component in value:
                        members = ",\n".join(indent + "        " + field + ": " + render(field, member)
                                                for field, member in component.items())
                        components.append(indent + "    .init(\n" + members + "\n" + indent + "    )")
                    expression = "[\n" + ",\n".join(components) + "\n" + indent + "]"
            else:
                expression = render(key, value)
            comma = "" if key == list(profile)[-1] else ","
            lines.append(f"{indent}{key}: {expression}{comma}")

    for scalar in scalars:
        lines.append("        " + quote(scalar["mobileProfile"]) + ": .init(")
        append_profile_fields(scalar, "            ")
        lines.append("        ),")
    lines.extend(["    ]", "", "    package static let bloodPressure = ObservationProfileFacts("])
    append_profile_fields(panel, "        ")
    lines.extend(["    )", "", f"    package static let recordingMethodSystem = {quote(RECORDING_METHOD_SYSTEM)}",
                  "    private static let recordingMethodDisplays: [[UInt8]: String] = ["])
    for code, display in displays.items():
        lines.append(f"        Array({quote(code)}.utf8): {quote(display)},")
    lines.extend(["    ]", "", "    package static func recordingMethodPreferredDisplay(for code: String) -> String? {",
                  "        recordingMethodDisplays[Array(code.utf8)]", "    }"])
    lines.extend(["", "    // Only typed, individually mapped predicates are emitted into the runtime module.",
                  "    static let heartRateRuleMappings: [HeartRateRuleEvidence.ProfileMapping] = ["])
    for profile in rule_coverage:
        lines.extend(["        .init(identity: " + array(profile["identity"]) + ", rules: ["])
        for check, rule in profile["mapped"].items():
            lines.append(f'            .{check}: .init(id: {rule["ruleID"]}, fingerprint: {quote(rule["fingerprint"])}),')
        lines.extend(["        ]),"])
    lines.extend(["    ]"])
    lines.extend(structural_swift(structural_coverage, inventory_rules, quote, array))
    lines.extend(structural_swift(nested_coverage, inventory_rules, quote, array, nested=True))
    from generate_grove_fhir_inherited_invariants import inherited_swift
    lines.extend(inherited_swift(inherited_coverage, inventory_rules, quote, array))
    lines.extend(device_swift(devices, quote, array, render, inventory_rules) + ["}", ""])
    return "\n".join(lines)


def generate_from_index(index, archives, roots, closure, assets, catalog_files, source_sha=None):
    packages = index.packages
    profile_claims = json.loads(catalog_files["catalog/profile-claims.json"])
    catalogs = catalogs_from_files(catalog_files, profile_claims)
    device_versions = device_version_catalog(catalog_files[MDC_CATALOG])
    exchange_protocol = json.loads(catalog_files["catalog/exchange-protocol.json"])
    facts = heart_rate_facts(index, roots, catalogs)
    scalars = scalar_profiles(index, roots, catalogs, facts)
    panel = blood_pressure_facts(index, roots, catalogs, facts)
    coverage = inventory(index, roots, packages, closure, facts, source_sha)
    from generate_grove_fhir_snapshot_disposition import dispositions, require_authority
    require_authority(index)
    coverage["snapshotRuleDispositions"] = dispositions(coverage)
    rule_coverage = heart_rate_rule_coverage(index, coverage, facts)
    coverage["heartRateRuleCoverage"] = rule_coverage
    structural_coverage = structural_rule_coverage(index, coverage)
    coverage["structuralRuleCoverage"] = structural_coverage
    nested_coverage = nested_structural_rule_coverage(index, coverage, structural_coverage)
    coverage["nestedStructuralRuleCoverage"] = nested_coverage
    from generate_grove_fhir_required_bindings import binding_coverage, binding_swift
    required_bindings = binding_coverage(index, coverage, archives, assets)
    coverage["requiredBindingCoverage"] = required_bindings
    from generate_grove_fhir_identifier_structural import append_identifier_slice_structural
    append_identifier_slice_structural(index, coverage, nested_coverage)
    from generate_grove_fhir_inherited_invariants import generated_inherited_invariants
    inherited_coverage = generated_inherited_invariants(index, coverage, structural_coverage, nested_coverage)
    coverage["inheritedInvariantCoverage"] = inherited_coverage
    from generate_grove_fhir_nested_primitive_structural import append_nested_primitive_types
    append_nested_primitive_types(index, coverage)
    from generate_grove_fhir_nested_complex_cardinality import append_complex_cardinalities
    append_complex_cardinalities(index, coverage)
    from generate_grove_fhir_nested_primitive_structural import append_direct_primitive_types
    append_direct_primitive_types(index, coverage)
    coverage_json = canonical_json(coverage) + "\n"
    displays = recording_method_displays(index, roots)
    devices = device_facts(index, roots, device_versions)
    generated = swift(facts, digest(coverage_json.encode()), scalars, displays, panel, devices, rule_coverage,
                 structural_coverage, coverage["rules"], nested_coverage, inherited_coverage, source_sha)
    from generate_grove_fhir_full_guide import admission_tables
    admission = admission_tables(index, roots, coverage, coverage_json.encode(), archives, profile_claims, exchange_protocol)
    from generate_grove_fhir_ordinary_absence import ordinary_absence_projection, ordinary_absence_swift
    ordinary_absence = ordinary_absence_projection(index, coverage)
    absence = ordinary_absence_swift(ordinary_absence, digest(coverage_json.encode()))
    from generate_grove_fhir_present_cardinality import present_cardinality_projection, present_cardinality_swift
    present_projection = present_cardinality_projection(index, coverage)
    present = present_cardinality_swift(present_projection, coverage["rules"], digest(coverage_json.encode()))
    from generate_grove_fhir_empty_occurrence import empty_occurrence_projection, empty_occurrence_swift
    empty_projection = empty_occurrence_projection(index, coverage, guarded_modifiers=True)
    empty = empty_occurrence_swift(empty_projection, digest(coverage_json.encode()))
    from generate_grove_fhir_snapshot_disposition import modifier_metadata_dispositions, modifier_metadata_swift
    modifier_metadata = modifier_metadata_swift(
        modifier_metadata_dispositions(index, coverage, empty_projection, ordinary_absence), digest(coverage_json.encode())
    )
    from generate_grove_fhir_identifier_root_bounds import identifier_root_bounds, identifier_root_bounds_swift
    root_bounds = identifier_root_bounds(index, coverage)
    identifier_bounds = identifier_root_bounds_swift(root_bounds, coverage["rules"], digest(coverage_json.encode()))
    from generate_grove_fhir_identifier_value_types import identifier_value_types, identifier_value_types_swift
    identifier_types = identifier_value_types_swift(
        identifier_value_types(index, coverage), coverage["rules"], digest(coverage_json.encode())
    )
    from generate_grove_fhir_present_node_cardinality import present_node_cardinality, present_node_cardinality_swift
    present_nodes = present_node_cardinality_swift(
        present_node_cardinality(index, coverage, empty_projection, present_projection, root_bounds),
        coverage, empty_projection, present_projection, root_bounds, digest(coverage_json.encode())
    )
    from generate_grove_fhir_device_literal_evidence import device_literal_evidence, device_literal_evidence_swift
    device_literals = device_literal_evidence_swift(
        device_literal_evidence(index, coverage, empty_projection), coverage, empty_projection, digest(coverage_json.encode())
    )
    from generate_grove_fhir_ordinary_type_evidence import ordinary_type_evidence, ordinary_type_evidence_swift
    ordinary_types = ordinary_type_evidence_swift(ordinary_type_evidence(index, coverage), coverage, digest(coverage_json.encode()))
    return generated + binding_swift(required_bindings, coverage["rules"]) + admission + absence + present + empty + identifier_bounds + identifier_types + present_nodes + device_literals + ordinary_types + modifier_metadata, coverage_json


def generate_from_packages(packages, archives, roots, closure, assets, catalog_files, source_sha=None):
    index = load_resources(packages, archives, closure, assets)
    return generate_from_index(index, archives, roots, closure, assets, catalog_files, source_sha)


def generate(evidence, assets):
    packages, archives, roots, closure, provenance = load_packages(evidence, assets)
    return generate_from_packages(packages, archives, roots, closure, assets, producer_catalogs(evidence, provenance))


def verify_public_source(evidence, assets):
    import grove_fhir_source_evidence as public

    source = public.read_source(evidence, SOURCE_EVIDENCE_SHA, PROVENANCE_SHA, REVISION, VERSION)
    packages, archives, roots, closure, metadata = public.package_closure(source, assets / "packages")
    public.verify_cache(assets / "cache", metadata)
    timezone_swift = public.timezone_swift(source, archives, assets / public.wheel_name(source))
    return source, packages, archives, roots, closure, timezone_swift


def generate_source(evidence, assets):
    import generate_grove_fhir_provenance_validation as provenance

    source, packages, archives, roots, closure, timezone_swift = verify_public_source(evidence, assets)
    index = load_resources(packages, archives, closure, assets, additional_terminology=provenance.TERMINOLOGY)
    profile_swift, coverage = generate_from_index(
        index, archives, roots, closure, assets, source.machine, SOURCE_EVIDENCE_SHA
    )
    provenance_swift = provenance.swift(*provenance.facts(index, roots))
    return profile_swift, coverage, timezone_swift, provenance_swift
